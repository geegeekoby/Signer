//
//  AppleIDView.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

import SwiftUI
import NimbleExtensions

struct AppleIDView: View {
	@ObservedObject private var manager = AppleIDManager.shared
	@State private var appleID = ""
	@State private var password = ""
	@State private var isWorking = false
	@State private var errorText: String?
	@State private var manualUDID = DeviceUDID.manual ?? ""
	@State private var anisetteURL = AnisetteProvider.serverURL

	var body: some View {
		Form {
			if let signedIn = manager.signedInAppleID {
				Section {
					LabeledContent(String.localized("Apple ID"), value: signedIn)
					if let team = manager.teamName {
						LabeledContent(String.localized("Team"), value: team)
					}
					Button(String.localized("Sign Out"), role: .destructive) { manager.signOut() }
				} footer: {
					Text(String.localized("Your password and session are kept only in this device's Keychain."))
				}
			} else {
				Section {
					TextField(String.localized("Apple ID (email)"), text: $appleID)
						.textInputAutocapitalization(.never)
						.keyboardType(.emailAddress)
						.autocorrectionDisabled()
					SecureField(String.localized("Password"), text: $password)
					Button {
						signIn()
					} label: {
						HStack {
							Text(String.localized("Sign In"))
							if isWorking { Spacer(); ProgressView() }
						}
					}
					.disabled(isWorking || appleID.isEmpty || password.isEmpty)
				} header: {
					Text(String.localized("Apple ID"))
				} footer: {
					Text(String.localized("Use a free or paid Apple ID. Assign creates a development certificate, registers this device and makes a provisioning profile for each app you sign. Free accounts: apps last 7 days, 3 active apps, 10 App IDs a week. A secondary Apple ID is recommended."))
				}
			}

			if let status = manager.status {
				Section { HStack { ProgressView(); Text(status) } }
			}
			if let errorText {
				Section { Text(errorText).foregroundColor(.red).font(.footnote) }
			}

			Section {
				if let resolved = DeviceUDID.resolve() {
					LabeledContent(String.localized("UDID"), value: resolved.udid)
						.font(.footnote)
					LabeledContent(String.localized("Source"), value: resolved.source)
				} else {
					Text(String.localized("UDID unknown"))
						.foregroundColor(.secondary)
				}
				TextField(String.localized("Enter UDID manually"), text: $manualUDID)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.font(.footnote)
					.onSubmit { DeviceUDID.manual = manualUDID }
				Button(String.localized("Save UDID")) { DeviceUDID.manual = manualUDID }
			} header: {
				Text(String.localized("This Device"))
			} footer: {
				Text(String.localized("Assign reads the UDID from your pairing file (Settings → Installation → Tunnel & Pairing). Without one, copy the UDID from Finder/iTunes, 3uTools or udid.tech and paste it here."))
			}

			Section {
				TextField(AnisetteProvider.defaultServerURL, text: $anisetteURL)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.keyboardType(.URL)
					.onSubmit { saveAnisette() }
				Button(String.localized("Save Server")) { saveAnisette() }
				Button(String.localized("Use Default")) {
					anisetteURL = AnisetteProvider.defaultServerURL
					saveAnisette()
				}
			} header: {
				Text(String.localized("Anisette Server"))
			} footer: {
				Text(String.localized("Apple requires machine identity (\"anisette\") headers when signing in. Assign gets them from this server (v3 protocol, falling back to v1). It never sees your password."))
			}
		}
		.navigationTitle(String.localized("Apple ID"))
		.sheet(isPresented: Binding(
			get: { manager.pendingTwoFactor != nil },
			set: { if !$0 && manager.pendingTwoFactor != nil { manager.answerTwoFactor(nil) } }
		)) {
			if let request = manager.pendingTwoFactor {
				TwoFactorView(request: request) { manager.answerTwoFactor($0) }
			}
		}
	}

	private func saveAnisette() {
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
			} catch {
				errorText = error.localizedDescription
			}
			isWorking = false
		}
	}
}

struct TwoFactorView: View {
	let request: TwoFactorRequest
	let onAnswer: (TwoFactorAction?) -> Void
	@State private var code = ""

	var body: some View {
		NavigationView {
			Form {
				Section {
					TextField(String.localized("6-digit code"), text: $code)
						.keyboardType(.numberPad)
						.textContentType(.oneTimeCode)
					Button(String.localized("Verify")) { onAnswer(.submit(code)) }
						.disabled(code.count < 6)
				} footer: {
					Text(request.method == .device
						 ? String.localized("Enter the code shown on your other Apple devices.")
						 : String.localized("Enter the code sent to your phone by SMS."))
				}
				if !request.phoneNumbers.isEmpty {
					Section(String.localized("Send code by SMS instead")) {
						ForEach(request.phoneNumbers, id: \.id) { phone in
							Button(phone.numberWithDialCode) { onAnswer(.sendSMS(phone.id)) }
						}
					}
				}
			}
			.navigationTitle(String.localized("Two-Factor Authentication"))
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(String.localized("Cancel")) { onAnswer(nil) }
				}
			}
		}
	}
}
