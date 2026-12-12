//
//  ShortcutsGuideView.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Explains a Shortcuts personal automation that turns the loopback VPN on and opens assign://refresh.
//

import SwiftUI
import UIKit

struct ShortcutsGuideView: View {
	@State private var copied: String?

	private let refreshURL = "assign://refresh"

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 16) {
				VStack(alignment: .leading, spacing: 8) {
					Label(String.localized("Refresh with Shortcuts"), systemImage: "bolt.badge.clock")
						.font(.system(.title3, design: .rounded).weight(.bold))
					Text(String.localized("Assign can't switch another app's VPN on, but Shortcuts can. This automation turns your WireGuard tunnel Assign on, opens Assign so it refreshes anything with under 2 days left, then turns the VPN off."))
						.font(.subheadline).foregroundStyle(.secondary)
				}
				AssignSectionTitle(title: String.localized("Automation"), systemImage: "list.number")
				AssignCard {
					_step(1, String.localized("Shortcuts › Automation › New Automation › Time of Day. Choose a time your iPhone is usually awake and unlocked, set Repeat to Daily, then pick Run Immediately."))
					Text(String.localized("Shortcuts only offers Daily, Weekly and Monthly, not “every 5 days”. Daily is fine: Assign only refreshes apps with under 2 days left, so most days it does nothing. Opening an app needs the iPhone unlocked, so 3 AM may wait until you pick it up."))
						.font(.caption).foregroundStyle(.secondary)
					_step(2, String.localized("Add the action Set VPN. Set it to Connect and choose the WireGuard tunnel Assign (or LocalDevVPN if you use that instead)."))
					_step(3, String.localized("Add the action Open URLs and paste the link below."))
					HStack {
						Button { _copy(refreshURL) } label: {
							Label(copied == refreshURL ? String.localized("Copied") : String.localized("Copy assign://refresh"), systemImage: "doc.on.doc")
						}
						.buttonStyle(AssignPillButtonStyle())
						Button { _copy(refreshURL + "?close=1") } label: {
							Label(copied == refreshURL + "?close=1" ? String.localized("Copied") : String.localized("Copy with close=1"), systemImage: "doc.on.doc")
						}
						.buttonStyle(AssignPillButtonStyle(prominent: false))
					}
					Text(String.localized("Add ?all=1 to refresh every tracked app, not only the ones that are due. close=1 sends you back to Shortcuts when Assign has finished."))
						.font(.caption).foregroundStyle(.secondary)
					_step(4, String.localized("Add Wait and set it to 60 seconds."))
					_step(5, String.localized("Add Set VPN again, set to Disconnect, and choose the same tunnel (Assign)."))
					_step(6, String.localized("Turn off Notify When Run, then tap Done."))
				}
				AssignSectionTitle(title: String.localized("Simpler option"), systemImage: "app.badge.checkmark")
				AssignCard {
					Text(String.localized("Make an automation for App › Assign › Is Opened with just one action: Set VPN › Connect › Assign (the WireGuard tunnel), set to Run Immediately. Whenever you open Assign and something is due, it waits up to 20 seconds for the VPN and then refreshes by itself."))
						.font(.subheadline)
				}
				AssignSectionTitle(title: String.localized("Good to know"), systemImage: "info.circle")
				AssignCard {
					Text(String.localized("• With WireGuard, Assign answers the tunnel only while it's open. The automation opens it, so that's fine."))
					Text(String.localized("• Assign needs to be paired and signed in to your Apple ID. If Apple asks for a new 2FA code, Assign sends a notification instead of interrupting you."))
					Text(String.localized("• When Assign refreshes itself, iOS closes it; open it again afterwards."))
					Text(String.localized("• WireGuard tunnels appear in the Set VPN list under their name, so look for Assign. If it isn't there, open WireGuard once and check Settings › General › VPN & Device Management › VPN."))
					Text(String.localized("• Some people find Disconnect doesn't always run. That's harmless; turn the VPN off by hand if it stays on."))
				}
				.font(.footnote).foregroundStyle(.secondary)
			}
			.padding()
		}
		.background(Color(.systemGroupedBackground).ignoresSafeArea())
		.navigationTitle(String.localized("Shortcuts"))
	}

	@ViewBuilder private func _step(_ n: Int, _ text: String) -> some View {
		HStack(alignment: .top, spacing: 10) {
			Text("\(n)").font(.caption.weight(.bold)).foregroundStyle(.white)
				.frame(width: 22, height: 22).background(Circle().fill(AssignTheme.accent))
			Text(text).font(.subheadline)
		}
	}

	private func _copy(_ value: String) {
		UIPasteboard.general.string = value
		copied = value
		UINotificationFeedbackGenerator().notificationOccurred(.success)
	}
}
