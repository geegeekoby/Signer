//
//  FirstLaunchSetupView.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  First-launch setup: Apple ID, this iPhone's UDID (read-only), install setup, ntfy (optional) and
//  App ID limits. Completion is remembered; afterwards only a step that stops working is asked again.
//

import SwiftUI
import UIKit

@MainActor
final class FirstLaunchSetup: ObservableObject {
	static let shared = FirstLaunchSetup()

	enum Step: String, CaseIterable, Identifiable {
		case appleID, udid, install, ntfy, limits
		var id: String { rawValue }
		var optional: Bool { self == .ntfy }
	}

	static let completedKey = "Assign.setup.completed"
	private let ntfyKey = "Assign.setup.ntfyHandled"
	private let limitsKey = "Assign.setup.limitsSeen"

	@Published var isPresented = false
	/// When set, the sheet only lists these steps (a step that stopped working after setup was finished).
	@Published var onlySteps: [Step]? = nil
	/// Finish later should last for this launch. onAppear runs again when the cover closes.
	private var skippedThisLaunch = false

	var completed: Bool {
		get { UserDefaults.standard.bool(forKey: Self.completedKey) }
		set { UserDefaults.standard.set(newValue, forKey: Self.completedKey); objectWillChange.send() }
	}
	var ntfyHandled: Bool {
		get { UserDefaults.standard.bool(forKey: ntfyKey) }
		set { UserDefaults.standard.set(newValue, forKey: ntfyKey); objectWillChange.send() }
	}
	var limitsSeen: Bool {
		get { UserDefaults.standard.bool(forKey: limitsKey) }
		set { UserDefaults.standard.set(newValue, forKey: limitsKey); objectWillChange.send() }
	}

	func isDone(_ step: Step) -> Bool {
		switch step {
		case .appleID: return AppleIDManager.shared.signedInAppleID != nil
		case .udid: return DeviceUDID.resolve() != nil
		case .install: return DirectInstallManager.shared.setupComplete
			|| (SetupStep.developerMode.isDone(DirectInstallManager.shared, AppleIDManager.shared)
				&& SetupStep.pair.isDone(DirectInstallManager.shared, AppleIDManager.shared)
				&& SetupStep.vpn.isDone(DirectInstallManager.shared, AppleIDManager.shared))
		case .ntfy: return NotificationsManager.shared.isPaired || ntfyHandled
		case .limits: return limitsSeen
		}
	}

	var requiredDone: Bool { Step.allCases.filter { !$0.optional }.allSatisfy { isDone($0) } }

	/// Called on launch: first launch shows every step; after that only a required step that has stopped working.
	func checkOnLaunch() {
		if skippedThisLaunch { return }
		if !completed {
			onlySteps = nil
			isPresented = true
			return
		}
		// The install step is re-asked by the install flow itself when iOS rejects the pairing, so here
		// only the Apple ID and UDID are checked (both are needed before anything can be signed).
		let failing = [Step.appleID, .udid].filter { !isDone($0) }
		if !failing.isEmpty {
			onlySteps = failing
			isPresented = true
		}
	}

	/// Settings › Setup: open the whole checklist again.
	func openFromSettings() {
		skippedThisLaunch = false
		onlySteps = nil
		isPresented = true
	}

	/// Dismiss for this launch. The next cold start asks again if setup still isn't finished.
	func skipForNow() {
		skippedThisLaunch = true
		isPresented = false
	}
}

struct FirstLaunchSetupView: View {
	@Environment(\.dismiss) private var dismiss
	@ObservedObject private var setup = FirstLaunchSetup.shared
	@ObservedObject private var appleID = AppleIDManager.shared
	@ObservedObject private var direct = DirectInstallManager.shared
	@ObservedObject private var notify = NotificationsManager.shared
	@State private var showAppleID = false
	@State private var showNotifications = false
	@State private var guideStart: SetupStep.Item?
	@State private var tick = 0
	@State private var _manualUDID = DeviceUDID.manual ?? ""
	@State private var _manualUDIDInvalid = false
	private let _ticker = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

	private var steps: [FirstLaunchSetup.Step] { setup.onlySteps ?? FirstLaunchSetup.Step.allCases }

