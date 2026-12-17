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
	/// is closed is a separate, narrower capability (`accountCheckSupported`).
	static func cloudBlockReason(bundleID: String?) -> String? {
		guard let b = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty else {
			return "This app has no bundle ID, so Cloud isn't available"
		}
		return nil
	}

	static func cloudSupported(bundleID: String?) -> Bool {
		cloudBlockReason(bundleID: bundleID) == nil
	}

	/// Assign Web knows how to check this account while the app is closed. Free teams sign
	/// Instagram as com.burbn.instagram.<TEAMID>, so the base ID and any suffix both count.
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
			if Self.accountCheckSupported(bundleID: bundleID) {
				return "Assign Web checks your account about once a minute and pushes alerts through the ntfy app. Works when the app is closed or your phone is locked. Needs Assign paired with Assign Web and ntfy installed. Alerts can take up to a minute, and the small icon is ntfy's. Your login is stored encrypted on your Assign server."
			}
			return "Alerts this app posts through iOS are sent to Assign Web and pushed through the ntfy app, including when your phone is locked. Assign Web can't check this app's account while it's closed (that's Instagram), so an alert only goes out when the app posts it. Needs Assign paired with Assign Web and ntfy installed. The small icon is ntfy's."
		case "local":
			return "The app checks while it's running and shows alerts straight on this iPhone. Nothing goes through a server and no ntfy is needed. iOS pauses apps soon after you leave them, so you'll only get alerts while it's open or just closed."
		default:
			return "Normal: no Assign notifications. The app keeps whatever extensions you choose on the Sign screen and nothing goes through a server."
		}
	}
}
