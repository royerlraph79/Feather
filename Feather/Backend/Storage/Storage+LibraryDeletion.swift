import CoreData
import Foundation
import OSLog

enum LibraryDeletionError: LocalizedError {
	case appNotSaved
	case invalidApp

	var errorDescription: String? {
		switch self {
		case .appNotSaved:
			return String(localized: "This app is still being saved. Try again in a moment.")
		case .invalidApp:
			return String(localized: "Feather couldn’t identify the stored files for this app.")
		}
	}
}

extension Storage {
	@MainActor
	func deleteLibraryApp(with id: NSManagedObjectID) async throws {
		guard !id.isTemporaryID else { throw LibraryDeletionError.appNotSaved }

		let context = libraryDeletionContext
		let cleanup = try await context.perform {
			defer { context.reset() }
			let record = try context.existingObject(with: id)
			guard let app = record as? AppInfoPresentable,
				  let uuid = app.uuid,
				  let cleanup = LibraryFileCleanup(kind: app.isSigned ? .signed : .imported, uuid: uuid)
			else {
				throw LibraryDeletionError.invalidApp
			}

			try cleanup.recordIntent()
			do {
				try Storage.deleteSourceMetadata(for: uuid, in: context)
				context.delete(record)
				try context.save()
			} catch {
				try? cleanup.discardIntent()
				throw error
			}

			return cleanup
		}
		Task {
			await context.perform {
				cleanup.finish(in: context)
				context.reset()
			}
		}
	}

	@MainActor
	func retryLibraryFileCleanup() async {
		let context = libraryDeletionContext
		await context.perform {
			for kind in [SourceLinkedAppKind.signed, .imported] {
				LibraryFileCleanup.retryPending(for: kind, in: context)
			}
			context.reset()
		}
	}
}

private struct LibraryFileCleanup {
	let kind: SourceLinkedAppKind
	let uuid: String

	init?(kind: SourceLinkedAppKind, uuid: String) {
		// UUIDs are also folder names. Only accept a single, safe path component.
		guard !uuid.isEmpty, uuid != ".", uuid != "..",
			  !uuid.contains("/"), !uuid.utf8.contains(0)
		else {
			return nil
		}
		self.kind = kind
		self.uuid = uuid
	}

	private static func journal(for kind: SourceLinkedAppKind) -> URL {
		URL.applicationSupportDirectory
			.appendingPathComponent("PendingLibraryFileDeletions", isDirectory: true)
			.appendingPathComponent(kind.rawValue, isDirectory: true)
	}

	private var marker: URL {
		Self.journal(for: kind).appendingPathComponent(uuid).appendingPathExtension("pending")
	}

	func recordIntent() throws {
		try FileManager.default.createDirectory(at: Self.journal(for: kind), withIntermediateDirectories: true)
		try Data().write(to: marker, options: .atomic)
	}

	func discardIntent() throws {
		try Self.removeIfPresent(marker)
	}

	func finish(in context: NSManagedObjectContext) {
		do {
			// A surviving record means the delete never committed or another row still owns these files.
			let entityName = kind == .signed ? "Signed" : "Imported"
			let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
			request.predicate = NSPredicate(format: "uuid == %@", uuid)
			request.includesPendingChanges = false

			if try context.count(for: request) == 0 {
				let files = FileManager.default
				try Self.removeIfPresent(kind == .signed ? files.signed(uuid) : files.unsigned(uuid))
			}
			try discardIntent()
		} catch {
			Logger.misc.error("Library file cleanup will be retried: \(error.localizedDescription)")
		}
	}

	static func retryPending(for kind: SourceLinkedAppKind, in context: NSManagedObjectContext) {
		do {
			let markers = try FileManager.default.contentsOfDirectory(
				at: journal(for: kind), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
			)
			for marker in markers where marker.pathExtension == "pending" {
				let uuid = marker.deletingPathExtension().lastPathComponent
				LibraryFileCleanup(kind: kind, uuid: uuid)?.finish(in: context)
			}
		} catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
		} catch {
			Logger.misc.error("Could not read pending Library file cleanup: \(error.localizedDescription)")
		}
	}

	private static func removeIfPresent(_ url: URL) throws {
		do {
			try FileManager.default.removeItem(at: url)
		} catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
		}
	}
}
