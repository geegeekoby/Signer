//
//  DirectInstallViews.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Guided setup (Developer Mode → Pair → VPN), the install sheet and the 7-day refresh list.
//

import SwiftUI
import UniformTypeIdentifiers
import NimbleExtensions
import NimbleViews
import IDeviceSwift

// MARK: - Presenter
final class DirectInstallPresenter: ObservableObject {
	static let shared = DirectInstallPresenter()
	@Published var job: DirectInstallJob?
}

struct DirectInstallJob: Identifiable {
	enum Kind { case signed, appleID, refresh(DirectRefreshRecord), refreshAssign }
	let id = UUID()
	let kind: Kind
	let app: AppInfoPresentable?
	var title: String
}

// MARK: - Setup
struct DirectInstallSetupView: View {
	@ObservedObject private var manager = DirectInstallManager.shared
	@State private var importing = false
	@State private var importError: String?
	@AppStorage(AutoRefreshManager.enabledKey) private var autoRefresh = true
	@AppStorage(WireGuardLoopback.kindKey) private var vpnKind = LoopbackVPNKind.wireguard.rawValue
	@ObservedObject private var wg = WireGuardLoopback.shared
	@State private var showQR = false
	@State private var wgError: String?
	private let _ticker = Timer.publish(every: 4, on: .main, in: .common).autoconnect()

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 16) {
				_hero()
				_step(1, title: String.localized("Developer Mode"), done: manager.developerModeConfirmed, systemImage: "hammer") {
					Text(String.localized("Settings › Privacy & Security › Developer Mode › On. The iPhone restarts; confirm Turn On afterwards. If you can't see the switch, try installing once and it appears."))
						.font(.subheadline).foregroundStyle(.secondary)
					HStack {
						Button(String.localized("Open Settings")) { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
							.buttonStyle(AssignPillButtonStyle(prominent: false))
						Button(manager.developerModeConfirmed ? String.localized("It's on") : String.localized("I've turned it on")) {
							manager.developerModeConfirmed = true
							manager.objectWillChange.send()
						}
						.buttonStyle(AssignPillButtonStyle())
					}
				}
				_step(2, title: String.localized("Pair"), done: manager.hasPairing, systemImage: "link") {
					_pairing()
				}
				_step(3, title: String.localized("Loopback VPN"), done: manager.vpn.isReady, systemImage: "network") {
					_vpn()
				}
				_autoRefreshCard()
				_refreshList()
			}
			.padding()
		}
		.background(Color(.systemGroupedBackground).ignoresSafeArea())
		.navigationTitle(String.localized("On-device install"))
		.onAppear { manager.refreshVPN() }
		.onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
			manager.refreshVPN()
		}
		.onReceive(_ticker) { _ in
			if !manager.vpn.isReady { manager.refreshVPN() } else { wg.refreshStats() }
		}
		.fileImporter(isPresented: $importing, allowedContentTypes: [.xmlPropertyList, .propertyList, .data]) { result in
			do {
				try manager.importPairingFile(try result.get())
				importError = nil
			} catch {
				importError = error.localizedDescription
			}
		}
	}

	@ViewBuilder private func _hero() -> some View {
		VStack(alignment: .leading, spacing: 8) {
			Label(String.localized("Install on this iPhone"), systemImage: "iphone.and.arrow.forward")
				.font(.system(.title3, design: .rounded).weight(.bold))
			Text(String.localized("Assign installs apps signed with your Apple ID straight into iOS's installer, the way a computer does over a cable, instead of from a web link. Do these three steps once."))
				.font(.subheadline)
				.foregroundStyle(Color.white.opacity(0.85))
		}
		.foregroundStyle(Color.white)
		.padding(18)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(AssignTheme.heroGradient))
	}

	@ViewBuilder private func _step<C: View>(_ n: Int, title: String, done: Bool, systemImage: String, @ViewBuilder content: () -> C) -> some View {
		let stepContent = content()
		AssignCard {
			HStack(spacing: 10) {
				ZStack {
					Circle().fill(done ? AssignTheme.accent : AssignTheme.accent.opacity(0.15)).frame(width: 30, height: 30)
					if done {
						Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(.white)
					} else {
						Text("\(n)").font(.system(.subheadline, design: .rounded).weight(.bold)).foregroundStyle(AssignTheme.accent)
					}
				}
				Label(title, systemImage: systemImage).font(.system(.headline, design: .rounded))
				Spacer()
			}
			stepContent
		}
	}

	@ViewBuilder private func _pairing() -> some View {
		if manager.hasPairing && !manager.isPairing {
			Text(String.localized("Paired: %@", arguments: manager.pairedDeviceName ?? manager.pairingKind))
				.font(.subheadline)
			Text(manager.pairingKind).font(.caption).foregroundStyle(.secondary)
		}
		if let code = manager.pairingCode {
			Text(code)
				.font(.system(size: 40, weight: .bold, design: .monospaced))
				.foregroundStyle(AssignTheme.accent)
				.frame(maxWidth: .infinity)
				.textSelection(.enabled)
		}
		if let status = manager.pairingStatus {
			Text(status).font(.footnote).foregroundStyle(.secondary)
		}
		if #available(iOS 17.0, *) {
			Text(String.localized("iOS 27 and later: tap Pair, then in Settings › Privacy & Security › Developer Mode tap Pair with… and choose Assign. Type the 6-digit code Assign shows. Stay on Wi-Fi for this step."))
				.font(.footnote).foregroundStyle(.secondary)
		}
		HStack {
			if manager.isPairing {
				Button(String.localized("Stop")) { manager.cancelSelfPairing() }
					.buttonStyle(AssignPillButtonStyle(prominent: false))
				Button(String.localized("Open Settings")) { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
					.buttonStyle(AssignPillButtonStyle())
			} else {
				Button(manager.hasPairing ? String.localized("Pair again") : String.localized("Pair")) { manager.startSelfPairing() }
					.buttonStyle(AssignPillButtonStyle())
				Button(String.localized("Import pairing file")) { importing = true }
					.buttonStyle(AssignPillButtonStyle(prominent: false))
			}
		}
		Text(String.localized("Older iOS: import a pairing file made on a computer with jitterbugpair, idevice_pair or iloader."))
			.font(.caption).foregroundStyle(.secondary)
		if let importError {
			Text(importError).font(.footnote).foregroundStyle(AssignTheme.danger)
		}
		if manager.hasPairing && !manager.isPairing {
			Button(String.localized("Forget pairing"), role: .destructive) { manager.forgetPairing() }
				.font(.footnote)
		}
	}

	@ViewBuilder private func _vpn() -> some View {
		let vpn = manager.vpn
		let isWG = vpnKind == LoopbackVPNKind.wireguard.rawValue
		Picker(String.localized("Loopback VPN app"), selection: $vpnKind) {
			Text(String.localized("WireGuard")).tag(LoopbackVPNKind.wireguard.rawValue)
			Text(String.localized("LocalDevVPN / StosVPN")).tag(LoopbackVPNKind.localdevvpn.rawValue)
		}
		.pickerStyle(.segmented)
		.onChange(of: vpnKind) { _ in
			if vpnKind == LoopbackVPNKind.wireguard.rawValue { wg.ensureRunning() } else { wg.stop() }
			manager.refreshVPN()
		}
		HStack {
			Circle().fill(vpn.isReady ? AssignTheme.accent : (vpn.tunnelInterfaceUp ? AssignTheme.warning : AssignTheme.danger)).frame(width: 10, height: 10)
			Text(_vpnStatus(vpn, isWG: isWG)).font(.subheadline)
		}
		if isWG {
			Text(String.localized("WireGuard (recommended in NZ): free on the App Store. Assign answers the tunnel itself while it's open, so nothing leaves this iPhone."))
				.font(.footnote).foregroundStyle(.secondary)
			VStack(alignment: .leading, spacing: 6) {
				Text(String.localized("1. Get WireGuard from the App Store."))
				Text(String.localized("2. Tap Add to WireGuard and choose WireGuard in the share sheet (tap More if it isn't in the row). Allow the VPN configuration when iOS asks."))
				Text(String.localized("3. In WireGuard, switch on the tunnel called Assign, then come back here."))
			}
			.font(.footnote)
			HStack {
				Button(String.localized("Get WireGuard")) { UIApplication.shared.open(WireGuardLoopback.appStoreURL) }
					.buttonStyle(AssignPillButtonStyle(prominent: false))
				Button(String.localized("Add to WireGuard")) {
					do {
						UIActivityViewController.show(activityItems: [try wg.configFile()])
						wgError = nil
					} catch {
						wgError = error.localizedDescription
					}
				}
				.buttonStyle(AssignPillButtonStyle())
			}
			Text(_responderLine())
				.font(.caption).foregroundStyle(.secondary)
			if let wgError {
				Text(wgError).font(.footnote).foregroundStyle(AssignTheme.danger)
			}
			DisclosureGroup(String.localized("QR code and keys"), isExpanded: $showQR) {
				if let image = wg.qrImage() {
					Image(uiImage: image)
						.interpolation(.none)
						.resizable()
						.scaledToFit()
						.frame(maxWidth: 240)
						.frame(maxWidth: .infinity)
				}
				Text(String.localized("WireGuard can't scan its own screen, so this is only for adding the tunnel from a second device's screen. Add to WireGuard is the easy way. The QR holds a private key: don't share it."))
					.font(.caption).foregroundStyle(.secondary)
				Button(String.localized("Make new keys"), role: .destructive) { wg.resetKeys(); manager.refreshVPN() }
					.font(.footnote)
				Text(String.localized("After new keys, delete the old Assign tunnel in WireGuard and add it again."))
					.font(.caption).foregroundStyle(.secondary)
			}
			.font(.subheadline)
		} else {
			Text(String.localized("Assign can't run its own VPN: free Apple IDs can't use Apple's Network Extension entitlement. LocalDevVPN or StosVPN route 10.7.0.1 back to this iPhone. Neither is in the NZ App Store."))
				.font(.footnote).foregroundStyle(.secondary)
			Button(String.localized("Open LocalDevVPN")) {
				if let url = URL(string: "localdevvpn://enable?scheme=assign"), UIApplication.shared.canOpenURL(url) {
					UIApplication.shared.open(url)
				} else {
					UIApplication.shared.open(URL(string: "https://apps.apple.com/app/localdevvpn/id6755608044")!)
				}
			}
			.buttonStyle(AssignPillButtonStyle(prominent: false))
		}
		Button(String.localized("Check again")) { manager.refreshVPN() }
			.buttonStyle(AssignPillButtonStyle(prominent: false))
		ConnectionTestView()
	}

	private func _vpnStatus(_ vpn: LoopbackVPNStatus, isWG: Bool) -> String {
		if vpn.isReady {
			return String.localized("Connected to this iPhone through %@.", arguments: vpn.interfaceName ?? "the VPN")
		}
		if isWG {
			if !vpn.tunnelInterfaceUp { return String.localized("The WireGuard tunnel Assign is off. Switch it on in WireGuard.") }
			if !wg.stats.tunnelTalking { return String.localized("WireGuard is on but hasn't reached Assign yet. Keep Assign open for a few seconds; if it stays like this, add the tunnel again.") }
			return String.localized("WireGuard reaches Assign, but this iPhone didn't answer at 10.7.0.1. Check pairing and Developer Mode.")
		}
		return vpn.tunnelInterfaceUp
			? String.localized("VPN is on but this iPhone didn't answer at 10.7.0.1. Check pairing and Developer Mode.")
			: String.localized("VPN is off. Switch on LocalDevVPN or StosVPN.")
	}

	private func _responderLine() -> String {
		let s = wg.stats
		guard s.running else {
			return String.localized("Assign's responder isn't running (error %@). Tap Check again.", arguments: String(wg.startError != 0 ? wg.startError : s.lastError))
		}
		var line = String.localized("Assign is listening on 127.0.0.1:%@.", arguments: String(WireGuardResponder.port))
		if let last = s.lastHandshake {
			line += " " + String.localized("Last handshake %@ ago, %@ packets passed back.", arguments: String(max(0, Int(Date().timeIntervalSince(last)))) + "s", String(s.reflected))
		} else {
			line += " " + String.localized("No handshake from WireGuard yet.")
		}
		return line
	}

	@ViewBuilder private func _autoRefreshCard() -> some View {
		AssignSectionTitle(title: String.localized("Automatic refresh"), systemImage: "arrow.triangle.2.circlepath")
		AssignCard {
			Toggle(String.localized("Refresh apps automatically"), isOn: $autoRefresh)
				.onChange(of: autoRefresh) { on in
					if on { AutoRefreshManager.shared.scheduleBackground() }
				}
			Text(String.localized("When Assign opens and the VPN and pairing are ready, apps with under 2 days left are refreshed without asking, Assign itself last. Each app is tried at most once every 12 hours. If Apple needs a new 2FA code, you get a notification instead."))
				.font(.footnote).foregroundStyle(.secondary)
			NavigationLink(destination: ShortcutsGuideView()) {
				Label(String.localized("Turn the VPN on with Shortcuts"), systemImage: "bolt.badge.clock")
			}
		}
	}

	@ViewBuilder private func _refreshList() -> some View {
		AssignSectionTitle(title: String.localized("Refresh every 7 days"), systemImage: "arrow.clockwise")
		AssignCard {
			Text(String.localized("Free Apple ID apps stop opening after 7 days. Refresh re-signs with your Apple ID and reinstalls over the top, keeping the app's data. Assign reminds you a day before."))
				.font(.footnote).foregroundStyle(.secondary)
			ForEach(manager.records) { record in
				HStack {
					VStack(alignment: .leading) {
						Text(record.name).font(.subheadline.weight(.semibold))
						let days = AssignExpiry.daysLeft(record.expiresAt)
						Text(AssignExpiry.label(days: days, revoked: false))
							.font(.caption).foregroundStyle(AssignExpiry.color(days: days, revoked: false))
					}
					Spacer()
					Button(String.localized("Refresh")) {
						DirectInstallPresenter.shared.job = DirectInstallJob(kind: .refresh(record), app: nil, title: record.name)
					}
					.buttonStyle(AssignPillButtonStyle(prominent: false))
				}
				.contextMenu {
					Button(String.localized("Stop tracking"), role: .destructive) { manager.forget(record) }
				}
			}
			if !manager.records.contains(where: { $0.isAssign }) {
				Button(String.localized("Refresh Assign itself")) {
					DirectInstallPresenter.shared.job = DirectInstallJob(kind: .refreshAssign, app: nil, title: "Assign")
				}
				.buttonStyle(AssignPillButtonStyle(prominent: false))
				Text(String.localized("Re-signs the running copy of Assign with your Apple ID. iOS closes Assign while it updates; open it again afterwards."))
					.font(.caption).foregroundStyle(.secondary)
			}
		}
	}
}

