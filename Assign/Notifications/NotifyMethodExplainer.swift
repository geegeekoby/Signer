//
//  NotifyMethodExplainer.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

import SwiftUI

/// Short explanation of the selected Notifications option (Normal / Local / Cloud).
/// Shared by every screen that shows the picker so the wording is the same everywhere.
struct NotifyMethodExplainer: View {
	let method: String
	let bundleID: String?
	@ObservedObject private var notify = NotificationsManager.shared

	/// Cloud can be chosen for any app that has a bundle ID. Account checking while the app
	/// is closed uses a captured read request. Instagram keeps its own checker.
	static func cloudBlockReason(bundleID: String?) -> String? {
		guard let b = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty else {
			return "This app has no bundle ID, so Cloud isn't available"
		}
		return nil
	}

	static func cloudSupported(bundleID: String?) -> Bool {
		cloudBlockReason(bundleID: bundleID) == nil
	}

	/// Instagram is checked with its own session cookie. Free teams sign it as
	/// com.burbn.instagram.<TEAMID>, so the base ID and any suffix both count.
	static func accountCheckSupported(bundleID: String?) -> Bool {
		guard let b = bundleID?.lowercased() else { return false }
		return b == "com.burbn.instagram" || b.hasPrefix("com.burbn.instagram.")
	}

	private var cloudSupported: Bool { Self.cloudSupported(bundleID: bundleID) }

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			Text(String.localized(explanation))
				.font(.footnote)
				.foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)
			if method == "cloud" && cloudSupported && !notify.isPaired {
				Text(String.localized("Pair Assign with Assign Web in Settings › Notifications first."))
					.font(.footnote)
					.foregroundStyle(.orange)
					.fixedSize(horizontal: false, vertical: true)
			}
			if method != "cloud", let reason = Self.cloudBlockReason(bundleID: bundleID) {
				Text(String.localized("Cloud: %@", arguments: String.localized(reason)))
					.font(.footnote)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.animation(.easeInOut(duration: 0.15), value: method)
	}

	private var explanation: String {
		switch method {
		case "cloud":
			if let reason = Self.cloudBlockReason(bundleID: bundleID) { return reason }
			return "After you sign in once, Assign Web repeats one read request from the app about once a minute and pushes alerts through ntfy. That works when the app is closed or your phone is locked. Needs Assign paired with Assign Web and ntfy installed. Alerts can take up to a minute, and the small icon is ntfy's. The session is stored encrypted on your Assign server. Apps that only keep a live socket open, such as Messenger, WhatsApp, or Discord, can't be checked this way while they're closed."
		case "local":
			return "The app checks while it's running and shows alerts straight on this iPhone. Nothing goes through a server and no ntfy is needed. iOS pauses apps soon after you leave them, so you'll only get alerts while it's open or just closed."
		default:
			return "Normal: no Assign notifications. The app keeps whatever extensions you choose on the Sign screen and nothing goes through a server."
		}
	}
}