	var body: some View {
		NavigationView {
			ScrollView {
				VStack(alignment: .leading, spacing: AssignTheme.Space.l) {
					Text(setup.onlySteps == nil
						 ? String.localized("A few things to set up once. Each step shows when it's done. Assign remembers this and only asks again if a step stops working.")
						 : String.localized("This step stopped working since you finished setup. Fix it to keep signing apps."))
						.font(.subheadline)
						.foregroundStyle(.secondary)
					ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
						_card(step, number: index + 1)
					}
					Button {
						AssignHaptics.success()
						setup.completed = true
						setup.onlySteps = nil
						dismiss()
					} label: {
						Text(String.localized("Finish setup"))
					}
					.buttonStyle(AssignPrimaryButtonStyle())
					.disabled(!setup.requiredDone)
					if !setup.requiredDone {
						Text(String.localized("Finish the steps marked Needs attention to continue. Cloud notifications are optional."))
							.font(.footnote)
							.foregroundStyle(.secondary)
					}
					Button(String.localized("Finish later")) {
						setup.skipForNow()
						dismiss()
					}
						.font(.footnote)
						.frame(maxWidth: .infinity)
				}
				.padding(AssignTheme.Space.xl)
				.id(tick)
			}
			.background(AssignTheme.background.ignoresSafeArea())
			.navigationTitle(String.localized("Set up Assign"))
			.navigationBarTitleDisplayMode(.inline)
			.sheet(isPresented: $showAppleID, onDismiss: { tick += 1 }) { NavigationView { AppleIDView() } }
			.sheet(isPresented: $showNotifications, onDismiss: { tick += 1 }) { NavigationView { NotificationsView() } }
			.sheet(item: $guideStart, onDismiss: { direct.refreshVPN(); tick += 1 }) { item in SetupGuideView(start: item.step) }
			.onReceive(_ticker) { _ in tick += 1 }
			.onReceive(NotificationCenter.default.publisher(for: .assignUDIDReceived)) { _ in
				_manualUDID = DeviceUDID.manual ?? _manualUDID
				_manualUDIDInvalid = false
				tick += 1
			}
		}
		.interactiveDismissDisabled(!setup.completed && !setup.requiredDone)
	}

	@ViewBuilder
	private func _card(_ step: FirstLaunchSetup.Step, number: Int) -> some View {
		let done = setup.isDone(step)
		VStack(alignment: .leading, spacing: AssignTheme.Space.s) {
			HStack(spacing: AssignTheme.Space.m) {
				AssignIconTile(systemImage: _icon(step), tint: done ? AssignTheme.success : AssignTheme.accent, size: 32, filled: done)
				VStack(alignment: .leading, spacing: 2) {
					Text(_title(step)).font(AssignFont.label)
					if step.optional { Text(String.localized("Optional")).font(.caption).foregroundStyle(.secondary) }
				}
				Spacer(minLength: 0)
				AssignBadge(text: done ? String.localized("Done") : (step.optional ? String.localized("Optional") : String.localized("Needs attention")),
							tone: done ? .success : (step.optional ? .neutral : .warning))
			}
			_content(step, done: done)
		}
		.padding(AssignTheme.Space.m)
		.assignCardBackground()
	}

	@ViewBuilder
	private func _content(_ step: FirstLaunchSetup.Step, done: Bool) -> some View {
		switch step {
		case .appleID:
			Text(appleID.signedInAppleID.map { String.localized("Signed in as %@.", arguments: $0) }
				 ?? String.localized("Sign in so Assign can make your free signing certificate. Your password goes only to Apple."))
				.font(.footnote).foregroundStyle(.secondary)
			if !done {
				Button(String.localized("Sign in with Apple ID")) { showAppleID = true }
					.buttonStyle(AssignSecondaryButtonStyle())
			}
		case .udid:
			if let r = DeviceUDID.resolve() {
				Text(r.udid).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
				Text(String.localized("From: %@. This can't be edited here. To sign for a different iPhone, use Install on: Another device on the Sign screen.", arguments: r.source))
					.font(.footnote).foregroundStyle(.secondary)
			} else {
				_udidEntry
			}
		case .install:
			Text(done
				 ? String.localized("The WireGuard \"Assign\" tunnel, pairing and Developer Mode are set up. Assign remembers this and only asks again about a step that fails.")
				 : String.localized("Assign installs apps itself through the WireGuard \"Assign\" tunnel and this iPhone's pairing (IDevice install). Set up the steps it still needs."))
				.font(.footnote).foregroundStyle(.secondary)
			if !done {
				Button(String.localized("Set up installs")) {
					let live = SetupStep.states(direct, appleID)
					guideStart = SetupStep.Item(step: SetupStep.allCases.first(where: { !live[$0.rawValue] }) ?? .developerMode)
				}
				.buttonStyle(AssignSecondaryButtonStyle())
			}
		case .ntfy:
			Text(String.localized("For apps you sign with Cloud. Connect Assign to Assign Web, then subscribe to your topic in the free ntfy app. After you sign in to the app once, Assign Web checks it while it's closed. Apps that only use a live socket, such as Messenger, WhatsApp, or Discord, can't be checked that way."))
				.font(.footnote).foregroundStyle(.secondary)
			if !done {
				HStack {
					Button(String.localized("Connect")) { showNotifications = true }
						.buttonStyle(AssignSecondaryButtonStyle())
					Button(String.localized("Skip")) { setup.ntfyHandled = true }
						.buttonStyle(AssignSecondaryButtonStyle())
				}
			} else if notify.isPaired, let u = notify.ntfyWebURL {
				Button(String.localized("Subscribe in ntfy")) { UIApplication.shared.open(u) }
					.buttonStyle(AssignSecondaryButtonStyle())
			}
		case .limits:
			Text(String.localized("A free Apple ID can have 3 apps installed at once (Assign counts as one) and make 10 App IDs per rolling 7 days. Each app uses one App ID; with Normal, each extension you keep uses one more. Apps last 7 days and Assign refreshes them. The App ID counter in Settings › Apple ID and on the Sign screen shows how many you have left."))
				.font(.footnote).foregroundStyle(.secondary)
			AppIDQuotaLine()
			if !done {
				Button(String.localized("Got it")) { setup.limitsSeen = true }
					.buttonStyle(AssignSecondaryButtonStyle())
			}
		}
	}

	/// Shown when Assign can't work out this iPhone's UDID by itself: pick it from the signing profile's
	/// devices (when the profile lists several), or type/paste it.
	@ViewBuilder
	private var _udidEntry: some View {
		let candidates = DeviceUDID.profileCandidates()
		if candidates.isEmpty {
			Text(String.localized("Assign couldn't read this iPhone's UDID automatically. Tap Get UDID, or copy it from Finder/iTunes, 3uTools or udid.tech and paste it below."))
				.font(.footnote).foregroundStyle(.secondary)
		} else {
			Text(String.localized("Assign's signing profile lists several devices. Tap this iPhone's UDID, or paste it below."))
				.font(.footnote).foregroundStyle(.secondary)
			ForEach(candidates, id: \.self) { candidate in
				Button {
					DeviceUDID.manual = candidate
					_manualUDID = candidate
					_manualUDIDInvalid = false
					AssignHaptics.success()
					tick += 1
				} label: {
					HStack {
						Text(candidate).font(.system(.footnote, design: .monospaced))
						Spacer(minLength: 0)
						Image(systemName: "checkmark.circle")
					}
				}
				.buttonStyle(AssignSecondaryButtonStyle())
			}
		}
		Button {
			DeviceUDID.startGetUDID()
		} label: {
			Label(String.localized("Get UDID"), systemImage: "arrow.down.circle")
		}
		.buttonStyle(AssignPrimaryButtonStyle())
		Text(String.localized("Tap Get UDID, allow the profile download in Safari, then install it in Settings › Profile Downloaded. iOS sends the UDID back to Assign."))
			.font(.caption).foregroundStyle(.secondary)
		TextField(String.localized("Enter UDID manually"), text: $_manualUDID)
			.textInputAutocapitalization(.characters)
			.autocorrectionDisabled()
			.font(.system(.footnote, design: .monospaced))
			.textFieldStyle(.roundedBorder)
			.onSubmit { _saveManualUDID() }
		if _manualUDIDInvalid {
			Text(String.localized("That doesn't look like a UDID. It should look like 00008120-000C08382EB8201E or be 40 hex digits."))
				.font(.caption).foregroundStyle(AssignTheme.warning)
		}
		Button(String.localized("Save UDID")) { _saveManualUDID() }
			.buttonStyle(AssignSecondaryButtonStyle())
			.disabled(_manualUDID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
	}

	private func _saveManualUDID() {
		guard let u = DeviceUDID.normalised(_manualUDID) else {
			_manualUDIDInvalid = true
			return
		}
		DeviceUDID.manual = u
		_manualUDID = u
		_manualUDIDInvalid = false
		AssignHaptics.success()
		tick += 1
	}

	private func _title(_ step: FirstLaunchSetup.Step) -> String {
		switch step {
		case .appleID: return .localized("Apple ID")
		case .udid: return .localized("This iPhone's UDID")
		case .install: return .localized("Install setup")
		case .ntfy: return .localized("Cloud notifications (ntfy)")
		case .limits: return .localized("App IDs and the 3-app limit")
		}
	}

	private func _icon(_ step: FirstLaunchSetup.Step) -> String {
		switch step {
		case .appleID: return "person.crop.circle.fill"
		case .udid: return "iphone"
		case .install: return "network"
		case .ntfy: return "bell.badge.fill"
		case .limits: return "number.square.fill"
		}
	}
}
