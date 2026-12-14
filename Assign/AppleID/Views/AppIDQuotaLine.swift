//
//  AppIDQuotaLine.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

import SwiftUI

/// "X of 10 App IDs left this week" and when the next one frees up, for a signed-in free Apple ID.
/// Shows nothing while the count is unknown (signed out, paid team, or Apple couldn't be reached).
struct AppIDQuotaLine: View {
	/// App IDs the app about to be signed would need; a red warning shows when that is more than are left.
	var needed: Int? = nil
	@ObservedObject private var manager = AppleIDManager.shared

	private static let dateFormatter: DateFormatter = {
		let f = DateFormatter()
		f.dateStyle = .medium
		f.timeStyle = .short
		return f
	}()

	var body: some View {
		Group {
			if manager.signedInAppleID != nil, let q = manager.appIDQuota {
				VStack(alignment: .leading, spacing: AssignTheme.Space.xxs) {
					Label {
						Text(String.localized("%lld of %lld App IDs left this week", arguments: q.left, q.limit))
							.font(.footnote.weight(.semibold))
					} icon: {
						Image(systemName: "number.square").foregroundStyle(q.left == 0 ? Color.red : Color.accentColor)
					}
					if let next = q.nextFree {
						Text(String.localized("Next one frees up %@", arguments: Self.dateFormatter.string(from: next)))
							.font(.caption)
							.foregroundStyle(.secondary)
					}
					if let needed, needed > q.left {
						Text(needed == 1
							? String.localized("This needs an App ID and none are left. Apple will refuse until one frees up.")
							: String.localized("This needs up to %lld App IDs but only %lld are left. Turn off extensions or wait for one to free up.", arguments: needed, q.left))
							.font(.footnote.weight(.semibold))
							.foregroundStyle(.red)
							.fixedSize(horizontal: false, vertical: true)
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.accessibilityElement(children: .combine)
			}
		}
		.task { await manager.refreshAppIDQuota() }
	}
}
