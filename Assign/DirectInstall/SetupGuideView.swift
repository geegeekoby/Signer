//
//  SetupGuideView.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Guided setup, one step on screen at a time: Apple ID → Developer Mode → Pair → Loopback VPN.
//

import SwiftUI
import UniformTypeIdentifiers
import IDeviceSwift

enum SetupStep: Int, CaseIterable, Identifiable {
	case appleID, developerMode, pair, vpn
	var id: Int { rawValue }

	var title: String {
		switch self {
		case .appleID: return .localized("Apple ID")
		case .developerMode: return .localized("Developer Mode")
		case .pair: return .localized("Pair this iPhone")
		case .vpn: return .localized("Loopback VPN")
		}
	}

	var subtitle: String {
		switch self {
		case .appleID: return .localized("Sign in so Assign can make a free signing certificate.")
		case .developerMode: return .localized("Lets iOS accept apps installed by Assign.")
		case .pair: return .localized("Gives Assign permission to talk to iOS's installer.")
		case .vpn: return .localized("Routes the install back to this iPhone. Nothing leaves the phone.")
		}
	}

	var icon: String {
		switch self {
		case .appleID: return "person.crop.circle.fill"
		case .developerMode: return "hammer.fill"
		case .pair: return "link"
		case .vpn: return "network"
		}
	}

	@MainActor
	func isDone(_ manager: DirectInstallManager, _ appleID: AppleIDManager) -> Bool {
		switch self {
		case .appleID: return appleID.signedInAppleID != nil
		case .developerMode: return manager.developerModeConfirmed || manager.setupComplete
		case .pair: return manager.hasPairing
		case .vpn: return manager.vpn.isReady || manager.setupComplete
		}
	}

	@MainActor
	static func states(_ manager: DirectInstallManager, _ appleID: AppleIDManager) -> [Bool] {
		allCases.map { $0.isDone(manager, appleID) }
	}
}

/// Presents the guide from anywhere.
final class SetupGuidePresenter: ObservableObject {
	static let shared = SetupGuidePresenter()
	@Published var start: SetupStep?
}

extension SetupStep {
	/// Lets a SetupStep drive sheet(item:).
	struct Item: Identifiable { let step: SetupStep; var id: Int { step.rawValue } }
}

struct SetupGuideView: View {
	@Environment(\.dismiss) private var dismiss
	@ObservedObject private var manager = DirectInstallManager.shared
	@ObservedObject private var appleID = AppleIDManager.shared
	@ObservedObject private var wg = WireGuardLoopback.shared
	@AppStorage(WireGuardLoopback.kindKey) private var vpnKind = LoopbackVPNKind.wireguard.rawValue

	@State private var step: SetupStep
	@State private var showDetails = false
	@State private var importing = false
	@State private var inlineError: String?
	@State private var showAppleID = false
	private let _ticker = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

	init(start: SetupStep? = nil) {
		let first = start ?? SetupStep.allCases.first(where: { !$0.isDone(DirectInstallManager.shared, AppleIDManager.shared) }) ?? .appleID
		_step = State(initialValue: first)
	}

	private var _done: [Bool] { SetupStep.states(manager, appleID) }
	private var _allDone: Bool { !_done.contains(false) }
	private var _isWG: Bool { vpnKind == LoopbackVPNKind.wireguard.rawValue }

