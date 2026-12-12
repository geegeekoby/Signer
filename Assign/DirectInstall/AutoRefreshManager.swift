//
//  AutoRefreshManager.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Refreshes apps that are about to expire without asking: when Assign opens or returns to the
//  front, from assign://refresh, and (best effort) from a background refresh task.
//

import SwiftUI
import UIKit
import IDeviceSwift
import UserNotifications
#if !targetEnvironment(macCatalyst)
import BackgroundTasks
#endif

@MainActor
final class AutoRefreshManager: ObservableObject {
	static let shared = AutoRefreshManager()
	static let enabledKey = "Assign.autoRefresh.enabled"
	/// Must match BGTaskSchedulerPermittedIdentifiers in Info.plist. Deliberately not derived from the bundle ID,
	/// which changes when Assign is re-signed with a team suffix.
	nonisolated static let backgroundIdentifier = "com.geegeekoby.assign.autoRefresh"
	private static let selfKey = "assign.self"
	private static let minGap: TimeInterval = 12 * 3600
	private static let window: TimeInterval = 2 * 24 * 3600

	struct Banner: Equatable {
		enum Kind { case working, done, problem }
		var text: String
		var kind: Kind
	}

	@Published private(set) var banner: Banner?
	private(set) var isRunning = false
	private var lastURLRequest = Date.distantPast
	private var hideTask: Task<Void, Never>?
	private let attemptsKey = "Assign.autoRefresh.attempts"

	var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

	// MARK: Expiry
	/// When the profile Assign is running under stops working, read from embedded.mobileprovision.
	static var ownProfileExpiry: Date? {
		guard
			let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
			let data = try? Data(contentsOf: url),
			let start = data.range(of: Data("<?xml".utf8)),
			let end = data.range(of: Data("</plist>".utf8)),
			start.lowerBound < end.upperBound
		else { return nil }
		let plist = data.subdata(in: start.lowerBound..<end.upperBound)
		let dict = (try? PropertyListSerialization.propertyList(from: plist, format: nil)) as? [String: Any]
		return dict?["ExpirationDate"] as? Date
	}

	private func _lastAttempt(_ key: String) -> Date {
		let map = UserDefaults.standard.dictionary(forKey: attemptsKey) as? [String: Double] ?? [:]
		return Date(timeIntervalSince1970: map[key] ?? 0)
	}

	private func _setAttempt(_ key: String) {
		var map = UserDefaults.standard.dictionary(forKey: attemptsKey) as? [String: Double] ?? [:]
		map[key] = Date().timeIntervalSince1970
		UserDefaults.standard.set(map, forKey: attemptsKey)
	}

	private func _key(_ record: DirectRefreshRecord) -> String { record.isAssign ? Self.selfKey : record.bundleIdentifier }

	/// Tracked apps to refresh, other apps first and Assign itself last.
	func targets(all: Bool, honourLimit: Bool) -> [DirectRefreshRecord] {
		let manager = DirectInstallManager.shared
		let now = Date()
		func allowed(_ key: String) -> Bool { !honourLimit || now.timeIntervalSince(_lastAttempt(key)) > Self.minGap }
		var list = manager.records.filter {
			!$0.isAssign
			&& (all || $0.expiresAt.timeIntervalSinceNow < Self.window)
			&& allowed($0.bundleIdentifier)
		}
		let own = manager.records.first(where: { $0.isAssign })
		let ownExpiry = Self.ownProfileExpiry ?? own?.expiresAt
		let ownDue = all || (ownExpiry.map { $0.timeIntervalSinceNow < Self.window } ?? false)
		if ownDue && allowed(Self.selfKey) {
			list.append(own ?? DirectRefreshRecord(
				bundleIdentifier: Bundle.main.bundleIdentifier ?? "",
				originalIdentifier: Bundle.main.bundleIdentifier ?? "",
				name: "Assign",
				sourceUUID: nil,
				installedAt: ownExpiry?.addingTimeInterval(-7 * 24 * 3600) ?? now,
				isAssign: true
			))
		}
		return list
	}

