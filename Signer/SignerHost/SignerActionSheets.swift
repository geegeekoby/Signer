//
//  SignerActionSheets.swift
//  Signer
//
//  Part of Signer (GPL-3.0-or-later).
//

import SwiftUI
import NimbleExtensions

/// Lets library cells ask LibraryView to show the Apple ID / Run in Signer sheets.
final class SignerActionPresenter: ObservableObject {
	static let shared = SignerActionPresenter()
	@Published var appleIDApp: AnyApp?
	@Published var runApp: AnyApp?
}

struct AppleIDSignSheet: View {
	@Environment(\.dismiss) private var dismiss
	@ObservedObject private var manager = AppleIDManager.shared
	let app: AppInfoPresentable
	@State private var working = false
	@State private var errorText: String?

	var body: some View {
		NavigationView {
			Form {
				Section {
					LabeledContent(String.localized("App"), value: app.name ?? "")
					LabeledContent(String.localized("Bundle ID"), value: app.identifier ?? "")
				}
				if manager.signedInAppleID == nil {
					Section {
						NavigationLink(destination: AppleIDView()) {
							Label(String.localized("Sign in with Apple ID"), systemImage: "person.crop.circle")
						}
					}
				} else {
					Section {
						Button {
							start()
						} label: {
							Label(String.localized("Sign & Install"), systemImage: "signature")
						}
						.disabled(working)
					} footer: {
						Text(String.localized("Signs with your Apple ID's development certificate and installs with your current installation method. On free accounts the bundle ID gets your team ID appended and app extensions are removed."))
					}
				}
				if let status = manager.status {
					Section { HStack { ProgressView(); Text(status) } }
				}
				if let errorText {
					Section { Text(errorText).foregroundColor(.red).font(.footnote) }
				}
			}
			.navigationTitle(String.localized("Apple ID Signing"))
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(String.localized("Close")) { dismiss() }
				}
			}
		}
	}

	private func start() {
		working = true
		errorText = nil
		manager.signAndInstall(app) { error in
			working = false
			if let error {
				errorText = error.localizedDescription
			} else {
				dismiss()
			}
		}
	}
}

struct RunInSignerSheet: View {
	@Environment(\.dismiss) private var dismiss
	@ObservedObject private var apps = SignerAppsManager.shared
	@ObservedObject private var appleID = AppleIDManager.shared
	let app: AppInfoPresentable
	@State private var working = false
	@State private var errorText: String?

	var body: some View {
		NavigationView {
			Form {
				Section {
					LabeledContent(String.localized("App"), value: app.name ?? "")
				} footer: {
					Text(String.localized("Runs the app inside Signer instead of installing it, so it doesn't use one of your Apple ID's app slots or App IDs. Signer restarts into the app; open Signer again to come back. Some apps (extensions, push, iCloud, app groups) won't fully work."))
				}
				if appleID.signedInAppleID == nil {
					Section {
						NavigationLink(destination: AppleIDView()) {
							Label(String.localized("Sign in with Apple ID"), systemImage: "person.crop.circle")
						}
					} footer: {
						Text(String.localized("Needed so the app can be signed with the same team as Signer. Without it, Signer falls back to ad-hoc signing, which only works on a jailbreak that allows it."))
					}
				}
				Section {
					Button {
						start()
					} label: {
						Label(String.localized("Run in Signer"), systemImage: "play.rectangle")
					}
					.disabled(working)
				}
				if let status = apps.status ?? appleID.status {
					Section { HStack { ProgressView(); Text(status) } }
				}
				if let errorText {
					Section { Text(errorText).foregroundColor(.red).font(.footnote) }
				}
			}
			.navigationTitle(String.localized("Run in Signer"))
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(String.localized("Close")) { dismiss() }
				}
			}
		}
	}

	private func start() {
		working = true
		errorText = nil
		Task { @MainActor in
			do {
				let hosted = try await apps.add(app)
				apps.launch(hosted)
			} catch {
				errorText = error.localizedDescription
				apps.status = nil
			}
			working = false
		}
	}
}

struct SignerAppsView: View {
	@ObservedObject private var manager = SignerAppsManager.shared
	@State private var lastError = SignerAppsManager.shared.lastLaunchError

	var body: some View {
		Form {
			if let lastError {
				Section(String.localized("Last launch failed")) {
					Text(lastError).font(.footnote).foregroundColor(.red)
					Button(String.localized("Dismiss")) {
						manager.clearLastError()
						self.lastError = nil
					}
				}
			}
			Section {
				if manager.apps.isEmpty {
					Text(String.localized("No apps yet. In your Library, long-press an app and choose \"Run in Signer\"."))
						.foregroundColor(.secondary)
				}
				ForEach(manager.apps) { app in
					HStack {
						VStack(alignment: .leading) {
							Text(app.name)
							Text(app.bundleIdentifier).font(.caption).foregroundColor(.secondary)
						}
						Spacer()
						Button(String.localized("Run")) { manager.launch(app) }
							.buttonStyle(.borderless)
					}
					.swipeActions {
						Button(String.localized("Delete"), role: .destructive) { manager.remove(app) }
					}
				}
			} footer: {
				Text(String.localized("Signer Apps run inside Signer, so only Signer counts toward a free Apple ID's 3 active apps and 10 App IDs a week."))
			}
		}
		.navigationTitle(String.localized("Signer Apps"))
	}
}

struct AcknowledgementsView: View {
	private let items: [(String, String, String)] = [
		("Feather", "GPL-3.0", "Signer is based on Feather by Samara M (khcrysalis / claration) and contributors. Copyright (c) 2024 Samara M. Licensed under GPL-3.0. https://github.com/khcrysalis/Feather"),
		("Impactor (plume_core, omnisette)", "MIT / MPL-2.0", "Apple ID sign-in, anisette and developer-services protocol logic ported from Impactor. https://github.com/claration/impactor"),
		("LiveContainer", "AGPL-3.0", "The idea of running apps inside the host process comes from LiveContainer by Duy Tran (khanhduytran0) and contributors. Signer's host is its own implementation and contains no LiveContainer code. https://github.com/LiveContainer/LiveContainer"),
		("SideStore / AltStore", "AGPL-3.0", "Reference for the Apple ID signing flow (no code copied). https://github.com/SideStore/SideStore"),
		("zsign", "MIT", "Code signing engine. https://github.com/zhlynn/zsign"),
		("OpenSSL", "Apache-2.0", "Used by zsign. https://www.openssl.org")
	]

	var body: some View {
		Form {
			Section {
				Text(String.localized("Signer is free software under the GNU General Public License v3. Full licence texts are in the source repository (LICENSE and docs/licences)."))
					.font(.footnote)
			}
			ForEach(items, id: \.0) { item in
				Section(item.0) {
					LabeledContent(String.localized("Licence"), value: item.1)
					Text(item.2).font(.footnote).foregroundColor(.secondary)
				}
			}
		}
		.navigationTitle(String.localized("Acknowledgements"))
	}
}
