//
//  AppleIDView.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

import SwiftUI
import NimbleExtensions
import UIKit

struct AppleIDView: View {
	@ObservedObject private var manager = AppleIDManager.shared
	@State private var appleID = ""
	@State private var password = ""
	@State private var isWorking = false
	@State private var errorText: String?
	@State private var manualUDID = DeviceUDID.manual ?? ""
	@State private var manualUDIDInvalid = false
	@State private var udidRefresh = 0
	@State private var anisetteURL = AnisetteProvider.serverURL
	@State private var confirmRetry = false
	@State private var showAdvanced = false

	var body: some View {
		Form {
			if let signedIn = manager.signedInAppleID {
				Section {
					HStack(spacing: AssignTheme.Space.m) {
						AssignIconTile(systemImage: "person.crop.circle.badge.checkmark", tint: AssignTheme.success, size: 44, filled: false)
						VStack(alignment: .leading, spacing: AssignTheme.Space.xxs) {
							Text(signedIn)
								.font(AssignFont.rowTitle)
								.lineLimit(1)
								.minimumScaleFactor(0.8)
								.textSelection(.enabled)
							if let team = manager.teamName {
								Text(team).font(.caption).foregroundStyle(.secondary).lineLimit(1)
							}
						}
						Spacer(minLength: 0)
						AssignBadge(text: String.localized("Signed in"), tone: .success)
					}
					.padding(.vertical, AssignTheme.Space.xs)
					.accessibilityElement(children: .combine)
					AppIDQuotaLine()
					Button(role: .destructive) {
						AssignHaptics.warning()
						manager.signOut()
					} label: {
						Label(String.localized("Sign Out"), systemImage: "rectangle.portrait.and.arrow.right")
					}
				} footer: {
					Text(String.localized("Your password and session stay in this iPhone's Keychain."))
				}
			} else {
				Section {
					HStack(alignment: .top, spacing: AssignTheme.Space.m) {
						AssignIconTile(systemImage: "person.crop.circle.fill", size: 40)
						VStack(alignment: .leading, spacing: AssignTheme.Space.xxs) {
							Text(String.localized("Sign in with an Apple ID"))
								.font(AssignFont.rowTitle)
							Text(String.localized("Free or paid. A spare Apple ID is safest."))
								.font(.footnote)
								.foregroundStyle(.secondary)
						}
						Spacer(minLength: 0)
						AssignInfoButton(
							title: String.localized("How Apple ID signing works"),
							message: String.localized("Assign creates a development certificate, registers this device and makes a provisioning profile for each app you sign. Free accounts: apps last 7 days, 3 active apps, 10 App IDs a week.")
						)
					}
					.padding(.vertical, AssignTheme.Space.xs)

					TextField(String.localized("Apple ID (email)"), text: $appleID)
						.textInputAutocapitalization(.never)
						.keyboardType(.emailAddress)
						.textContentType(.username)
						.autocorrectionDisabled()
					SecureField(String.localized("Password"), text: $password)
						.textContentType(.password)
						.onSubmit { _attemptSignIn() }
				}

				Section {
					Button {
						_attemptSignIn()
					} label: {
						HStack(spacing: AssignTheme.Space.s) {
							if isWorking {
								ProgressView().tint(.white)
							}
							Text(isWorking ? String.localized("Signing In…") : String.localized("Sign In"))
						}
					}
					.buttonStyle(AssignPrimaryButtonStyle())
					.disabled(isWorking || appleID.isEmpty || password.isEmpty)
					.listRowInsets(EdgeInsets())
					.listRowBackground(Color.clear)
				}
			}

			if let status = manager.status {
				Section {
					HStack(spacing: AssignTheme.Space.m) {
						ProgressView()
						Text(status).font(.subheadline)
					}
					.accessibilityElement(children: .combine)
				}
				.transition(.opacity)
			}

			if let errorText {
				Section {
					AssignErrorCard(
						title: String.localized("Sign-in didn't work"),
						message: errorText,
						suggestion: _suggestion(for: errorText)
					)
					.listRowInsets(EdgeInsets())
					.listRowBackground(Color.clear)
				}
				.transition(.opacity)
			}

			Section {
				if let resolved = DeviceUDID.resolve() {
					VStack(alignment: .leading, spacing: AssignTheme.Space.xs) {
						HStack {
							Text(String.localized("UDID")).font(.subheadline.weight(.semibold))
							Spacer()
							AssignBadge(text: resolved.source, systemImage: "checkmark.circle.fill", tone: .success)
						}
						Text(resolved.udid)
							.font(.footnote.monospaced())
							.foregroundStyle(.secondary)
							.textSelection(.enabled)
					}
					.padding(.vertical, AssignTheme.Space.xxs)
					.accessibilityElement(children: .combine)
				} else {
					HStack {
						Text(String.localized("UDID"))
						Spacer()
						AssignBadge(text: String.localized("Unknown"), tone: .warning)
					}
				}
				// The UDID is read-only here. Manual entry is only offered when Assign doesn't know it at all
				// (no installer file and no pairing file). Another device is chosen in "Sign for another device".
				if DeviceUDID.resolve() == nil {
					let candidates = DeviceUDID.profileCandidates()
					if !candidates.isEmpty {
						Text(String.localized("Assign's signing profile lists several devices. Tap this iPhone's UDID."))
							.font(.footnote).foregroundStyle(.secondary)
						ForEach(candidates, id: \.self) { candidate in
							Button {
								DeviceUDID.manual = candidate
								manualUDID = candidate
								manualUDIDInvalid = false
								udidRefresh += 1
								AssignHaptics.success()
							} label: {
								HStack {
									Text(candidate).font(.footnote.monospaced())
									Spacer()
									Image(systemName: "checkmark.circle")
								}
							}
						}
					}
					Button {
						DeviceUDID.startGetUDID()
					} label: {
						Label(String.localized("Get UDID"), systemImage: "arrow.down.circle")
					}
					TextField(String.localized("Enter UDID manually"), text: $manualUDID)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
						.font(.footnote.monospaced())
						.onSubmit { _saveManualUDID() }
						.onChange(of: manualUDID) { _ in manualUDIDInvalid = false }
					if manualUDIDInvalid {
						Text(String.localized("That doesn't look like a UDID. It should look like 00008120-000C08382EB8201E or be 40 hex digits."))
							.font(.caption).foregroundStyle(.red)
					}
					Button(String.localized("Save UDID")) { _saveManualUDID() }
				}
			} header: {
				Text(String.localized("This Device"))
			} footer: {
				if DeviceUDID.resolve() != nil {
					Text(String.localized("Used automatically. To sign for a different iPhone, use Sign for another device."))
				} else {
					Text(String.localized("Assign reads this iPhone's UDID from its signing profile when it can. Otherwise, tap Get UDID and install the profile it downloads, or copy the UDID from Finder/iTunes, 3uTools or udid.tech and paste it here."))
				}
			}

			Section {
				DisclosureGroup(isExpanded: $showAdvanced) {
					TextField(AnisetteProvider.defaultServerURL, text: $anisetteURL)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
						.keyboardType(.URL)
						.font(.footnote)
						.onSubmit { saveAnisette() }
					Button(String.localized("Save Server")) { saveAnisette() }
					Button(String.localized("Use Default")) {
						anisetteURL = AnisetteProvider.defaultServerURL
						saveAnisette()
					}
				} label: {
					HStack {
						Label(String.localized("Anisette server"), systemImage: "server.rack")
						Spacer()
						AssignInfoButton(
							title: String.localized("Anisette server"),
							message: String.localized("Apple requires machine identity (\"anisette\") headers when signing in. Assign gets them from this server (v3 protocol, falling back to v1). It never sees your password.")
						)
					}
				}
			} header: {
				Text(String.localized("Advanced"))
			}
		}
		.animation(AssignTheme.spring, value: errorText)
		.animation(AssignTheme.spring, value: manager.status)
		.scrollDismissesKeyboard(.interactively)
		.assignTabBarClearance()
		.navigationTitle(String.localized("Apple ID"))
		.onReceive(NotificationCenter.default.publisher(for: .assignUDIDReceived)) { _ in
			manualUDID = DeviceUDID.manual ?? manualUDID
			manualUDIDInvalid = false
			udidRefresh += 1
		}
		.onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
			// The local fallback saves the UDID when iOS posts it, even if the redirect back doesn't open Assign.
			udidRefresh += 1
		}
		.confirmationDialog(
			String.localized("Try signing in again?"),
			isPresented: $confirmRetry,
			titleVisibility: .visible
		) {
			Button(String.localized("Check my details and try again")) { signIn() }
			Button(String.localized("Cancel"), role: .cancel) {}
		} message: {
			Text(String.localized("The last sign-in attempts failed. Repeated failed attempts can lock your Apple ID, so check the password and code first."))
		}
		.sheet(isPresented: Binding(
			get: { manager.pendingTwoFactor != nil },
			set: { if !$0 && manager.pendingTwoFactor != nil { manager.answerTwoFactor(nil) } }
		)) {
			if let request = manager.pendingTwoFactor {
				TwoFactorView(request: request) { manager.answerTwoFactor($0) }
			}
		}
	}

	private func _attemptSignIn() {
		guard !isWorking, !appleID.isEmpty, !password.isEmpty else { return }
		AssignHaptics.tap()
		if manager.needsRetryConfirmation { confirmRetry = true } else { signIn() }
	}

	/// A plain next step for common sign-in failures.
	private func _suggestion(for error: String) -> String {
		let e = error.lowercased()
		if e.contains("-21669") || e.contains("code") || e.contains("2fa") || e.contains("verification") {
			return String.localized("Request a fresh code and type it straight in. If it fails twice, stop and wait a while so Apple doesn't lock the account.")
		}
		if e.contains("-22406") || e.contains("password") || e.contains("incorrect") {
			return String.localized("Check the Apple ID and password, then try once more. Repeated failures can lock the account.")
		}
		if e.contains("locked") || e.contains("disabled") {
			return String.localized("Unlock the account at iforgot.apple.com before trying again.")
		}
		if e.contains("anisette") || e.contains("network") || e.contains("offline") || e.contains("timed out") {
			return String.localized("Check your connection, or switch to the default Anisette server under Advanced.")
		}
		return String.localized("Wait a minute, check your details, then try once more.")
	}

	private func saveAnisette() {
		AssignHaptics.success()
		AnisetteProvider.serverURL = anisetteURL
		Task { await AnisetteProvider.shared.reset() }
	}

	private func signIn() {
		isWorking = true
		errorText = nil
		Task { @MainActor in
			do {
				try await manager.signIn(appleID: appleID.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
				password = ""
				AssignHaptics.success()
			} catch {
				errorText = error.localizedDescription
				AssignHaptics.error()
			}
			isWorking = false
		}
	}

	private func _saveManualUDID() {
		guard let u = DeviceUDID.normalised(manualUDID) else {
			manualUDIDInvalid = true
			return
		}
		DeviceUDID.manual = u
		manualUDID = u
		manualUDIDInvalid = false
		udidRefresh += 1
		AssignHaptics.success()
	}
}

