//
//  ContentView.swift
//  Feather
//
//  Created by samara on 10.04.2025.
//

import SwiftUI
import CoreData
import NimbleViews

// MARK: - View
struct LibraryView: View {
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@StateObject var downloadManager = DownloadManager.shared
	@StateObject var updateManager = UpdateManager.shared
	
	@State private var _selectedInfoAppPresenting: AnyApp?
	@State private var _selectedSigningAppPresenting: AnyApp?
	@State private var _selectedInstallAppPresenting: AnyApp?
	@State private var _isImportingPresenting = false
	@State private var _isDownloadingPresenting = false
	@State private var _alertDownloadString: String = "" // for _isDownloadingPresenting
	@State private var _updateCheckRotation = 0.0
	@State private var _isUpdateCheckCompleteVisible = false
	
	// MARK: Selection State
	@State private var _selectedAppUUIDs: Set<String> = []
	@State private var _pendingAppDeletions: [NSManagedObjectID: DeletionStatus] = [:]
	@State private var _deletionError: String?
	@State private var _editMode: EditMode = .inactive
	
	@State private var _searchText = ""
	@State private var _selectedScope: Scope = .all
	
	
	@Namespace private var _namespace
	
	private enum DeletionStatus {
		case saving
		case saved
	}

	private func _matchingApps<T>(from apps: FetchedResults<T>, scope: Scope) -> [T]
	where T: NSManagedObject & AppInfoPresentable {
		guard _selectedScope == .all || _selectedScope == scope else { return [] }
		return apps.filter {
			guard !$0.isDeleted, $0.managedObjectContext != nil else { return false }
			return _searchText.isEmpty || ($0.name?.localizedCaseInsensitiveContains(_searchText) ?? false)
		}
	}

	private func _visibleRows<T>(from apps: [T]) -> [LibraryCellView.Presentation]
	where T: NSManagedObject & AppInfoPresentable {
		apps.compactMap { app in
			guard _pendingAppDeletions[app.objectID] == nil else { return nil }
			return LibraryCellView.Presentation(app: app)
		}
	}

	private var _fetchedAppIDs: Set<NSManagedObjectID> {
		Set(_signedApps.lazy.map(\.objectID)).union(_importedApps.lazy.map(\.objectID))
	}
	
