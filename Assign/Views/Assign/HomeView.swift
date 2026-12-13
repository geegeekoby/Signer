//
//  HomeView.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

import SwiftUI
import CoreData
import NimbleViews

/// Dashboard: identity health, the main actions and recent apps.
struct HomeView: View {
	@AppStorage("Assign.selectedCert") private var _storedSelectedCert: Int = 0
	@ObservedObject private var _appleID = AppleIDManager.shared
	@ObservedObject private var _hosted = AssignAppsManager.shared
	@ObservedObject private var _direct = DirectInstallManager.shared
	@State private var _guideStart: SetupStep.Item?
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
		let signed: [(Date, AppInfoPresentable)] = _signedApps.prefix(5).map { ($0.date ?? .distantPast, $0 as AppInfoPresentable) }
		let imported: [(Date, AppInfoPresentable)] = _importedApps.prefix(5).map { ($0.date ?? .distantPast, $0 as AppInfoPresentable) }
		return (signed + imported).sorted { $0.0 > $1.0 }.prefix(5).map { $0.1 }
	}

	var body: some View {
		NavigationStack {
			ScrollView {
				VStack(spacing: AssignTheme.Space.xl) {
					_identityCard()
					_setupCard()
					_primaryActions()
					_stats()
					_recent()
				}
				.padding(.horizontal, AssignTheme.Space.l)
				.padding(.top, AssignTheme.Space.xs)
				.padding(.bottom, AssignTheme.Space.l)
			}
			.assignTabBarClearance()
			.assignDropImport()
			.background(AssignTheme.background.ignoresSafeArea())
			.navigationTitle(.localized("Home"))
			.toolbar {
				ToolbarItem(placement: .topBarTrailing) {
					Button {
						AssignHaptics.tap()
						_isSettingsPresenting = true
					} label: {
						Image(systemName: "gearshape")
					}
					.accessibilityLabel(Text(String.localized("Settings")))
				}
			}
			.sheet(item: $_guideStart) { item in
				SetupGuideView(start: item.step)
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
						if !urls.isEmpty { AssignHaptics.success() }
					}
				)
				.ignoresSafeArea()
			}
			.alert(.localized("Import from URL"), isPresented: $_isURLPresenting) {
				TextField(.localized("https://…/app.ipa"), text: $_urlString)
					.textInputAutocapitalization(.never)
					.keyboardType(.URL)
				Button(.localized("Cancel"), role: .cancel) { _urlString = "" }
				Button(.localized("Download")) {
					if let url = URL(string: _urlString.trimmingCharacters(in: .whitespacesAndNewlines)) {
						_ = _downloadManager.startDownload(from: url, id: "AssignManualDownload_\(UUID().uuidString)")
						AssignHaptics.success()
					}
					_urlString = ""
				}
			} message: {
				Text(String.localized("Paste a direct link to an .ipa file."))
			}
			.fullScreenCover(item: $_signingApp) { app in
				SigningView(app: app.base)
			}
			.sheet(item: $_installApp) { app in
				InstallPreviewView(app: app.base, isSharing: app.archive)
					.presentationDetents([.height(InstallPreviewView.sheetHeight), .medium])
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
		let tone = AssignExpiry.tone(days: days, revoked: revoked)

		VStack(alignment: .leading, spacing: AssignTheme.Space.l) {
			HStack(alignment: .top, spacing: AssignTheme.Space.m) {
				VStack(alignment: .leading, spacing: AssignTheme.Space.xs) {
					Text(.localized("Signing identity"))
						.font(AssignFont.overline)
						.textCase(.uppercase)
						.tracking(0.6)
						.foregroundStyle(.white.opacity(0.65))
					Text(cert?.nickname ?? decoded?.Name ?? String.localized("Not set up yet"))
						.font(AssignFont.title)
						.foregroundStyle(.white)
						.lineLimit(2)
						.minimumScaleFactor(0.8)
					if let team = decoded?.TeamName {
						Text(team).font(.footnote).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
					} else if cert == nil {
						Text(.localized("Add a certificate or sign in with an Apple ID to start signing."))
							.font(.footnote)
							.foregroundStyle(.white.opacity(0.7))
							.fixedSize(horizontal: false, vertical: true)
					}
				}
				Spacer(minLength: 0)
				Image(systemName: cert == nil ? "seal" : AssignExpiry.icon(days: days, revoked: revoked))
					.font(.system(size: 30, weight: .semibold))
					.foregroundStyle(cert == nil ? Color.white.opacity(0.5) : tone.color)
					.accessibilityHidden(true)
			}

			ViewThatFits(in: .horizontal) {
				HStack(spacing: AssignTheme.Space.s) { _heroBadges(cert: cert, days: days, revoked: revoked, tone: tone) }
				VStack(alignment: .leading, spacing: AssignTheme.Space.s) { _heroBadges(cert: cert, days: days, revoked: revoked, tone: tone) }
			}

			if _appleID.signedInAppleID != nil {
				AssignUsageView(onDark: true)
			}

			HStack(spacing: AssignTheme.Space.s) {
				NavigationLink {
					CertificatesView()
				} label: {
					Label(cert == nil ? String.localized("Add Certificate") : String.localized("Certificates"), systemImage: "person.text.rectangle")
						.lineLimit(1)
				}
				.buttonStyle(AssignPillButtonStyle())
				NavigationLink {
					AppleIDView()
				} label: {
					Label(_appleID.signedInAppleID == nil ? String.localized("Use Apple ID") : String.localized("Apple ID"), systemImage: "person.crop.circle")
						.lineLimit(1)
				}
				.buttonStyle(_HeroSecondaryPill())
			}
		}
		.padding(AssignTheme.Space.xl)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(
			ZStack(alignment: .topTrailing) {
				RoundedRectangle(cornerRadius: AssignTheme.Radius.hero, style: .continuous).fill(AssignTheme.heroGradient)
				Circle()
					.fill(AssignTheme.accent.opacity(0.35))
					.frame(width: 180, height: 180)
					.blur(radius: 60)
					.offset(x: 50, y: -60)
					.accessibilityHidden(true)
			}
			.clipShape(RoundedRectangle(cornerRadius: AssignTheme.Radius.hero, style: .continuous))
		)
		.environment(\.colorScheme, .dark)
		.accessibilityElement(children: .contain)
	}

	@ViewBuilder
	private func _heroBadges(cert: CertificatePair?, days: Int?, revoked: Bool, tone: AssignTone) -> some View {
		if cert != nil {
			AssignBadge(text: AssignExpiry.label(days: days, revoked: revoked), tone: tone, onDark: true)
		}
		AssignBadge(
			text: _appleID.signedInAppleID == nil ? String.localized("Apple ID off") : String.localized("Apple ID on"),
			systemImage: _appleID.signedInAppleID == nil ? "person.crop.circle" : "person.crop.circle.badge.checkmark",
			tone: _appleID.signedInAppleID == nil ? .neutral : .success,
			onDark: true
		)
		AssignBadge(
			text: _direct.isReady ? String.localized("Install ready") : String.localized("Install not set up"),
			systemImage: _direct.isReady ? "iphone.and.arrow.forward" : "iphone.slash",
			tone: _direct.isReady ? .success : .warning,
			onDark: true
		)
	}

	// MARK: Setup checklist
	@ViewBuilder
	private func _setupCard() -> some View {
		let states = SetupStep.states(_direct, _appleID)
		let done = states.filter { $0 }.count
		if done < states.count {
			let next = SetupStep.allCases.first(where: { !states[$0.rawValue] }) ?? .appleID
			Button {
				AssignHaptics.tap()
				_guideStart = SetupStep.Item(step: next)
			} label: {
				VStack(alignment: .leading, spacing: AssignTheme.Space.m) {
					HStack {
						Text(String.localized("Finish setting up")).font(AssignFont.label).foregroundStyle(.primary)
						Spacer()
						Text(String.localized("%lld of %lld", arguments: done, states.count))
							.font(.caption.weight(.semibold).monospacedDigit())
							.foregroundStyle(.secondary)
					}
					AssignStepProgress(done: states)
					HStack(spacing: AssignTheme.Space.m) {
						AssignIconTile(systemImage: next.icon, size: 34, filled: false)
						VStack(alignment: .leading, spacing: AssignTheme.Space.xxs) {
							Text(String.localized("Next: %@", arguments: next.title)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
							Text(next.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
						}
						Spacer(minLength: 0)
						Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(AssignTheme.accent)
					}
				}
				.padding(AssignTheme.Space.l)
				.assignCardBackground()
			}
			.buttonStyle(AssignPressableStyle())
			.accessibilityHint(Text(String.localized("Opens the setup guide")))
		}
	}

	// MARK: Actions
	@ViewBuilder
	private func _primaryActions() -> some View {
		VStack(spacing: AssignTheme.Space.m) {
			Button {
				AssignHaptics.tap()
				_isImportingPresenting = true
			} label: {
				Label(String.localized("Import IPA"), systemImage: "square.and.arrow.down.fill")
			}
			.buttonStyle(AssignPrimaryButtonStyle())
			.accessibilityHint(Text(String.localized("Choose an .ipa from Files")))

			LazyVGrid(columns: [GridItem(.flexible(), spacing: AssignTheme.Space.m), GridItem(.flexible(), spacing: AssignTheme.Space.m)], spacing: AssignTheme.Space.m) {
				_actionTile(.localized("From URL"), subtitle: .localized("Paste a link"), systemImage: "link") {
					_isURLPresenting = true
				}
				_actionTile(
					.localized("Quick Sign"),
					subtitle: _importedApps.first?.name ?? String.localized("Latest import"),
					systemImage: "signature"
				) {
					if let latest = _importedApps.first {
						_signingApp = AnyApp(base: latest)
					} else {
						_isImportingPresenting = true
					}
				}
				NavigationLink {
					AssignAppsView()
				} label: {
					_tileLabel(.localized("Assign Apps"), subtitle: .localized("Run inside Assign"), systemImage: "square.stack.3d.up.fill")
				}
				.buttonStyle(AssignPressableStyle())
				_actionTile(
					.localized("Install setup"),
					subtitle: _direct.isReady ? String.localized("Ready") : String.localized("Not finished"),
					systemImage: "checklist"
				) {
					_guideStart = SetupStep.Item(step: SetupStep.allCases.first(where: { !$0.isDone(_direct, _appleID) }) ?? .vpn)
				}
			}
		}
	}

	private func _actionTile(_ title: String, subtitle: String, systemImage: String, action: @escaping () -> Void) -> some View {
		Button {
			AssignHaptics.tap()
			action()
		} label: {
			_tileLabel(title, subtitle: subtitle, systemImage: systemImage)
		}
		.buttonStyle(AssignPressableStyle())
	}

	private func _tileLabel(_ title: String, subtitle: String, systemImage: String) -> some View {
		VStack(alignment: .leading, spacing: AssignTheme.Space.s) {
			AssignIconTile(systemImage: systemImage, size: 34, filled: false)
			VStack(alignment: .leading, spacing: AssignTheme.Space.xxs) {
				Text(title)
					.font(AssignFont.label)
					.foregroundStyle(.primary)
					.lineLimit(1)
				Text(subtitle)
					.font(.caption)
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}
		}
		.padding(AssignTheme.Space.m + 2)
		.frame(maxWidth: .infinity, alignment: .leading)
		.assignCardBackground(radius: AssignTheme.Radius.card - 2)
		.contentShape(Rectangle())
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(.isButton)
	}

	// MARK: Stats
	@ViewBuilder
	private func _stats() -> some View {
		HStack(spacing: 0) {
			_stat(_importedApps.count, .localized("Unsigned"))
			Divider().frame(height: 28)
			_stat(_signedApps.count, .localized("Signed"))
			Divider().frame(height: 28)
			_stat(_hosted.apps.count, .localized("In Assign"))
		}
		.padding(.vertical, AssignTheme.Space.m)
		.assignCardBackground()
	}

	private func _stat(_ value: Int, _ title: String) -> some View {
		VStack(spacing: AssignTheme.Space.xxs) {
			Text("\(value)")
				.font(.system(.title3, design: .rounded).weight(.bold))
				.contentTransition(.numericText())
			Text(title).font(.caption).foregroundStyle(.secondary)
		}
		.frame(maxWidth: .infinity)
		.accessibilityElement(children: .combine)
	}

	// MARK: Recent
	@ViewBuilder
	private func _recent() -> some View {
		VStack(spacing: AssignTheme.Space.m) {
			HStack {
				AssignSectionTitle(title: .localized("Recent apps"), systemImage: "clock")
				if !_direct.records.isEmpty {
					Button {
						ExpiryReminders.refreshAll()
					} label: {
						Label(String.localized("Refresh all"), systemImage: "arrow.clockwise")
							.font(.footnote.weight(.semibold))
					}
					.buttonStyle(AssignPillButtonStyle(prominent: false))
					.fixedSize()
				}
			}
			let apps = _recentApps
			if apps.isEmpty {
				AssignCard {
					AssignEmptyState(
						systemImage: "shippingbox",
						title: .localized("Nothing here yet"),
						message: .localized("Import an IPA or grab one from Discover.")
					)
				}
			} else {
				AssignCard(padding: AssignTheme.Space.xs) {
					ForEach(Array(apps.enumerated()), id: \.offset) { index, app in
						_recentRow(app)
						if index < apps.count - 1 { Divider().padding(.leading, 68) }
					}
				}
			}
		}
	}

	private func _recentRow(_ app: AppInfoPresentable) -> some View {
		let cert = app.isSigned ? Storage.shared.getCertificate(from: app) : nil
		let days = AssignExpiry.daysLeft(cert?.expiration)
		let revoked = cert?.revoked == true

		return Button {
			AssignHaptics.tap()
			if app.isSigned {
				_installApp = AnyApp(base: app)
			} else {
				_signingApp = AnyApp(base: app)
			}
		} label: {
			HStack(spacing: AssignTheme.Space.m) {
				FRAppIconView(app: app, size: 44)
				VStack(alignment: .leading, spacing: AssignTheme.Space.xxs) {
					Text(app.name ?? .localized("Unknown"))
						.font(AssignFont.rowTitle)
						.foregroundStyle(.primary)
						.lineLimit(1)
					HStack(spacing: AssignTheme.Space.xs) {
						if let version = app.version {
							Text(version).font(.caption).foregroundStyle(.secondary)
						}
						if app.isSigned, let short = AssignExpiry.short(days: days, revoked: revoked) {
							AssignBadge(text: short, tone: AssignExpiry.tone(days: days, revoked: revoked))
						} else if !app.isSigned {
							AssignBadge(text: .localized("Unsigned"), tone: .neutral)
						}
					}
				}
				Spacer(minLength: AssignTheme.Space.s)
				Text(app.isSigned ? String.localized("Install") : String.localized("Sign"))
					.font(.caption.weight(.bold))
					.padding(.horizontal, AssignTheme.Space.m)
					.padding(.vertical, AssignTheme.Space.xs + 2)
					.foregroundStyle(app.isSigned ? Color.white : AssignTheme.accent)
					.background(Capsule().fill(app.isSigned ? AnyShapeStyle(AssignTheme.accentGradient) : AnyShapeStyle(AssignTheme.accentSoft)))
			}
			.padding(AssignTheme.Space.m)
			.contentShape(Rectangle())
		}
		.buttonStyle(AssignPressableStyle())
		.accessibilityElement(children: .combine)
		.accessibilityHint(Text(app.isSigned ? String.localized("Installs the app") : String.localized("Opens signing options")))
	}
}

/// Translucent pill for the dark hero card.
private struct _HeroSecondaryPill: ButtonStyle {
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.font(AssignFont.label)
			.padding(.horizontal, AssignTheme.Space.l)
			.padding(.vertical, AssignTheme.Space.s + 2)
			.foregroundStyle(.white)
			.background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.22 : 0.14)))
			.scaleEffect(configuration.isPressed ? 0.96 : 1)
			.animation(AssignTheme.spring, value: configuration.isPressed)
	}
}
