//
//  AssignUpdater.swift
//  Assign (GPL-3.0-or-later)
//
//  Checks the published version.json on the "installer" release and offers an in-app update.
//  The update itself reuses the Assign re-sign + install route (see DirectInstallManager.updateAssign).
//

import Foundation
import SwiftUI

struct AssignRelease: Decodable, Equatable {
	let version: String
	let build: String?
	let ipa: String
	let notes: String?
}

@MainActor
final class AssignUpdater: ObservableObject {
	static let shared = AssignUpdater()

	static let manifestURL = URL(string: "https://github.com/geegeekoby/Signer/releases/download/installer/version.json")!

	@Published private(set) var available: AssignRelease?
	@Published var showPrompt = false
	@Published private(set) var checking = false
	@Published private(set) var statusText: String?
	/// Set when the user taps Update; the install sheet opens once the prompt has finished dismissing.
	var pendingStart: AssignRelease?

	private var snoozed = Set<String>() // "Later": only until the next launch (in memory)
	private var lastCheck: Date?
	private let minInterval: TimeInterval = 30 * 60

	var currentVersion: String {
		Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
	}

	/// Numeric, dot-separated comparison: "2.13.10" is newer than "2.13.9".
	static func isNewer(_ a: String, than b: String) -> Bool {
		let x = a.split(separator: ".").map { Int($0) ?? 0 }
		let y = b.split(separator: ".").map { Int($0) ?? 0 }
		for i in 0..<max(x.count, y.count) {
			let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
			if l != r { return l > r }
		}
		return false
	}

	/// Launch / foreground check, at most once every 30 minutes.
	func checkIfDue() async {
		if let lastCheck, Date().timeIntervalSince(lastCheck) < minInterval { return }
		await check(userInitiated: false)
	}

	/// Fetches version.json. userInitiated shows a result even when there's nothing new and ignores "Later".
	func check(userInitiated: Bool) async {
		guard !checking else { return }
		checking = true
		if userInitiated { statusText = String.localized("Checking…") }
		defer { checking = false }
		do {
			var req = URLRequest(url: Self.manifestURL)
			req.cachePolicy = .reloadIgnoringLocalCacheData
			req.timeoutInterval = 15
			let (data, resp) = try await URLSession.shared.data(for: req)
			guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
				throw NSError(domain: "Assign", code: 1, userInfo: [NSLocalizedDescriptionKey: String.localized("The update server didn't answer.")])
			}
			let release = try JSONDecoder().decode(AssignRelease.self, from: data)
			lastCheck = Date()
			if Self.isNewer(release.version, than: currentVersion) {
				available = release
				statusText = String.localized("Assign %@ is available.", arguments: release.version)
				if userInitiated || !snoozed.contains(release.version) {
					if DirectInstallPresenter.shared.job == nil { showPrompt = true }
				}
			} else {
				available = nil
				statusText = String.localized("Assign is up to date (%@).", arguments: currentVersion)
			}
		} catch {
			// Silent on launch; the Settings row shows the reason.
			statusText = userInitiated ? String.localized("Couldn't check for updates: %@", arguments: error.localizedDescription) : nil
		}
	}

	func later() {
		if let v = available?.version { snoozed.insert(v) }
		showPrompt = false
	}

	func startUpdate() {
		guard let available else { return }
		pendingStart = available
		showPrompt = false
	}

	/// Called when the prompt sheet has gone away.
	func promptDismissed() {
		guard let release = pendingStart else { return }
		pendingStart = nil
		DirectInstallPresenter.shared.job = DirectInstallJob(
			kind: .updateAssign(release), app: nil,
			title: String.localized("Update Assign to %@", arguments: release.version)
		)
	}
}

// MARK: - Prompt
struct UpdatePromptView: View {
	@ObservedObject private var updates = AssignUpdater.shared
	@ObservedObject private var manager = DirectInstallManager.shared
	@ObservedObject private var appleID = AppleIDManager.shared

	var body: some View {
		VStack(spacing: AssignTheme.Space.l) {
			AssignIconTile(systemImage: "arrow.down.circle.fill", size: 64)
				.padding(.top, AssignTheme.Space.xl)
			Text(String.localized("Update available")).font(AssignFont.title)
			if let r = updates.available {
				Text(String.localized("Assign %@ is ready. You have %@.", arguments: r.version, updates.currentVersion))
					.font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
				if let notes = r.notes, !notes.isEmpty {
					Text(notes).font(.footnote).foregroundStyle(.secondary)
						.padding(AssignTheme.Space.m).frame(maxWidth: .infinity, alignment: .leading).assignCardBackground()
				}
			}
			VStack(alignment: .leading, spacing: AssignTheme.Space.xs) {
				Label(String.localized("Assign closes when the install finishes. Open it again afterwards."), systemImage: "info.circle")
				if appleID.signedInAppleID == nil {
					Label(String.localized("Sign in with your Apple ID first (Settings › Apple ID)."), systemImage: "exclamationmark.triangle")
				} else if !manager.hasPairing {
					Label(String.localized("This iPhone isn't paired yet. Update will take you through setup."), systemImage: "exclamationmark.triangle")
				} else if !manager.isReady {
					Label(String.localized("Turn on the WireGuard tunnel “Assign”, then tap Update."), systemImage: "exclamationmark.triangle")
				}
			}
			.font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
			Spacer(minLength: 0)
			Button(String.localized("Update")) { AssignHaptics.tap(); updates.startUpdate() }
				.buttonStyle(AssignPrimaryButtonStyle())
			Button(String.localized("Later")) { updates.later() }
				.buttonStyle(AssignPillButtonStyle(prominent: false))
		}
		.padding(AssignTheme.Space.xl)
		.background(AssignTheme.background.ignoresSafeArea())
		.presentationDetents([.medium, .large])
		.onAppear { manager.refreshVPN() }
		.interactiveDismissDisabled(false)
	}
}

// MARK: - Settings row
struct UpdateCheckRow: View {
	@ObservedObject private var updates = AssignUpdater.shared

	var body: some View {
		Button {
			Task { await updates.check(userInitiated: true) }
		} label: {
			HStack(spacing: AssignTheme.Space.m) {
				AssignIconTile(systemImage: "arrow.down.circle.fill", size: 29)
				VStack(alignment: .leading, spacing: 2) {
					Text(String.localized("Check for updates")).foregroundStyle(.primary)
					if let s = updates.statusText { Text(s).font(.caption).foregroundStyle(.secondary) }
				}
				Spacer()
				if updates.checking { ProgressView() }
			}
		}
	}
}