	// MARK: Triggers
	/// Assign opened or came back to the front.
	func runOnForeground() async {
		guard isEnabled else { return }
		try? await Task.sleep(nanoseconds: 1_500_000_000)
		guard !isRunning, Date().timeIntervalSince(lastURLRequest) > 15 else { return }
		let manager = DirectInstallManager.shared
		manager.updatePairingState()
		guard manager.hasPairing, AppleIDManager.shared.signedInAppleID != nil else { return }
		guard !targets(all: false, honourLimit: true).isEmpty else { return }
		await _perform(all: false, honourLimit: true, vpnWait: 20)
	}

	/// assign://refresh[?all=1][&close=1]
	func handleURL(all: Bool, close: Bool) async {
		lastURLRequest = Date()
		var waited = 0
		while isRunning && waited < 120 {
			try? await Task.sleep(nanoseconds: 1_000_000_000)
			waited += 1
		}
		await _perform(all: all, honourLimit: false, vpnWait: 45)
		if close {
			// iOS has no "close this app" call; hand the screen back to Shortcuts instead.
			try? await Task.sleep(nanoseconds: 1_500_000_000)
			if let url = URL(string: "shortcuts://") { _ = await UIApplication.shared.open(url) }
		}
	}

	func dismissBanner() {
		hideTask?.cancel()
		withAnimation { banner = nil }
	}

	// MARK: Work
	private func _show(_ text: String, _ kind: Banner.Kind, hideAfter: TimeInterval? = nil) {
		hideTask?.cancel()
		withAnimation { banner = Banner(text: text, kind: kind) }
		if let hideAfter {
			hideTask = Task {
				try? await Task.sleep(nanoseconds: UInt64(hideAfter * 1_000_000_000))
				if !Task.isCancelled { withAnimation { self.banner = nil } }
			}
		}
	}

