//
//  AssignActionSheets.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

import SwiftUI
import NimbleExtensions

/// Lets library cells ask LibraryView to show the Apple ID / Run in Assign sheets.
final class AssignActionPresenter: ObservableObject {
	static let shared = AssignActionPresenter()
	@Published var appleIDApp: AnyApp?
	@Published var runApp: AnyApp?
	@Published var signForDeviceApp: AnyApp?
}

struct AppleIDSignSheet: View {
	@Environment(\.dismiss) private var dismiss
	@ObservedObject private var manager = AppleIDManager.shared
	let app: AppInfoPresentable
	@State private var working = false
	@State private var errorText: String?
	@State private var directJob: DirectInstallJob?
	@State private var method = "off"

	var body: some View {
		NavigationView {
			Form {
				Section {
					LabeledContent(String.localized("App"), value: app.name ?? "")
					Picker(String.localized("Notifications"), selection: $method) {
						Text(String.localized("Normal")).tag("off")
						Text(String.localized("Local")).tag("local")
						Text(String.localized("Cloud")).tag("cloud")
							.disabled(!NotifyMethodExplainer.cloudSupported(bundleID: app.identifier))
					}
					NotifyMethodExplainer(method: method, bundleID: app.identifier)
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
						Button {
							directJob = DirectInstallJob(kind: .appleID, app: app, title: app.name ?? "App", notifyMethod: method)
						} label: {
							Label(String.localized("Sign & install on this iPhone"), systemImage: "iphone.and.arrow.forward")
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
			.sheet(item: $directJob, onDismiss: { dismiss() }) { job in
				DirectInstallSheet(job: job)
			}
			.navigationTitle(String.localized("Apple ID Signing"))
			.onAppear { NormalSignPlan.shared.clear(bundleId: app.identifier) }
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
		let chosen = method
		manager.signAndInstall(app, method: chosen) { error in
			working = false
			if let error {
				errorText = error.localizedDescription
			} else {
				if chosen != "off" {
					NotificationsManager.shared.recordSigned(bundleId: app.identifier, name: app.name ?? (app.identifier ?? "App"), method: chosen)
				}
				dismiss()
			}
		}
	}
}

struct RunInAssignSheet: View {
	@Environment(\.dismiss) private var dismiss
	@ObservedObject private var apps = AssignAppsManager.shared
	@ObservedObject private var appleID = AppleIDManager.shared
	let app: AppInfoPresentable
	@State private var working = false
	@State private var errorText: String?
	@State private var directJob: DirectInstallJob?
	@State private var method = "off"

	var body: some View {
		NavigationView {
			Form {
				Section {
					LabeledContent(String.localized("App"), value: app.name ?? "")
					Picker(String.localized("Notifications"), selection: $method) {
						Text(String.localized("Normal")).tag("off")
						Text(String.localized("Local")).tag("local")
						Text(String.localized("Cloud")).tag("cloud")
							.disabled(!NotifyMethodExplainer.cloudSupported(bundleID: app.identifier))
					}
					NotifyMethodExplainer(method: method, bundleID: app.identifier)
				} footer: {
					Text(String.localized("Runs the app inside Assign instead of installing it, so it doesn't use one of your Apple ID's app slots or App IDs. Assign restarts straight into the app. To get back to Assign, swipe it away in the App Switcher and open Assign. Add a Home Screen icon for it from Assign Apps. Some apps (extensions, push, iCloud, app groups) won't fully work."))
				}
				if appleID.signedInAppleID == nil {
					Section {
						NavigationLink(destination: AppleIDView()) {
							Label(String.localized("Sign in with Apple ID"), systemImage: "person.crop.circle")
						}
					} footer: {
						Text(String.localized("Needed so the app can be signed with the same team as Assign. Without it, Assign falls back to ad-hoc signing, which only works on a jailbreak that allows it."))
					}
				}
				Section {
					Button {
						start()
					} label: {
						Label(String.localized("Run in Assign"), systemImage: "play.rectangle")
					}
					.disabled(working)
				}
				if let status = apps.status ?? appleID.status {
					Section { HStack { ProgressView(); Text(status) } }
				}
				if let errorText {
					Section {
						AssignIssueCard(issue: AssignIssue(raw: errorText)) { _fix(errorText) }
							.listRowInsets(EdgeInsets())
							.listRowBackground(Color.clear)
					}
				}
			}
			.sheet(item: $directJob) { job in DirectInstallSheet(job: job) }
			.navigationTitle(String.localized("Run in Assign"))
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(String.localized("Close")) { dismiss() }
				}
			}
		}
	}

	private func _fix(_ raw: String) {
		switch AssignIssue(raw: raw).fix {
		case .resignAssign: directJob = DirectInstallJob(kind: .refreshAssign, app: nil, title: "Assign")
		case .appleID: break
		default: start()
		}
	}

	private func start() {
		working = true
		errorText = nil
		Task { @MainActor in
			do {
				let hosted = try await apps.add(app)
				if method != "off" { apps.setNotify(hosted, method: method) }
				apps.launch(hosted)
			} catch {
				errorText = error.localizedDescription
				if AssignIssue(raw: errorText ?? "").fix == .resignAssign { apps.noteCertificateError() }
				apps.status = nil
			}
			working = false
		}
	}
}

struct AssignAppsView: View {
	@ObservedObject private var manager = AssignAppsManager.shared
	@State private var directJob: DirectInstallJob?
	@State private var showAppleID = false

	var body: some View {
		Form {
			if let status = manager.status {
				Section { HStack { ProgressView(); Text(status) } }
			}
			if let lastError = manager.launchError {
				Section(String.localized("Last launch failed")) {
					AssignIssueCard(issue: AssignIssue(raw: lastError)) {
						switch AssignIssue(raw: lastError).fix {
						case .resignAssign:
							directJob = DirectInstallJob(kind: .refreshAssign, app: nil, title: "Assign")
						case .appleID:
							showAppleID = true
						case .resign:
							manager.retryLastFailed()
						default:
							break
						}
					}
					.listRowInsets(EdgeInsets())
					.listRowBackground(Color.clear)
					Button(String.localized("Dismiss")) {
						manager.clearLastError()
					}
				}
			}
			Section {
				if manager.apps.isEmpty {
					Text(String.localized("No apps yet. In your Library, long-press an app and choose \"Run in Assign\"."))
						.foregroundColor(.secondary)
				}
				ForEach(manager.apps) { app in
					HStack {
						VStack(alignment: .leading) {
							Text(app.name)
							Text(app.bundleIdentifier).font(.caption).foregroundColor(.secondary)
						}
						Spacer()
						Button {
							AssignHomeScreen.add(app)
						} label: {
							Image(systemName: "plus.app")
						}
						.buttonStyle(.borderless)
						.accessibilityLabel(String.localized("Add to Home Screen"))
						Button(String.localized("Run")) { manager.launch(app) }
							.buttonStyle(.borderless)
					}
					.contextMenu {
						Button { manager.launch(app) } label: { Label(String.localized("Run"), systemImage: "play.fill") }
						Button { AssignHomeScreen.add(app) } label: { Label(String.localized("Add to Home Screen"), systemImage: "plus.app") }
						Button { AssignHomeScreen.copyLaunchLink(app) } label: { Label(String.localized("Copy Launch Link"), systemImage: "link") }
						Button(role: .destructive) { manager.remove(app) } label: { Label(String.localized("Delete"), systemImage: "trash") }
					}
					.swipeActions {
						Button(String.localized("Delete"), role: .destructive) { manager.remove(app) }
						Button(String.localized("Home Screen")) { AssignHomeScreen.add(app) }
					}
				}
			} footer: {
				Text(String.localized("Assign Apps run inside Assign, so only Assign counts toward a free Apple ID's 3 active apps and 10 App IDs a week. Tap the + icon to put an app on your Home Screen: allow the download, then install it in Settings > Profile Downloaded. Tapping that icon opens the app inside Assign."))
			}
		}
		.sheet(item: $directJob) { job in DirectInstallSheet(job: job) }
		.background(NavigationLink(destination: AppleIDView(), isActive: $showAppleID) { EmptyView() }.hidden())
		.onAppear {
			// After Re-sign Assign, Assign comes back with a new profile; drop the old certificate error.
			if let e = manager.launchError, AssignIssue(raw: e).fix == .resignAssign {
				if manager.certificateErrorIsStale { manager.clearLastError() }
				else if UserDefaults.standard.stringArray(forKey: "AssignHost.lastErrorHostSerials") == nil { manager.noteCertificateError() }
			}
		}
		.navigationTitle(String.localized("Assign Apps"))
	}
}

struct AcknowledgementsView: View {
	private let items: [(String, String, String)] = [
		("Feather", "GPL-3.0", "Assign is based on Feather by Samara M (khcrysalis / claration) and contributors. Copyright (c) 2024 Samara M. Licensed under GPL-3.0. https://github.com/khcrysalis/Feather"),
		("Impactor (plume_core, omnisette)", "MIT / MPL-2.0", "Apple ID sign-in, anisette and developer-services protocol logic ported from Impactor. https://github.com/claration/impactor"),
		("LiveContainer", "AGPL-3.0", "The idea of running apps inside the host process comes from LiveContainer by Duy Tran (khanhduytran0) and contributors. Assign's host is its own implementation and contains no LiveContainer code. https://github.com/LiveContainer/LiveContainer"),
		("SideStore / AltStore", "AGPL-3.0", "Reference for the Apple ID signing flow (no code copied). https://github.com/SideStore/SideStore"),
		("idevice", "MIT", "On-device install (pairing, RemotePairing tunnel, lockdown, AFC, installation_proxy) uses idevice by Jackson Coxson (jkcoxson) and contributors, built from source. Copyright (c) Jackson Coxson. https://github.com/jkcoxson/idevice"),
		("IDeviceKit", "MIT", "Swift wrapper around idevice by Samara M (khcrysalis), vendored and extended in Assign. Copyright (c) 2025 khcrysalis. https://github.com/khcrysalis/IDeviceKit"),
		("StikDebug, atelier-install, TreeNB", "Reference only", "Their on-device self-pairing and loopback VPN approach informed Assign's design. No code copied."),
		("LocalDevVPN / StosVPN / WireGuard", "Separate apps", "Assign works with these loopback VPN apps; it doesn't include them."),
		("RustCrypto (chacha20poly1305, blake2, hmac) and x25519-dalek", "MIT / Apache-2.0 / BSD-3-Clause", "Crypto for Assign's own WireGuard loopback responder."),
		("boringtun by Cloudflare", "BSD-3-Clause", "Reference WireGuard implementation Assign's responder is tested against."),
		("zsign", "MIT", "Code signing engine. https://github.com/zhlynn/zsign"),
		("OpenSSL", "Apache-2.0", "Used by zsign. https://www.openssl.org")
	]

	var body: some View {
		Form {
			Section {
				Text(String.localized("Assign is free software under the GNU General Public License v3. Full licence texts are in the source repository (LICENSE and docs/licences)."))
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