struct TwoFactorView: View {
	let request: TwoFactorRequest
	let onAnswer: (TwoFactorAction?) -> Void
	@State private var code = ""
	@FocusState private var focused: Bool

	var body: some View {
		NavigationView {
			Form {
				Section {
					VStack(spacing: AssignTheme.Space.m) {
						AssignIconTile(systemImage: request.method == .device ? "lock.iphone" : "message.fill", size: 52, filled: false)
						Text(request.method == .device
							 ? String.localized("Enter the code shown on your other Apple devices.")
							 : String.localized("Enter the code sent to your phone by SMS."))
							.font(.subheadline)
							.foregroundStyle(.secondary)
							.multilineTextAlignment(.center)
						TextField(String.localized("6-digit code"), text: $code)
							.keyboardType(.numberPad)
							.textContentType(.oneTimeCode)
							.font(.system(.title, design: .rounded).weight(.semibold).monospacedDigit())
							.multilineTextAlignment(.center)
							.focused($focused)
							.padding(.vertical, AssignTheme.Space.s)
							.background(
								RoundedRectangle(cornerRadius: AssignTheme.Radius.control, style: .continuous)
									.fill(AssignTheme.surfaceRaised)
							)
							.accessibilityLabel(Text(String.localized("Verification code")))
						Button {
							AssignHaptics.tap()
							onAnswer(.submit(GSAClient.cleanCode(code)))
						} label: {
							Text(String.localized("Verify"))
						}
						.buttonStyle(AssignPrimaryButtonStyle())
						.disabled(GSAClient.cleanCode(code).count < 6)
					}
					.padding(.vertical, AssignTheme.Space.s)
				}
				if !request.phoneNumbers.isEmpty {
					Section(String.localized("Send code by SMS instead")) {
						ForEach(request.phoneNumbers, id: \.id) { phone in
							Button {
								onAnswer(.sendSMS(phone.id))
							} label: {
								Label(phone.numberWithDialCode, systemImage: "message")
							}
						}
					}
				}
			}
			.navigationTitle(String.localized("Verification"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(String.localized("Cancel")) { onAnswer(nil) }
				}
			}
			.onAppear { focused = true }
		}
	}
}