	private func _notify(id: String, title: String, body: String) {
		let center = UNUserNotificationCenter.current()
		center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
			guard granted else { return }
			let content = UNMutableNotificationContent()
			content.title = title
			content.body = body
			center.add(UNNotificationRequest(
				identifier: id,
				content: content,
				trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
			))
		}
	}

	private func _perform(all: Bool, honourLimit: Bool, vpnWait: Int) async {
		guard !isRunning else { return }
		isRunning = true
		defer { isRunning = false }
		let manager = DirectInstallManager.shared
		let appleID = AppleIDManager.shared
		manager.updatePairingState()
		guard manager.hasPairing else {
			_show(.localized("Pair Assign with this iPhone first (Settings › On-device install)."), .problem, hideAfter: 8)
			return
		}
		guard appleID.signedInAppleID != nil else {
			_notify(id: "Assign.autoRefresh.signin", title: .localized("Sign in to refresh"), body: .localized("Open Assign and sign in with your Apple ID so your apps can be refreshed."))
			_show(.localized("Sign in with your Apple ID to refresh."), .problem, hideAfter: 8)
			return
		}
		let list = targets(all: all, honourLimit: honourLimit)
		guard !list.isEmpty else {
			_show(.localized("Done. Nothing needs refreshing yet."), .done, hideAfter: 5)
			return
		}
		_show(.localized("Waiting for the loopback VPN…"), .working)
		var ready = false
		var tries = 0
		while true {
			if await manager.checkVPNNow().isReady { ready = true; break }
			tries += 1
			if tries * 2 > vpnWait { break }
			try? await Task.sleep(nanoseconds: 2_000_000_000)
		}
		guard ready else {
			_show(.localized("The loopback VPN isn't on, so nothing was refreshed."), .problem, hideAfter: 8)
			return
		}
		appleID.unattended = true
		defer { appleID.unattended = false }
		var done: [String] = []
		var failed: [String] = []
		for (index, record) in list.enumerated() {
			_setAttempt(_key(record))
			_show(.localized("Refreshing %@ (%@ of %@)…", arguments: record.name, String(index + 1), String(list.count)), .working)
			do {
				try await manager.refresh(record, viewModel: InstallerStatusViewModel(isIdevice: true))
				done.append(record.name)
			} catch {
				if let e = error as? AppleIDError {
					switch e {
					case .twoFactorRequired, .notSignedIn, .auth:
						_notify(id: "Assign.autoRefresh.signin", title: .localized("Sign in to refresh"), body: .localized("Apple needs you to sign in again. Open Assign › Settings › Apple ID."))
						_show(.localized("Apple needs you to sign in again."), .problem, hideAfter: 10)
						return
					default: break
					}
				}
				failed.append(record.name)
			}
		}
		if failed.isEmpty {
			_show(.localized("Done. Refreshed %@.", arguments: done.joined(separator: ", ")), .done, hideAfter: 6)
		} else {
			_notify(id: "Assign.autoRefresh.failed", title: .localized("Couldn't refresh everything"), body: .localized("Open Assign › Settings › On-device install to see what went wrong: %@", arguments: failed.joined(separator: ", ")))
			_show(.localized("Couldn't refresh %@.", arguments: failed.joined(separator: ", ")), .problem, hideAfter: 10)
		}
	}

	// MARK: Background (best effort; iOS decides if and when it runs)
	nonisolated static func registerBackgroundTask() {
		#if !targetEnvironment(macCatalyst)
		BGTaskScheduler.shared.register(forTaskWithIdentifier: backgroundIdentifier, using: nil) { task in
			Task { @MainActor in AutoRefreshManager.shared.handleBackground(task) }
		}
		#endif
	}

	func scheduleBackground() {
		#if !targetEnvironment(macCatalyst)
		guard isEnabled else { return }
		let request = BGAppRefreshTaskRequest(identifier: Self.backgroundIdentifier)
		request.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
		try? BGTaskScheduler.shared.submit(request)
		#endif
	}

	#if !targetEnvironment(macCatalyst)
	private func handleBackground(_ task: BGTask) {
		scheduleBackground()
		let work = Task { @MainActor in
			let manager = DirectInstallManager.shared
			manager.updatePairingState()
			if isEnabled, manager.hasPairing, AppleIDManager.shared.signedInAppleID != nil {
				let due = targets(all: false, honourLimit: true)
				if !due.isEmpty {
					if await manager.checkVPNNow().isReady {
						await _perform(all: false, honourLimit: true, vpnWait: 0)
					} else if Date().timeIntervalSince(_lastAttempt("bg.reminder")) > Self.minGap {
						_setAttempt("bg.reminder")
						_notify(id: "Assign.autoRefresh.due", title: .localized("Apps need refreshing"), body: .localized("Turn on the WireGuard tunnel “Assign” and open Assign: %@", arguments: due.map(\.name).joined(separator: ", ")))
					}
				}
			}
			task.setTaskCompleted(success: true)
		}
		task.expirationHandler = { work.cancel() }
	}
	#endif
}

// MARK: - Banner
struct AutoRefreshBanner: View {
	@ObservedObject private var manager = AutoRefreshManager.shared

	var body: some View {
		if let banner = manager.banner {
			HStack(spacing: 8) {
				switch banner.kind {
				case .working: ProgressView().controlSize(.small)
				case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(AssignTheme.accent)
				case .problem: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
				}
				Text(banner.text).font(.footnote.weight(.medium)).lineLimit(2)
			}
			.padding(.horizontal, 14)
			.padding(.vertical, 8)
			.background(.ultraThinMaterial, in: Capsule())
			.onTapGesture { manager.dismissBanner() }
			.transition(.move(edge: .top).combined(with: .opacity))
			.padding(.horizontal)
		}
	}
}