	// MARK: Fetch
	@FetchRequest(
		entity: Signed.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Signed.date, ascending: false)],
		animation: .snappy
	) private var _signedApps: FetchedResults<Signed>
	
	@FetchRequest(
		entity: Imported.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \Imported.date, ascending: false)],
		animation: .snappy
	) private var _importedApps: FetchedResults<Imported>
	
	@FetchRequest(
		entity: AltSource.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \AltSource.name, ascending: true)],
		animation: .snappy
	) private var _sources: FetchedResults<AltSource>
	
	// MARK: Body
	var body: some View {
		let matchingSignedApps = _matchingApps(from: _signedApps, scope: .signed)
		let matchingImportedApps = _matchingApps(from: _importedApps, scope: .imported)
		let visibleSignedApps = _visibleRows(from: matchingSignedApps)
		let visibleImportedApps = _visibleRows(from: matchingImportedApps)

		NBNavigationView(.localized("Library")) {
			NBListAdaptable {
				// Keep the section in place while its last row leaves through the native swipe.
				if !matchingSignedApps.isEmpty {
					NBSection(
						.localized("Signed"),
						secondary: visibleSignedApps.count.description
					) {
						ForEach(visibleSignedApps, id: \.uuid) { row in
							_libraryCell(for: row)
						}
						.onDelete(perform: _swipeDeleteAction(for: visibleSignedApps))
					}
				}
				
				if !matchingImportedApps.isEmpty {
					NBSection(
						.localized("Imported"),
						secondary: visibleImportedApps.count.description
					) {
						ForEach(visibleImportedApps, id: \.uuid) { row in
							_libraryCell(for: row)
						}
						.onDelete(perform: _swipeDeleteAction(for: visibleImportedApps))
					}
				}
			}
			.searchable(text: $_searchText, placement: .platform())
			.compatSearchScopes($_selectedScope) {
				ForEach(Scope.allCases, id: \.displayName) { scope in
					Text(scope.displayName).tag(scope)
				}
			}
			.scrollDismissesKeyboard(.interactively)
			.overlay {
				if matchingSignedApps.isEmpty, matchingImportedApps.isEmpty {
					if #available(iOS 17, *) {
						ContentUnavailableView {
							Label(.localized("No Apps"), systemImage: "questionmark.app.fill")
						} description: {
							if _signedApps.isEmpty, _importedApps.isEmpty {
								Text(.localized("Get started by importing your first IPA file."))
							}
						} actions: {
							Menu {
								_importActions()
							} label: {
								NBButton(.localized("Import"), style: .text)
							}
						}
					}
				}
			}
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					EditButton()
				}
				
				if _editMode.isEditing {
					NBToolbarButton(
						.localized("Delete"),
						systemImage: "trash",
						isDisabled: _selectedAppUUIDs.isEmpty
					) {
						_bulkDeleteSelectedApps()
					}
				} else {
					ToolbarItem(placement: .topBarTrailing) {
						Button {
							Task {
								await _checkForUpdates()
							}
						} label: {
							Image(systemName: _isUpdateCheckCompleteVisible ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
								.rotationEffect(.degrees(_updateCheckRotation))
								.animation(
									updateManager.isChecking
										? .linear(duration: 0.8).repeatForever(autoreverses: false)
										: .default,
									value: _updateCheckRotation
								)
						}
						.disabled(updateManager.isChecking)
						.accessibilityLabel(.localized("Check for Updates"))
					}
					
					NBToolbarMenu(
						systemImage: "plus",
						style: .icon,
						placement: .topBarTrailing
					) {
						_importActions()
					}
				}
			}
			.environment(\.editMode, $_editMode)
			.sheet(item: $_selectedInfoAppPresenting) { app in
				LibraryInfoView(app: app.base)
			}
			.sheet(item: $_selectedInstallAppPresenting) { app in
				InstallPreviewView(app: app.base, isSharing: app.archive)
					.presentationDetents([.height(200)])
					.presentationDragIndicator(.visible)
			}
			.fullScreenCover(item: $_selectedSigningAppPresenting) { app in
				SigningView(app: app.base)
					.compatNavigationTransition(id: app.base.uuid ?? "", ns: _namespace)
			}
			#if targetEnvironment(macCatalyst)
			.fileImporter(
				isPresented: $_isImportingPresenting,
				allowedContentTypes: [.ipa, .tipa],
				allowsMultipleSelection: true
			) { result in
				guard let urls = try? result.get() else { return }
				for url in urls {
					let id = "FeatherManualDownload_\(UUID().uuidString)"
					let dl = downloadManager.startArchive(from: url, id: id)
					try? downloadManager.handlePachageFile(url: url, dl: dl)
				}
			}
			#else
			.sheet(isPresented: $_isImportingPresenting) {
				FileImporterRepresentableView(
					allowedContentTypes:  [.ipa, .tipa],
					allowsMultipleSelection: true,
					onDocumentsPicked: { urls in
						guard !urls.isEmpty else { return }
						
						for url in urls {
							let id = "FeatherManualDownload_\(UUID().uuidString)"
							let dl = downloadManager.startArchive(from: url, id: id)
							try? downloadManager.handlePachageFile(url: url, dl: dl)
						}
					}
				)
				.ignoresSafeArea()
			}
			#endif
			.alert(.localized("Import from URL"), isPresented: $_isDownloadingPresenting) {
				TextField(.localized("URL"), text: $_alertDownloadString)
					.textInputAutocapitalization(.never)
				Button(.localized("Cancel"), role: .cancel) {
					_alertDownloadString = ""
				}
				Button(.localized("OK")) {
					if let url = URL(string: _alertDownloadString) {
						_ = downloadManager.startDownload(from: url, id: "FeatherManualDownload_\(UUID().uuidString)")
					}
				}
			}
			.alert(.localized("Error"), isPresented: Binding(
				get: { _deletionError != nil },
				set: { if !$0 { _deletionError = nil } }
			), presenting: _deletionError) { _ in
				Button(.localized("OK"), role: .cancel) {}
			} message: { error in
				Text(error)
			}
			.onReceive(NotificationCenter.default.publisher(for: Notification.Name("Feather.installApp"))) { _ in
				if let latest = _signedApps.first {
					_selectedInstallAppPresenting = AnyApp(base: latest)
				}
			}
			.onChange(of: _editMode) { mode in
				if mode == .inactive {
					_selectedAppUUIDs.removeAll()
				}
			}
			.onChange(of: updateManager.isChecking) { isChecking in
				_handleUpdateCheckStateChange(isChecking)
			}
			.onChange(of: _fetchedAppIDs) { _, ids in
				_acknowledgeDeletions(fetchedIDs: ids)
			}
		}
	}
}

