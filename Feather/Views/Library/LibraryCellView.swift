//
//  LibraryAppIconView.swift
//  Feather
//
//  Created by samara on 11.04.2025.
//

import SwiftUI
import CoreData
import NimbleExtensions
import NimbleViews

// MARK: - View
struct LibraryCellView: View {
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@Environment(\.editMode) private var editMode
	@ObservedObject private var updateManager = UpdateManager.shared
	@State private var _signedUpdateConfirmation: AppUpdate?
	@State private var _isSignedUpdateConfirmationPresented = false

	struct Presentation {
		let id: NSManagedObjectID
		let uuid: String?
		let name: String?
		let version: String?
		let identifier: String?
		let isSigned: Bool
		let certInfo: Date.ExpirationInfo?
		let certRevoked: Bool
		let directory: URL?

		init(app: NSManagedObject & AppInfoPresentable) {
			let certificate = Storage.shared.getCertificate(from: app)
			id = app.objectID
			uuid = app.uuid
			name = app.name
			version = app.version
			identifier = app.identifier
			isSigned = app.isSigned
			certInfo = certificate?.expiration?.expirationInfo()
			certRevoked = certificate?.revoked == true
			directory = Storage.shared.getUuidDirectory(for: app)
		}
	}
	
	let app: Presentation
	@Binding var selectedInfoAppPresenting: AnyApp?
	@Binding var selectedSigningAppPresenting: AnyApp?
	@Binding var selectedInstallAppPresenting: AnyApp?
	@Binding var selectedAppUUIDs: Set<String>
	let resolveApp: () -> AppInfoPresentable?
	let onSwipeDelete: () -> Void
	let onContextDelete: () -> Void
	
	// MARK: Selections
	private var _isSelected: Bool {
		guard let uuid = app.uuid else { return false }
		return selectedAppUUIDs.contains(uuid)
	}
	
	private func _toggleSelection() {
		guard let uuid = app.uuid, resolveApp() != nil else { return }
		if selectedAppUUIDs.contains(uuid) {
			selectedAppUUIDs.remove(uuid)
		} else {
			selectedAppUUIDs.insert(uuid)
		}
	}
	
	// MARK: Body
	var body: some View {
		let isRegular = horizontalSizeClass != .compact
		let isEditing = editMode?.wrappedValue == .active
		
		let row = HStack(spacing: 18) {
			if isEditing {
				Button {
					_toggleSelection()
				} label: {
					Image(systemName: _isSelected ? "checkmark.circle.fill" : "circle")
						.foregroundColor(_isSelected ? .accentColor : .secondary)
						.font(.title2)
				}
				.buttonStyle(.borderless)
			}
			
			_appIcon()
			
			NBTitleWithSubtitleView(
				title: app.name ?? .localized("Unknown"),
				subtitle: _desc,
				linelimit: 0
			)
			
			if !isEditing {
				_buttonActions()
			}
		}
		.padding(isRegular ? 12 : 0)
		.background(
			isRegular
				? RoundedRectangle(cornerRadius: 18, style: .continuous)
				.fill(_isSelected && isEditing ? Color.accentColor.opacity(0.1) : Color(.quaternarySystemFill))
				: nil
		)
		.contentShape(Rectangle())
		.onTapGesture {
			if isEditing {
				_toggleSelection()
			}
		}
		Group {
			if isRegular {
				row.swipeActions(edge: .trailing, allowsFullSwipe: true) {
					if !isEditing {
						Button(.localized("Delete"), systemImage: "trash", role: .destructive) {
							onSwipeDelete()
						}
					}
				}
			} else {
				row
			}
		}
		.contextMenu {
			if !isEditing {
				_contextActions()
				Divider()
				_contextActionsExtra()
				Divider()
				Button(.localized("Delete"), systemImage: "trash", role: .destructive) {
					onContextDelete()
				}
			}
		}
		.confirmationDialog(
			.localized("Update Available"),
			isPresented: $_isSignedUpdateConfirmationPresented,
			titleVisibility: .visible
		) {
			Button(.localized("Install Current Version"), systemImage: "square.and.arrow.down") {
				_present($selectedInstallAppPresenting)
			}
			if let update = _signedUpdateConfirmation {
				Button(.localized("Download Update"), systemImage: "arrow.down.circle") {
					_startUpdateDownload(update)
				}
			}
			Button(.localized("Cancel"), role: .cancel) {}
		} message: {
			if let update = _signedUpdateConfirmation {
				Text(verbatim: "\(update.appName) \(update.remoteVersion)")
			}
		}
	}
	