// MARK: - Install sheet
struct DirectInstallSheet: View {
	@Environment(\.dismiss) private var dismiss
	@ObservedObject private var manager = DirectInstallManager.shared
	@ObservedObject private var appleID = AppleIDManager.shared
	@StateObject private var viewModel = InstallerStatusViewModel(isIdevice: true)
	let job: DirectInstallJob
	@State private var errorText: String?
	@State private var started = false
	@State private var finished = false

	var body: some View {
		NavigationView {
			Form {
				Section {
					LabeledContent(String.localized("App"), value: job.title)
					LabeledContent(String.localized("Pairing"), value: manager.hasPairing ? manager.pairingKind : String.localized("Not paired"))
					LabeledContent(String.localized("Loopback VPN"), value: manager.vpn.isReady ? String.localized("Connected") : String.localized("Not connected"))
				}
				if !manager.isReady && !started {
					Section {
						NavigationLink(destination: DirectInstallSetupView()) {
							Label(String.localized("Finish on-device install setup"), systemImage: "checklist")
						}
					} footer: {
						Text(String.localized("Pair Assign with this iPhone and switch on the loopback VPN (the WireGuard tunnel Assign) first."))
					}
				}
				if started {
					Section(String.localized("Progress")) {
						ProgressView(value: viewModel.uploadProgress) { Text(String.localized("Upload to PublicStaging")) }
						ProgressView(value: viewModel.installProgress) { Text(String.localized("installd")) }
						if let status = appleID.status ?? manager.refreshStatus { Text(status).font(.footnote) }
						if finished { Label(String.localized("Installed"), systemImage: "checkmark.seal.fill").foregroundStyle(AssignTheme.accent) }
					}
				}
				Section {
					ConnectionTestView()
				} footer: {
					Text(String.localized("Checks each step: the VPN, lockdown, the pairing file, device info and AFC. If something fails, tap Copy results and send them through."))
				}
				if let errorText {
					Section(String.localized("Couldn't install")) {
						Text(errorText).font(.footnote).textSelection(.enabled)
					}
				}
				Section {
					Button {
						_start()
					} label: {
						Label(String.localized("Install on this iPhone"), systemImage: "iphone.and.arrow.forward")
					}
					.disabled((started && errorText == nil) || !manager.hasPairing)
				}
			}
			.navigationTitle(String.localized("Install on this iPhone"))
			.toolbar {
				ToolbarItem(placement: .cancellationAction) { Button(String.localized("Close")) { dismiss() } }
			}
			.onAppear { manager.refreshVPN() }
		}
	}

	private func _start() {
		started = true
		finished = false
		errorText = nil
		viewModel.uploadProgress = 0
		viewModel.installProgress = 0
		Task { @MainActor in
			do {
				switch job.kind {
				case .signed:
					guard let app = job.app else { return }
					try await manager.install(app, viewModel: viewModel)
				case .appleID:
					guard let app = job.app else { return }
					try await manager.signWithAppleIDAndInstall(app, viewModel: viewModel)
				case .refresh(let record):
					try await manager.refresh(record, viewModel: viewModel)
				case .refreshAssign:
					try await manager.refreshAssign(viewModel: viewModel)
				}
				finished = true
			} catch {
				appleID.status = nil
				errorText = String(describing: error)
			}
		}
	}
}