// MARK: - Extension: View
extension LibraryView {
	private func _libraryCell(for presentation: LibraryCellView.Presentation) -> some View {
		let id = presentation.id
		return LibraryCellView(
			app: presentation,
			selectedInfoAppPresenting: $_selectedInfoAppPresenting,
			selectedSigningAppPresenting: $_selectedSigningAppPresenting,
			selectedInstallAppPresenting: $_selectedInstallAppPresenting,
			selectedAppUUIDs: $_selectedAppUUIDs,
			resolveApp: { _liveApp(with: id) },
			onSwipeDelete: { _deleteApps(with: [id], animation: nil) },
			onContextDelete: { _deleteApps(with: [id], animation: .snappy) }
		)
		.compatMatchedTransitionSource(id: presentation.uuid ?? "", ns: _namespace)
	}

	@ViewBuilder
	private func _importActions() -> some View {
		Button(.localized("Import from Files"), systemImage: "folder") {
			_isImportingPresenting = true
		}
		Button(.localized("Import from URL"), systemImage: "globe") {
			_isDownloadingPresenting = true
		}
	}
}

// MARK: - Extension: Library Deletion
extension LibraryView {
	private func _swipeDeleteAction(for rows: [LibraryCellView.Presentation]) -> ((IndexSet) -> Void)? {
		guard horizontalSizeClass == .compact, !_editMode.isEditing else { return nil }
		return { offsets in
			// The List supplies offsets in the displayed order for this swipe.
			let ids = offsets.compactMap { rows.indices.contains($0) ? rows[$0].id : nil }
			_deleteApps(with: ids, animation: .default)
		}
	}

	private func _liveApp(with id: NSManagedObjectID) -> AppInfoPresentable? {
		guard _pendingAppDeletions[id] == nil,
			  let record = Storage.shared.context.registeredObject(for: id),
			  !record.isDeleted
		else {
			return nil
		}
		return record as? AppInfoPresentable
	}

	private func _deleteApps(with ids: [NSManagedObjectID], animation: Animation?) {
		let targets = ids.filter { _liveApp(with: $0) != nil }
		guard !targets.isEmpty else { return }

		let markPending = {
			for id in targets {
				_pendingAppDeletions[id] = .saving
			}
		}
		if let animation {
			withAnimation(animation, markPending)
		} else {
			// The destructive swipe already owns the row's exit animation.
			markPending()
		}

		Task { @MainActor in
			for id in targets {
				do {
					try await Storage.shared.deleteLibraryApp(with: id)
					_pendingAppDeletions[id] = .saved
					_acknowledgeDeletions(fetchedIDs: _fetchedAppIDs)
				} catch {
					withAnimation(.snappy) {
						_pendingAppDeletions[id] = nil
					}
					_deletionError = [_deletionError, error.localizedDescription]
						.compactMap { $0 }
						.joined(separator: "\n")
				}
			}
		}
	}

	private func _acknowledgeDeletions(fetchedIDs: Set<NSManagedObjectID>) {
		let acknowledged = _pendingAppDeletions.keys.filter {
			_pendingAppDeletions[$0] == .saved && !fetchedIDs.contains($0)
		}
		for id in acknowledged {
			_pendingAppDeletions[id] = nil
		}
	}

	private func _bulkDeleteSelectedApps() {
		let matchingApps: [NSManagedObject & AppInfoPresentable] =
			_matchingApps(from: _signedApps, scope: .signed) +
			_matchingApps(from: _importedApps, scope: .imported)
		let selectedIDs = matchingApps.compactMap { app -> NSManagedObjectID? in
			guard let uuid = app.uuid, _selectedAppUUIDs.contains(uuid) else { return nil }
			return app.objectID
		}
		_deleteApps(with: selectedIDs, animation: .snappy)
		_selectedAppUUIDs.removeAll()
	}
	
	private func _checkForUpdates() async {
		let localApps = _signedApps.map { $0 as AppInfoPresentable } + _importedApps.map { $0 as AppInfoPresentable }
		await updateManager.checkForUpdates(
			sources: Array(_sources),
			localApps: localApps
		)
	}
	
	private func _handleUpdateCheckStateChange(_ isChecking: Bool) {
		if isChecking {
			_isUpdateCheckCompleteVisible = false
			_updateCheckRotation = 0
			withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) {
				_updateCheckRotation = 360
			}
		} else {
			withAnimation(.none) {
				_updateCheckRotation = 0
			}
			
			_isUpdateCheckCompleteVisible = true
			Task { @MainActor in
				try? await Task.sleep(nanoseconds: 900_000_000)
				if !updateManager.isChecking {
					_isUpdateCheckCompleteVisible = false
				}
			}
		}
	}
}

// MARK: - Extension: View (Sort)
extension LibraryView {
	enum Scope: CaseIterable {
		case all
		case signed
		case imported
		
		var displayName: String {
			switch self {
			case .all: return .localized("All")
			case .signed: return .localized("Signed")
			case .imported: return .localized("Imported")
			}
		}
	}
}