	private var _desc: String {
		if let version = app.version, let id = app.identifier {
			return "\(version) • \(id)"
		} else {
			return .localized("Unknown")
		}
	}
}


// MARK: - Extension: View
extension LibraryCellView {
	private var _appUpdate: AppUpdate? {
		app.uuid.flatMap { updateManager.updates[$0] }
	}

	private func _appIcon() -> some View {
		FRAppIconView(appDirectory: app.directory, size: 57)
			.overlay(alignment: .topTrailing) {
				if _appUpdate != nil {
					Image(systemName: "arrow.down.circle.fill")
						.font(.system(size: 18, weight: .semibold))
						.symbolRenderingMode(.palette)
						.foregroundStyle(.white, Color.accentColor)
						.background(
							Circle()
								.fill(Color(.systemBackground))
								.frame(width: 20, height: 20)
						)
						.offset(x: 5, y: -5)
						.accessibilityLabel(.localized("Update Available"))
				}
			}
	}
	
	@ViewBuilder
	private func _contextActions() -> some View {
		Button(.localized("Get Info"), systemImage: "info.circle") {
			_present($selectedInfoAppPresenting)
		}
	}
	
	@ViewBuilder
	private func _contextActionsExtra() -> some View {
		if let update = _appUpdate {
			Button(.localized("Update"), systemImage: "arrow.down.circle") {
				_selectUpdate(update)
			}
		}
		
		if app.isSigned {
			if let id = app.identifier {
				Button(.localized("Open"), systemImage: "app.badge.checkmark") {
					guard resolveApp() != nil else { return }
					UIApplication.openApp(with: id)
				}
			}
			Button(.localized("Install"), systemImage: "square.and.arrow.down") {
				_present($selectedInstallAppPresenting)
			}
			Button(.localized("Re-sign"), systemImage: "signature") {
				_present($selectedSigningAppPresenting)
			}
			Button(.localized("Export"), systemImage: "square.and.arrow.up") {
				_present($selectedInstallAppPresenting, archive: true)
			}
		} else {
			Button(.localized("Install"), systemImage: "square.and.arrow.down") {
				_present($selectedInstallAppPresenting)
			}
			Button(.localized("Sign"), systemImage: "signature") {
				_present($selectedSigningAppPresenting)
			}
		}
	}
	
	@ViewBuilder
	private func _buttonActions() -> some View {
		Group {
			if let update = _appUpdate {
				if app.isSigned {
					Button {
						_selectUpdate(update)
					} label: {
						FRExpirationPillView(
							title: .localized("Install"),
							revoked: app.certRevoked,
							expiration: app.certInfo
						)
					}
				} else {
					Button {
						_startUpdateDownload(update)
					} label: {
						FRExpirationPillView(
							title: .localized("Update"),
							revoked: false,
							expiration: nil
						)
					}
				}
			} else if app.isSigned {
				Button {
					_present($selectedInstallAppPresenting)
				} label: {
					FRExpirationPillView(
						title: .localized("Install"),
						revoked: app.certRevoked,
						expiration: app.certInfo
					)
				}
			} else {
				Button {
					_present($selectedSigningAppPresenting)
				} label: {
					FRExpirationPillView(
						title: .localized("Sign"),
						revoked: false,
						expiration: nil
					)
				}
			}
		}
		.buttonStyle(.borderless)
	}

	private func _present(_ selection: Binding<AnyApp?>, archive: Bool = false) {
		guard let app = resolveApp() else { return }
		selection.wrappedValue = AnyApp(base: app, archive: archive)
	}

	private func _selectUpdate(_ update: AppUpdate) {
		if app.isSigned {
			guard resolveApp() != nil else { return }
			_signedUpdateConfirmation = update
			_isSignedUpdateConfirmationPresented = true
		} else {
			_startUpdateDownload(update)
		}
	}
	
	private func _startUpdateDownload(_ update: AppUpdate) {
		guard resolveApp() != nil else { return }
		_ = DownloadManager.shared.startDownload(
			from: update.downloadURL,
			id: "FeatherManualDownload_Update_\(update.localUUID)",
			sourceProvenance: update.sourceProvenance
		)
	}
}