	var body: some View {
		NavigationView {
			VStack(spacing: 0) {
				VStack(alignment: .leading, spacing: AssignTheme.Space.s) {
					AssignStepProgress(done: _done, current: step.rawValue)
					Text(String.localized("Step %lld of %lld", arguments: step.rawValue + 1, SetupStep.allCases.count))
						.font(.caption.weight(.semibold))
						.foregroundStyle(.secondary)
				}
				.padding(.horizontal, AssignTheme.Space.xl)
				.padding(.top, AssignTheme.Space.s)

				ScrollView {
					VStack(spacing: AssignTheme.Space.xl) {
						_header()
						_actions()
						if let inlineError {
							AssignErrorCard(title: String.localized("That didn't work"), message: inlineError)
						}
						_details()
					}
					.padding(AssignTheme.Space.xl)
					.id(step)
					.transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
				}

				_bottomBar()
			}
			.background(AssignTheme.background.ignoresSafeArea())
			.navigationTitle(String.localized("Set up installs"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(String.localized("Close")) { dismiss() }
				}
			}
			.sheet(isPresented: $showAppleID) {
				NavigationView { AppleIDView() }
			}
			.fileImporter(isPresented: $importing, allowedContentTypes: [.xmlPropertyList, .propertyList, .data]) { result in
				do {
					try manager.importPairingFile(try result.get())
					inlineError = nil
				} catch {
					inlineError = error.localizedDescription
				}
			}
			.onAppear { manager.refreshVPN() }
			.onReceive(_ticker) { _ in
				if step == .vpn { manager.refreshVPN(); wg.refreshStats() }
				if step == .pair { manager.updatePairingState() }
			}
			.onChange(of: _done) { states in
				if states[step.rawValue] { AssignHaptics.success() }
			}
		}
	}

	// MARK: Header
	@ViewBuilder private func _header() -> some View {
		let done = step.isDone(manager, appleID)
		VStack(spacing: AssignTheme.Space.m) {
			ZStack {
				Circle().fill(done ? AssignTheme.success.opacity(0.15) : AssignTheme.accentSoft).frame(width: 92, height: 92)
				Image(systemName: done ? "checkmark" : step.icon)
					.font(.system(size: 38, weight: .semibold))
					.foregroundStyle(done ? AssignTheme.success : AssignTheme.accent)
			}
			.accessibilityHidden(true)
			Text(step.title)
				.font(AssignFont.title)
				.multilineTextAlignment(.center)
			Text(step.subtitle)
				.font(.subheadline)
				.foregroundStyle(.secondary)
				.multilineTextAlignment(.center)
			_statusBadge(done: done)
		}
		.frame(maxWidth: .infinity)
	}

	@ViewBuilder private func _statusBadge(done: Bool) -> some View {
		switch step {
		case .appleID:
			if let id = appleID.signedInAppleID {
				AssignBadge(text: id, systemImage: "checkmark.circle.fill", tone: .success)
			} else {
				AssignBadge(text: String.localized("Not signed in"), tone: .neutral)
			}
		case .developerMode:
			AssignBadge(text: done ? String.localized("On") : String.localized("Not confirmed"), tone: done ? .success : .neutral)
		case .pair:
			if manager.isPairing {
				AssignBadge(text: String.localized("Pairing…"), systemImage: "hourglass", tone: .info)
			} else if done {
				AssignBadge(text: manager.pairedDeviceName ?? manager.pairingKind, systemImage: "checkmark.circle.fill", tone: .success)
			} else {
				AssignBadge(text: String.localized("Not paired"), tone: .neutral)
			}
		case .vpn:
			let vpn = manager.vpn
			AssignBadge(
				text: vpn.isReady ? String.localized("Connected") : (vpn.tunnelInterfaceUp ? String.localized("Tunnel on, not answering") : String.localized("Off")),
				tone: vpn.isReady ? .success : (vpn.tunnelInterfaceUp ? .warning : .neutral)
			)
		}
	}

