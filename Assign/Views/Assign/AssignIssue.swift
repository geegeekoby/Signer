//
//  AssignIssue.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Turns a raw error into one short, friendly card: title, one-line cause,
//  a Fix it action and the raw text tucked behind Details.
//

import SwiftUI
import UIKit

struct AssignIssue: Equatable {
	enum Fix: Equatable { case setup, appleID, retry, resign, resignAssign, none }

	let title: String
	let cause: String
	let fix: Fix
	let raw: String

	var fixTitle: String {
		switch fix {
		case .setup: return .localized("Fix setup")
		case .appleID: return .localized("Check Apple ID")
		case .retry: return .localized("Try again")
		case .resign: return .localized("Re-sign")
		case .resignAssign: return .localized("Re-sign Assign")
		case .none: return ""
		}
	}

	init(raw: String) {
		self.raw = raw
		let e = raw.lowercased()
		if e.contains("is encrypted") || e.contains("cryptid") {
			title = .localized("This IPA is encrypted")
			cause = .localized("App Store copies are encrypted and can't run inside Assign. Import a decrypted IPA of this app instead.")
			fix = .none
		} else if e.contains("assign-guest-selfcheck") {
			title = .localized("Assign's signature check failed")
			cause = .localized("Assign read back the signature it just wrote and it doesn't match the certificate Assign runs under. The details below say exactly what differs.")
			fix = .resign
		} else if e.contains("assign-guest-signature") || (!e.contains("assign-host-certificate") && e.contains("code signature invalid") && (e.contains("dlopen") || e.contains("load the app"))) {
			title = .localized("iOS rejected this app's signature")
			cause = .localized("Assign's certificate is fine, but iOS refused the signature on this copy of the app. Tap Re-sign: Assign signs a fresh copy and opens it. If it still fails, restart your iPhone (iOS can keep an old signature cached) and run it again.")
			fix = .resign
		} else if e.contains("assign-host-certificate") {
			title = .localized("Assign needs this iPhone's certificate")
			cause = .localized("iOS only loads an app inside Assign when that app is signed with the exact certificate Assign itself is signed with. Tap Re-sign Assign. The loopback VPN has to be on and Assign has to be paired. Assign closes when the install finishes; open it again, then run the app.")
			fix = .resignAssign
		} else if e.contains("0xe8008018") || e.contains("identity used to sign the executable is no longer valid") {
			// Not a profile mismatch: installd refused the signing certificate itself.
			title = .localized("Signing certificate no longer valid")
			cause = .localized("iOS refused the certificate this app was signed with (0xe8008018). The certificate has been revoked or expired, or iOS blocked it. This isn't a provisioning profile mismatch, so re-signing with the same certificate won't help. For an app signed with a developer or enterprise certificate, keep Assign Shield (DNS) on: Install then uses iOS's own installer without the VPN, and Shield stops the revoke check. If it still fails, sign with a different certificate.")
			fix = .none
		} else if e.contains("0xe8008015") || e.contains("applicationverificationfailed") || e.contains("valid provisioning profile") || e.contains("embedded.mobileprovision") {
			// Checked first: these messages mention the profile and Apple ID, but the fix is a fresh signature.
			title = .localized("Signing profile didn't match")
			cause = .localized("iOS couldn't match the app's signature to its provisioning profile, so it refused to install it. Re-sign the app and install again.")
			fix = .resign
		} else if (e.contains("brokenpipe") || e.contains("broken pipe")) && (e.contains("secure session") || e.contains("pairing record") || e.contains("pair record")) || e.contains("could not open afc") {
			title = .localized("Connection record removed")
			cause = .localized("This iPhone no longer trusts Assign (for example after Unpair in Developer settings). Run Assign Installer on your computer again, then try the install.")
			fix = .setup
		} else if e.contains("brokenpipe") || e.contains("broken pipe") || e.contains("afc") {
			title = .localized("Lost the connection to iOS")
			cause = .localized("The link to this iPhone's installer dropped mid-upload.")
			fix = .setup
		} else if e.contains("invalidhost") || e.contains("pairing") || e.contains("pair record") {
			title = .localized("Pairing needs redoing")
			cause = .localized("iOS didn't accept Assign's pairing.")
			fix = .setup
		} else if e.contains("developermodenotenabled") || e.contains("developer mode is off") {
			title = .localized("Developer Mode is off")
			cause = .localized("iOS only accepts these installs with Developer Mode on.")
			fix = .setup
		} else if e.contains("couldn't open a connection") || e.contains("operation timeout") {
			// tunnelFailed mentions Developer Mode as something to check. That is not a report that it is off.
			// "connect: Operation timeout" (idevice 16) is a connection failure.
			title = .localized("Couldn't reach this iPhone")
			cause = .localized("The connection timed out. Check the loopback VPN is on and Developer Mode is still enabled. If you reset or re-paired the phone, pair Assign again.")
			fix = .setup
		} else if e.contains("10.7.0.1") || e.contains("lockdown") || e.contains("connection refused") || e.contains("timed out") || e.contains("vpn") || e.contains("tunnel") {
			title = .localized("Can't reach this iPhone")
			cause = .localized("The loopback VPN isn't connected.")
			fix = .setup
		} else if e.contains("apple id") || e.contains("appleid") || e.contains("2fa") || e.contains("two-factor") || e.contains("sign in") || e.contains("-2") && e.contains("gsa") {
			title = .localized("Apple ID needs attention")
			cause = .localized("Assign couldn't use your Apple ID session.")
			fix = .appleID
		} else if e.contains("certificate") || e.contains("provision") || e.contains("profile") {
			title = .localized("Signing didn't work")
			cause = .localized("There's a problem with the certificate or profile.")
			fix = .appleID
		} else {
			title = .localized("Install didn't finish")
			let first = raw.split(whereSeparator: { $0 == "\n" || $0 == "." }).first.map(String.init) ?? raw
			cause = first.count > 90 ? String(first.prefix(87)) + "…" : first
			fix = .retry
		}
	}
}

