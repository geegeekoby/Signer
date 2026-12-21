//
//  LibraryAppIconView.swift
//  Assign
//
//  Created by samara on 11.04.2025.
//

import SwiftUI
import NimbleExtensions
import NimbleViews

// MARK: - View
struct LibraryCellView: View {
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@Environment(\.editMode) private var editMode
	@ObservedObject private var updateManager = UpdateManager.shared
	@State private var _signedUpdateConfirmation: AppUpdate?
	@State private var _isSignedUpdateConfirmationPresented = false

	var certInfo: Date.ExpirationInfo? {
		Storage.shared.getCertificate(from: app)?.expiration?.expirationInfo()
	}
	
	var certRevoked: Bool {
		Storage.shared.getCertificate(from: app)?.revoked == true
	}
	
	var app: AppInfoPresentable
	@Binding var selectedInfoAppPresenting: AnyApp?
	@Binding var selectedSigningAppPresenting: AnyApp?
	@Binding var selectedInstallAppPresenting: AnyApp?
	@Binding var selectedAppUUIDs: Set<String>
	
	// MARK: Selections
	private var _isSelected: Bool {
		guard let uuid = app.uuid else { return false }
		return selectedAppUUIDs.contains(uuid)
	}
	
	private func _toggleSelection() {
		guard let uuid = app.uuid else { return }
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
		
		HStack(spacing: AssignTheme.Space.m + 2) {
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
			
			_appIcon(for: app)
			
			VStack(alignment: .leading, spacing: AssignTheme.Space.xs) {
				Text(app.name ?? .localized("Unknown"))
					.font(AssignFont.rowTitle)
					.lineLimit(2)
				Text(_desc)
					.font(.caption)
					.foregroundStyle(.secondary)
					.lineLimit(1)
				_statusBadge()
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			.accessibilityElement(children: .combine)
			
			if !isEditing {
				_buttonActions(for: app)
			}
		}
		.padding(isRegular ? 12 : 0)
		.background(
			isRegular
				? RoundedRectangle(cornerRadius: AssignTheme.Radius.card, style: .continuous)
				.fill(_isSelected && isEditing ? AssignTheme.accentSoft : AssignTheme.surface)
				: nil
		)
		.contentShape(Rectangle())
		.onDrag { AssignDrop.itemProvider(for: app) }
		.onTapGesture {
			if isEditing {
				_toggleSelection()
			}
		}
		.swipeActions {
			if !isEditing {
				_actions(for: app)
			}
		}
		.swipeActions(edge: .leading, allowsFullSwipe: true) {
			if !isEditing {
				Button(app.isSigned ? String.localized("Re-sign") : String.localized("Sign"), systemImage: "signature") {
					AssignHaptics.tap()
					selectedSigningAppPresenting = AnyApp(base: app)
				}
				.tint(AssignTheme.accent)
			}
		}
		.animation(AssignTheme.spring, value: isEditing)
		.contextMenu {
			if !isEditing {
				_contextActions(for: app)
				Divider()
				_contextActionsExtra(for: app)
				Divider()
				_actions(for: app)
			}
		}
		.confirmationDialog(
			.localized("Update Available"),
			isPresented: $_isSignedUpdateConfirmationPresented,
			titleVisibility: .visible
		) {
			Button(.localized("Install Current Version"), systemImage: "square.and.arrow.down") {
				selectedInstallAppPresenting = AnyApp(base: app)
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
			return "\(version) · \(id)"
		} else {
			return .localized("Unknown")
		}
	}
}


// MARK: - Extension: View
extension LibraryCellView {
	private var _daysLeft: Int? {
		AssignExpiry.daysLeft(Storage.shared.getCertificate(from: app)?.expiration)
	}

	@ViewBuilder
	private func _statusBadge() -> some View {
		if app.isSigned {
			let days = _daysLeft
			if certRevoked || days != nil {
				AssignBadge(
					text: AssignExpiry.label(days: days, revoked: certRevoked),
					systemImage: AssignExpiry.icon(days: days, revoked: certRevoked),
					tone: AssignExpiry.tone(days: days, revoked: certRevoked)
				)
			} else {
				AssignBadge(text: .localized("Signed"), tone: .success)
			}
		} else if updateManager.update(for: app) != nil {
			AssignBadge(text: .localized("Update available"), systemImage: "arrow.down.circle.fill", tone: .info)
		}
	}

	private func _pill(_ title: String, prominent: Bool) -> some View {
		Text(title)
			.font(.system(.subheadline, design: .rounded).weight(.bold))
			.lineLimit(1)
			.foregroundStyle(prominent ? Color.white : AssignTheme.accent)
			.padding(.horizontal, AssignTheme.Space.m + 2)
			.padding(.vertical, AssignTheme.Space.s - 1)
			.background(Capsule().fill(prominent ? AnyShapeStyle(AssignTheme.accentGradient) : AnyShapeStyle(AssignTheme.accentSoft)))
			.fixedSize()
	}

	private func _appIcon(for app: AppInfoPresentable) -> some View {
		FRAppIconView(app: app, size: 57)
			.overlay(alignment: .topTrailing) {
				if updateManager.update(for: app) != nil {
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
	private func _actions(for app: AppInfoPresentable) -> some View {
		Button(.localized("Delete"), systemImage: "trash", role: .destructive) {
			Storage.shared.deleteApp(for: app)
		}
	}
	
	@ViewBuilder
	private func _contextActions(for app: AppInfoPresentable) -> some View {
		Button(.localized("Get Info"), systemImage: "info.circle") {
			selectedInfoAppPresenting = AnyApp(base: app)
		}
	}
	
	@ViewBuilder
	private func _contextActionsExtra(for app: AppInfoPresentable) -> some View {
		if let update = updateManager.update(for: app) {
			Button(.localized("Update"), systemImage: "arrow.down.circle") {
				if app.isSigned {
					_signedUpdateConfirmation = update
					_isSignedUpdateConfirmationPresented = true
				} else {
					_startUpdateDownload(update)
				}
			}
		}
		
		if app.isSigned, let id = app.identifier {
			Button(.localized("Open"), systemImage: "app.badge.checkmark") {
				UIApplication.openApp(with: id)
			}
		}

		Button(app.isSigned ? String.localized("Re-sign…") : String.localized("Sign…"), systemImage: "signature") {
			selectedSigningAppPresenting = AnyApp(base: app)
		}

		// 2.13.30: an imported IPA that is already signed can be installed as it is, through iOS's own installer.
		if !app.isSigned, CertificateInstallRoute.hasBundleSignature(app) {
			Button(.localized("Install"), systemImage: "square.and.arrow.down") {
				selectedInstallAppPresenting = AnyApp(base: app)
			}
		}

		if app.isSigned {
			Menu {
				Button(.localized("Install on this iPhone"), systemImage: "iphone.and.arrow.forward") {
					DirectInstallPresenter.shared.job = DirectInstallJob(kind: .signed, app: app, title: app.name ?? "App")
				}
				Button(.localized("Install with install method"), systemImage: "square.and.arrow.down") {
					selectedInstallAppPresenting = AnyApp(base: app)
				}
			} label: {
				Label(String.localized("Install"), systemImage: "square.and.arrow.down")
			}
		}

		Button(.localized("Run in Assign"), systemImage: "play.rectangle") {
			AssignActionPresenter.shared.runApp = AnyApp(base: app)
		}
		Button(.localized("Export IPA"), systemImage: "square.and.arrow.up") {
			AssignHaptics.tap()
			selectedInstallAppPresenting = AnyApp(base: app, archive: true)
		}

		Button(.localized("Decompile IPA"), systemImage: "doc.text.magnifyingglass") {
			AssignHaptics.tap()
			AssignDecompileAction.run(app)
		}
	}
	
	@ViewBuilder
	private func _buttonActions(for app: AppInfoPresentable) -> some View {
		Group {
			if let update = updateManager.update(for: app) {
				if app.isSigned {
					Button {
						_signedUpdateConfirmation = update
						_isSignedUpdateConfirmationPresented = true
					} label: {
						_pill(.localized("Install"), prominent: true)
					}
				} else {
					Button {
						_startUpdateDownload(update)
					} label: {
						_pill(.localized("Update"), prominent: false)
					}
				}
			} else if app.isSigned {
				Button {
					selectedInstallAppPresenting = AnyApp(base: app)
				} label: {
					_pill(.localized("Install"), prominent: true)
				}
			} else if CertificateInstallRoute.hasBundleSignature(app) {
				// 2.13.30: already signed, so it can be installed without signing again and without pairing.
				Button {
					selectedInstallAppPresenting = AnyApp(base: app)
				} label: {
					_pill(.localized("Install"), prominent: true)
				}
			} else {
				Button {
					selectedSigningAppPresenting = AnyApp(base: app)
				} label: {
					_pill(.localized("Sign"), prominent: false)
				}
			}
		}
		.buttonStyle(.borderless)
	}
	
	private func _startUpdateDownload(_ update: AppUpdate) {
		_ = DownloadManager.shared.startDownload(
			from: update.downloadURL,
			id: "AssignManualDownload_Update_\(update.localUUID)",
			sourceProvenance: update.sourceProvenance
		)
	}
}
