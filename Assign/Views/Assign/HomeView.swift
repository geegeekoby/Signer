//
//  HomeView.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

import SwiftUI
import CoreData
import NimbleViews

/// Dashboard: identity health, quick actions and recent apps.
struct HomeView: View {
	@AppStorage("Assign.selectedCert") private var _storedSelectedCert: Int = 0
	@ObservedObject private var _appleID = AppleIDManager.shared
	@ObservedObject private var _hosted = AssignAppsManager.shared
	@StateObject private var _downloadManager = DownloadManager.shared

	@State private var _isSettingsPresenting = false
	@State private var _isImportingPresenting = false
	@State private var _isURLPresenting = false
	@State private var _urlString = ""
	@State private var _signingApp: AnyApp?
	@State private var _installApp: AnyApp?

	@FetchRequest(
		entity: CertificatePair.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)],
		animation: .snappy
	) private var _certificates: FetchedResults<CertificatePair>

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

	private var _selectedCertificate: CertificatePair? {
		guard _storedSelectedCert >= 0, _storedSelectedCert < _certificates.count else { return nil }
		return _certificates[_storedSelectedCert]
	}

	private var _recentApps: [AppInfoPresentable] {
		let signed: [(Date, AppInfoPresentable)] = _signedApps.prefix(6).map { ($0.date ?? .distantPast, $0 as AppInfoPresentable) }
		let imported: [(Date, AppInfoPresentable)] = _importedApps.prefix(6).map { ($0.date ?? .distantPast, $0 as AppInfoPresentable) }
		return (signed + imported).sorted { $0.0 > $1.0 }.prefix(6).map { $0.1 }
	}

	var body: some View {
		NavigationStack {
			ScrollView {
				VStack(spacing: 18) {
					_identityCard()
					_quickActions()
					_stats()
					_recent()
				}
				.padding(.horizontal)
				.padding(.bottom, 24)
			}
			.background(Color(.systemGroupedBackground).ignoresSafeArea())
			.navigationTitle(.localized("Home"))
			.toolbar {
				ToolbarItem(placement: .topBarTrailing) {
					Button {
						_isSettingsPresenting = true
					} label: {
						Image(systemName: "gearshape.fill")
					}
					.accessibilityLabel(.localized("Settings"))
				}
			}
			.sheet(isPresented: $_isSettingsPresenting) {
				SettingsView()
			}
			.sheet(isPresented: $_isImportingPresenting) {
				FileImporterRepresentableView(
					allowedContentTypes: [.ipa, .tipa],
					allowsMultipleSelection: true,
					onDocumentsPicked: { urls in
						for url in urls {
							let id = "AssignManualDownload_\(UUID().uuidString)"
							let dl = _downloadManager.startArchive(from: url, id: id)
							try? _downloadManager.handlePachageFile(url: url, dl: dl)
						}
					}
				)
				.ignoresSafeArea()
			}
			.alert(.localized("Import from URL"), isPresented: $_isURLPresenting) {
				TextField(.localized("URL"), text: $_urlString)
					.textInputAutocapitalization(.never)
				Button(.localized("Cancel"), role: .cancel) { _urlString = "" }
				Button(.localized("OK")) {
					if let url = URL(string: _urlString) {
						_ = _downloadManager.startDownload(from: url, id: "AssignManualDownload_\(UUID().uuidString)")
					}
					_urlString = ""
				}
			}
			.fullScreenCover(item: $_signingApp) { app in
				SigningView(app: app.base)
			}
			.sheet(item: $_installApp) { app in
				InstallPreviewView(app: app.base, isSharing: app.archive)
					.presentationDetents([.height(200)])
					.presentationDragIndicator(.visible)
			}
		}
	}

	// MARK: Identity
	@ViewBuilder
	private func _identityCard() -> some View {
		let cert = _selectedCertificate
		let decoded = cert.flatMap { Storage.shared.getProvisionFileDecoded(for: $0) }
		let days = AssignExpiry.daysLeft(cert?.expiration)
		let revoked = cert?.revoked == true
		let tone = AssignExpiry.color(days: days, revoked: revoked)

		VStack(alignment: .leading, spacing: 14) {
			HStack(alignment: .top) {
				VStack(alignment: .leading, spacing: 4) {
					Text(.localized("Signing identity"))
						.font(.caption.weight(.semibold))
						.textCase(.uppercase)
						.foregroundStyle(.white.opacity(0.7))
					Text(cert?.nickname ?? decoded?.Name ?? String.localized("No certificate yet"))
						.font(.system(.title2, design: .rounded).weight(.bold))
						.foregroundStyle(.white)
						.lineLimit(2)
					if let team = decoded?.TeamName {
						Text(team).font(.footnote).foregroundStyle(.white.opacity(0.7))
					}
				}
				Spacer()
				Image(systemName: cert == nil ? "seal" : (revoked ? "xmark.seal.fill" : "checkmark.seal.fill"))
					.font(.system(size: 34, weight: .semibold))
					.foregroundStyle(cert == nil ? .white.opacity(0.6) : tone)
			}

			if cert != nil {
				HStack(spacing: 8) {
					Circle().fill(tone).frame(width: 8, height: 8)
					Text(AssignExpiry.label(days: days, revoked: revoked))
						.font(.subheadline.weight(.semibold))
						.foregroundStyle(.white)
					if let exp = cert?.expiration {
						Text("· \(exp.formatted(date: .abbreviated, time: .omitted))")
							.font(.subheadline)
							.foregroundStyle(.white.opacity(0.7))
					}
				}
			}

			HStack(spacing: 10) {
				NavigationLink {
					CertificatesView()
				} label: {
					Label(cert == nil ? String.localized("Add Certificate") : String.localized("Certificates"), systemImage: "person.text.rectangle")
				}
				.buttonStyle(AssignPillButtonStyle())
				NavigationLink {
					AppleIDView()
				} label: {
					Label(_appleID.signedInAppleID == nil ? String.localized("Use Apple ID") : String.localized("Apple ID"), systemImage: "person.crop.circle")
				}
				.buttonStyle(AssignPillButtonStyle(prominent: false))
			}
		}
		.padding(18)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(
			RoundedRectangle(cornerRadius: 26, style: .continuous).fill(AssignTheme.heroGradient)
		)
		.padding(.top, 4)
	}

	// MARK: Quick actions
	@ViewBuilder
	private func _quickActions() -> some View {
		VStack(spacing: 10) {
			AssignSectionTitle(title: .localized("Quick actions"), systemImage: "bolt.fill")
			LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
				_actionTile(.localized("Import IPA"), systemImage: "square.and.arrow.down.fill") { _isImportingPresenting = true }
				_actionTile(.localized("From URL"), systemImage: "link") { _isURLPresenting = true }
				_actionTile(.localized("Quick Sign"), systemImage: "signature") {
					if let latest = _importedApps.first {
						_signingApp = AnyApp(base: latest)
					} else {
						_isImportingPresenting = true
					}
				}
				NavigationLink {
					AssignAppsView()
				} label: {
					_tileLabel(.localized("Assign Apps"), systemImage: "square.stack.3d.up.fill")
				}
				.buttonStyle(.plain)
			}
			NavigationLink {
				SignForDeviceView()
			} label: {
				_tileLabel(.localized("Sign for another device"), systemImage: "iphone.gen3.radiowaves.left.and.right")
			}
			.buttonStyle(.plain)
		}
	}

	private func _actionTile(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			_tileLabel(title, systemImage: systemImage)
		}
		.buttonStyle(.plain)
	}

	private func _tileLabel(_ title: String, systemImage: String) -> some View {
		HStack(spacing: 10) {
			Image(systemName: systemImage)
				.font(.system(size: 17, weight: .semibold))
				.foregroundStyle(.white)
				.frame(width: 34, height: 34)
				.background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AssignTheme.accentGradient))
			Text(title)
				.font(.system(.subheadline, design: .rounded).weight(.semibold))
				.foregroundStyle(.primary)
			Spacer(minLength: 0)
		}
		.padding(12)
		.background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
	}

	// MARK: Stats
	@ViewBuilder
	private func _stats() -> some View {
		HStack(spacing: 10) {
			_stat(_importedApps.count, .localized("Unsigned"), "shippingbox")
			_stat(_signedApps.count, .localized("Signed"), "checkmark.seal")
			_stat(_hosted.apps.count, .localized("In Assign"), "play.rectangle")
		}
	}

	private func _stat(_ value: Int, _ title: String, _ icon: String) -> some View {
		VStack(alignment: .leading, spacing: 4) {
			Image(systemName: icon).foregroundStyle(AssignTheme.accent)
			Text("\(value)").font(.system(.title2, design: .rounded).weight(.bold))
			Text(title).font(.caption).foregroundStyle(.secondary)
		}
		.padding(12)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
	}

	// MARK: Recent
	@ViewBuilder
	private func _recent() -> some View {
		VStack(spacing: 10) {
			AssignSectionTitle(title: .localized("Recent apps"), systemImage: "clock.fill")
			let apps = _recentApps
			if apps.isEmpty {
				AssignCard {
					AssignEmptyState(
						systemImage: "shippingbox",
						title: .localized("Nothing here yet"),
						message: .localized("Import an IPA or grab one from Discover to get started.")
					) {
						Button(.localized("Import IPA")) { _isImportingPresenting = true }
							.buttonStyle(AssignPillButtonStyle())
					}
				}
			} else {
				AssignCard(padding: 6) {
					ForEach(Array(apps.enumerated()), id: \.offset) { index, app in
						Button {
							if app.isSigned {
								_installApp = AnyApp(base: app)
							} else {
								_signingApp = AnyApp(base: app)
							}
						} label: {
							HStack(spacing: 12) {
								FRAppIconView(app: app, size: 44)
								VStack(alignment: .leading, spacing: 2) {
									Text(app.name ?? .localized("Unknown"))
										.font(.system(.body, design: .rounded).weight(.semibold))
										.foregroundStyle(.primary)
									Text([app.version, app.identifier].compactMap { $0 }.joined(separator: " · "))
										.font(.caption)
										.foregroundStyle(.secondary)
										.lineLimit(1)
								}
								Spacer()
								Text(app.isSigned ? String.localized("Install") : String.localized("Sign"))
									.font(.caption.weight(.bold))
									.padding(.horizontal, 12)
									.padding(.vertical, 6)
									.foregroundStyle(app.isSigned ? Color.white : AssignTheme.accent)
									.background(Capsule().fill(app.isSigned ? AnyShapeStyle(AssignTheme.accentGradient) : AnyShapeStyle(AssignTheme.accent.opacity(0.15))))
							}
							.padding(10)
							.contentShape(Rectangle())
						}
						.buttonStyle(.plain)
						if index < apps.count - 1 { Divider().padding(.leading, 66) }
					}
				}
			}
		}
	}
}