/// The one error card used by install flows.
struct AssignIssueCard: View {
	let issue: AssignIssue
	var onFix: () -> Void
	@State private var _showDetails = false
	@State private var _copied = false

	var body: some View {
		VStack(alignment: .leading, spacing: AssignTheme.Space.m) {
			HStack(alignment: .top, spacing: AssignTheme.Space.m) {
				AssignIconTile(systemImage: "exclamationmark.triangle.fill", tint: AssignTheme.danger, size: 36, filled: false)
				VStack(alignment: .leading, spacing: AssignTheme.Space.xxs) {
					Text(issue.title).font(AssignFont.label)
					Text(issue.cause).font(.footnote).foregroundStyle(.secondary)
				}
				Spacer(minLength: 0)
			}
			if issue.fix != .none {
				Button {
					AssignHaptics.tap()
					onFix()
				} label: {
					Text(issue.fixTitle)
				}
				.buttonStyle(AssignSecondaryButtonStyle())
			}

			DisclosureGroup(isExpanded: $_showDetails) {
				VStack(alignment: .leading, spacing: AssignTheme.Space.s) {
					Text(issue.raw)
						.font(.caption.monospaced())
						.foregroundStyle(.secondary)
						.textSelection(.enabled)
						.frame(maxWidth: .infinity, alignment: .leading)
					Button {
						UIPasteboard.general.string = issue.raw
						AssignHaptics.success()
						_copied = true
					} label: {
						Label(_copied ? String.localized("Copied") : String.localized("Copy"), systemImage: _copied ? "checkmark" : "doc.on.doc")
							.font(.footnote.weight(.semibold))
					}
					.buttonStyle(.borderless)
				}
				.padding(.top, AssignTheme.Space.xs)
			} label: {
				Text(String.localized("Details")).font(.footnote.weight(.semibold))
			}
			.tint(AssignTheme.accent)
		}
		.padding(AssignTheme.Space.l)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(
			RoundedRectangle(cornerRadius: AssignTheme.Radius.card, style: .continuous)
				.fill(AssignTheme.danger.opacity(0.08))
				.overlay(
					RoundedRectangle(cornerRadius: AssignTheme.Radius.card, style: .continuous)
						.strokeBorder(AssignTheme.danger.opacity(0.25), lineWidth: 1)
				)
		)
		.onAppear { AssignHaptics.error() }
	}
}

/// Segmented step indicator: done steps filled, the current one highlighted.
struct AssignStepProgress: View {
	let done: [Bool]
	var current: Int? = nil

	var body: some View {
		HStack(spacing: AssignTheme.Space.xs + 2) {
			ForEach(done.indices, id: \.self) { i in
				Capsule()
					.fill(done[i] ? AnyShapeStyle(AssignTheme.accentGradient) : AnyShapeStyle(Color.primary.opacity(i == current ? 0.28 : 0.12)))
					.frame(height: 6)
					.overlay(
						Capsule().strokeBorder(i == current ? AssignTheme.accent : Color.clear, lineWidth: 1.5)
					)
			}
		}
		.animation(AssignTheme.spring, value: done)
		.animation(AssignTheme.spring, value: current)
		.accessibilityElement()
		.accessibilityLabel(Text(String.localized("%lld of %lld steps done", arguments: done.filter { $0 }.count, done.count)))
	}
}