	// MARK: Actions (one primary, at most one secondary)
	@ViewBuilder private func _actions() -> some View {
		VStack(spacing: AssignTheme.Space.m) {
			switch step {
			case .appleID:
				Button(appleID.signedInAppleID == nil ? String.localized("Sign in") : String.localized("Manage Apple ID")) { showAppleID = true }
					.buttonStyle(AssignPrimaryButtonStyle())
			case .developerMode:
				Button(String.localized("Open Settings")) { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
					.buttonStyle(AssignPrimaryButtonStyle())
				Button(manager.developerModeConfirmed ? String.localized("It's on") : String.localized("I've turned it on")) {
					manager.developerModeConfirmed = true
					manager.objectWillChange.send()
				}
				.buttonStyle(AssignSecondaryButtonStyle())
			case .pair:
				if let code = manager.pairingCode {
					Text(code)
						.font(.system(size: 44, weight: .bold, design: .monospaced))
						.foregroundStyle(AssignTheme.accent)
						.textSelection(.enabled)
						.accessibilityLabel(Text(String.localized("Pairing code %@", arguments: code)))
				}
				if let status = manager.pairingStatus {
					Text(status).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
				}
				if manager.isPairing {
					Button(String.localized("Open Settings")) { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
						.buttonStyle(AssignPrimaryButtonStyle())
					Button(String.localized("Stop")) { manager.cancelSelfPairing() }
						.buttonStyle(AssignSecondaryButtonStyle())
				} else {
					Button(manager.hasPairing ? String.localized("Pair again") : String.localized("Pair")) {
						inlineError = nil
						manager.startSelfPairing()
					}
					.buttonStyle(manager.hasPairing ? AnyButtonStyle(AssignSecondaryButtonStyle()) : AnyButtonStyle(AssignPrimaryButtonStyle()))
				}
			case .vpn:
				Picker(String.localized("VPN app"), selection: $vpnKind) {
					Text(String.localized("WireGuard")).tag(LoopbackVPNKind.wireguard.rawValue)
					Text(String.localized("LocalDevVPN")).tag(LoopbackVPNKind.localdevvpn.rawValue)
				}
				.pickerStyle(.segmented)
				.onChange(of: vpnKind) { _ in
					if _isWG { wg.ensureRunning() } else { wg.stop() }
					manager.refreshVPN()
				}
				Text(_vpnHint(manager.vpn))
					.font(.footnote)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
				if _isWG {
					Button(String.localized("Add to WireGuard")) {
						do {
							UIActivityViewController.show(activityItems: [try wg.configFile()])
							inlineError = nil
						} catch {
							inlineError = error.localizedDescription
						}
					}
					.buttonStyle(AssignPrimaryButtonStyle())
					Button(String.localized("Get WireGuard")) { UIApplication.shared.open(WireGuardLoopback.appStoreURL) }
						.buttonStyle(AssignSecondaryButtonStyle())
				} else {
					Button(String.localized("Open LocalDevVPN")) {
						if let url = URL(string: "localdevvpn://enable?scheme=assign"), UIApplication.shared.canOpenURL(url) {
							UIApplication.shared.open(url)
						} else {
							UIApplication.shared.open(URL(string: "https://apps.apple.com/app/localdevvpn/id6755608044")!)
						}
					}
					.buttonStyle(AssignPrimaryButtonStyle())
				}
			}
		}
	}

	// MARK: Details (collapsed by default)
	@ViewBuilder private func _details() -> some View {
		DisclosureGroup(isExpanded: $showDetails) {
			VStack(alignment: .leading, spacing: AssignTheme.Space.m) {
				switch step {
				case .appleID:
					Text(String.localized("A spare Apple ID is safest. Free accounts: apps last 7 days, 3 active apps, 10 App IDs a week. Your password stays in this iPhone's Keychain."))
				case .developerMode:
					Text(String.localized("Settings › Privacy & Security › Developer Mode › On. The iPhone restarts; confirm Turn On afterwards. If the switch is missing, try one install and it appears."))
				case .pair:
					Text(String.localized("Tap Pair, then in Settings › Privacy & Security › Developer Mode tap Pair with… and choose Assign. Type the 6-digit code Assign shows. Stay on Wi-Fi."))
					Text(String.localized("Older iOS: import a pairing file made on a computer."))
					HStack {
						Button(String.localized("Import pairing file")) { importing = true }
						Spacer()
						if manager.hasPairing && !manager.isPairing {
							Button(String.localized("Forget pairing"), role: .destructive) { manager.forgetPairing() }
						}
					}
					.font(.footnote.weight(.semibold))
					.buttonStyle(.borderless)
				case .vpn:
					if _isWG {
						Text(String.localized("1. Get WireGuard. 2. Tap Add to WireGuard and pick WireGuard in the share sheet, then allow the VPN. 3. Switch on the tunnel called Assign and come back."))
						Text(_responderLine()).font(.caption.monospaced())
						if let image = wg.qrImage() {
							Image(uiImage: image)
								.interpolation(.none)
								.resizable()
								.scaledToFit()
								.frame(maxWidth: 200)
								.frame(maxWidth: .infinity)
							Text(String.localized("Only for adding the tunnel from another device's screen. It holds a private key: don't share it."))
								.font(.caption)
						}
						Button(String.localized("Make new keys"), role: .destructive) { wg.resetKeys(); manager.refreshVPN() }
							.font(.footnote.weight(.semibold))
							.buttonStyle(.borderless)
					} else {
						Text(String.localized("LocalDevVPN or StosVPN route 10.7.0.1 back to this iPhone. Free Apple IDs can't give Assign its own VPN."))
					}
					ConnectionTestView()
				}
			}
			.font(.footnote)
			.foregroundStyle(.secondary)
			.padding(.top, AssignTheme.Space.s)
		} label: {
			Label(String.localized("Details"), systemImage: "info.circle")
				.font(.subheadline.weight(.semibold))
		}
		.tint(AssignTheme.accent)
		.padding(AssignTheme.Space.l)
		.assignCardBackground()
	}

	// MARK: Bottom bar
	@ViewBuilder private func _bottomBar() -> some View {
		HStack(spacing: AssignTheme.Space.m) {
			if step.rawValue > 0 {
				Button {
					_go(step.rawValue - 1)
				} label: {
					Image(systemName: "chevron.left")
				}
				.buttonStyle(AssignSecondaryButtonStyle())
				.frame(width: 64)
				.accessibilityLabel(Text(String.localized("Back")))
			}
			if step == SetupStep.allCases.last {
				Button(_allDone ? String.localized("Done") : String.localized("Finish later")) { dismiss() }
					.buttonStyle(AssignPrimaryButtonStyle())
			} else {
				Button(step.isDone(manager, appleID) ? String.localized("Next") : String.localized("Skip for now")) {
					_go(step.rawValue + 1)
				}
				.buttonStyle(step.isDone(manager, appleID) ? AnyButtonStyle(AssignPrimaryButtonStyle()) : AnyButtonStyle(AssignSecondaryButtonStyle()))
			}
		}
		.padding(.horizontal, AssignTheme.Space.xl)
		.padding(.vertical, AssignTheme.Space.m)
		.background(.bar)
	}

	private func _go(_ index: Int) {
		guard let next = SetupStep(rawValue: index) else { return }
		AssignHaptics.selection()
		inlineError = nil
		showDetails = false
		withAnimation(AssignTheme.spring) { step = next }
		if next == .vpn { manager.refreshVPN() }
	}

	private func _vpnHint(_ vpn: LoopbackVPNStatus) -> String {
		if vpn.isReady { return String.localized("Connected through %@.", arguments: vpn.interfaceName ?? "the VPN") }
		if _isWG {
			if !vpn.tunnelInterfaceUp { return String.localized("Switch on the Assign tunnel in WireGuard.") }
			if !wg.stats.tunnelTalking { return String.localized("WireGuard is on but hasn't reached Assign yet. Keep Assign open a few seconds.") }
			return String.localized("WireGuard reaches Assign, but iOS didn't answer. Check pairing and Developer Mode.")
		}
		return vpn.tunnelInterfaceUp
			? String.localized("VPN is on but iOS didn't answer. Check pairing and Developer Mode.")
			: String.localized("Switch on LocalDevVPN or StosVPN.")
	}

	private func _responderLine() -> String {
		let s = wg.stats
		guard s.running else {
			return String.localized("Responder not running (error %@).", arguments: String(wg.startError != 0 ? wg.startError : s.lastError))
		}
		var line = String.localized("Listening on 127.0.0.1:%@.", arguments: String(WireGuardResponder.port))
		if let last = s.lastHandshake {
			line += " " + String.localized("Last handshake %@ ago, %@ packets back.", arguments: String(max(0, Int(Date().timeIntervalSince(last)))) + "s", String(s.reflected))
		} else {
			line += " " + String.localized("No handshake yet.")
		}
		return line
	}
}

/// Type-erased button style so a button can switch between primary and secondary.
struct AnyButtonStyle: ButtonStyle {
	private let _make: (Configuration) -> AnyView
	init<S: ButtonStyle>(_ style: S) { _make = { AnyView(style.makeBody(configuration: $0)) } }
	func makeBody(configuration: Configuration) -> some View { _make(configuration) }
}
