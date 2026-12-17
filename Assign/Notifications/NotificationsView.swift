//
//  NotificationsView.swift
//  Assign (GPL-3.0-or-later)
//

import SwiftUI
import UIKit

struct NotificationsView: View {
	@ObservedObject private var notify = NotificationsManager.shared
	@ObservedObject private var apps = AssignAppsManager.shared
	@State private var code = ""
	@State private var err: String?
	@State private var testMsg: String?

	var body: some View {
		Form {
			Section {
				if notify.isPaired {
					Label(String.localized("Connected to Assign Web"), systemImage: "checkmark.circle.fill")
						.foregroundStyle(.green)
					if let u = notify.ntfyWebURL {
						Button { UIApplication.shared.open(u) } label: {
							Label(String.localized("Subscribe in ntfy"), systemImage: "bell.badge")
						}
					}
					if !notify.topic.isEmpty {
						HStack {
							VStack(alignment: .leading, spacing: 2) {
								Text(String.localized("Your ntfy topic")).font(.caption).foregroundStyle(.secondary)
								Text(notify.topic).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
							}
							Spacer()
							Button(String.localized("Copy Topic")) { UIPasteboard.general.string = notify.topic }
								.buttonStyle(.borderless)
						}
						if let d = notify.ntfyTopicURL {
							Button(String.localized("Try ntfy:// deep link")) { UIApplication.shared.open(d) }
								.font(.footnote)
						}
					}
					Button(String.localized("Send test notification")) {
						testMsg = String.localized("Sending\u{2026}")
						Task { testMsg = await notify.sendServerTest() }
					}
					.disabled(testMsg == String.localized("Sending\u{2026}"))
					if let testMsg { Text(testMsg).font(.footnote).foregroundStyle(.secondary) }
					Button(String.localized("Disconnect"), role: .destructive) { notify.unpair() }
				} else {
					TextField(String.localized("Pairing code"), text: $code)
						.textInputAutocapitalization(.characters)
						.autocorrectionDisabled()
					Button(String.localized("Connect")) { connect() }
						.disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
				}
				if let err { Text(err).foregroundStyle(.red).font(.footnote) }
			} header: {
				Text(String.localized("Assign Web"))
			} footer: {
				Text(String.localized("Only needed for Cloud. Open Assign Web, unlock it and tap \"Show pairing code\" under Connect the Assign app, then type the code here within 10 minutes. Then install the free ntfy app and tap Subscribe in ntfy."))
			}

			Section {
				if apps.apps.isEmpty {
					Text(String.localized("No Run in Assign apps yet. In your Library, long-press an app and choose \"Run in Assign\"."))
						.foregroundStyle(.secondary)
				}
				ForEach(apps.apps) { app in
					VStack(alignment: .leading, spacing: 6) {
						HStack {
						VStack(alignment: .leading) {
							Text(app.name)
							Text(app.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
						}
						Spacer()
						Button {
							if let u = notify.homeScreenURL(id: app.id, name: app.name) { UIApplication.shared.open(u) }
						} label: {
							Image(systemName: "square.and.arrow.up")
						}
						.buttonStyle(.borderless)
						Picker("", selection: Binding(
							get: { app.notify ?? "off" },
							set: { apps.setNotify(app, method: $0) }
						)) {
							Text(String.localized("Normal")).tag("off")
							Text(String.localized("Local")).tag("local")
							Text(String.localized("Cloud")).tag("cloud")
								.disabled(!NotifyMethodExplainer.cloudSupported(bundleID: app.bundleIdentifier))
						}
						.pickerStyle(.menu)
						.labelsHidden()
					}
					NotifyMethodExplainer(method: app.notify ?? "off", bundleID: app.bundleIdentifier)
					if (app.notify ?? "off") == "cloud" { cloudStatus(app.bundleIdentifier) }
					}
				}
			} header: {
				Text(String.localized("Run in Assign apps"))
			} footer: {
				Text(String.localized("Cloud pushes to your lock screen via ntfy even when the app is closed. After you sign in once, Assign Web keeps checking. Apps that only use a live socket (Messenger, WhatsApp, Discord) can't be checked while closed. Local shows on-device notifications while the app runs. A notification tap opens the app via assign://run."))
			}
			Section {
				if notify.signedApps.isEmpty {
					Text(String.localized("No apps yet. Apps you sign with the Local or Cloud card show up here."))
						.foregroundStyle(.secondary)
				}
				ForEach(notify.signedApps) { app in
					VStack(alignment: .leading, spacing: 6) {
						HStack {
						VStack(alignment: .leading) {
							Text(app.name)
							Text(app.bundleId).font(.caption).foregroundStyle(.secondary)
						}
						Spacer()
						// Fixed when the app was signed (Sign screen cards); re-sign to change it.
						AssignBadge(text: app.method == "cloud" ? String.localized("Cloud") : app.method == "local" ? String.localized("Local") : String.localized("Normal"),
									tone: app.method == "cloud" ? .info : app.method == "local" ? .success : .neutral)
					}
					NotifyMethodExplainer(method: app.method, bundleID: app.bundleId)
					if app.method == "cloud" { cloudStatus(app.bundleId) }
					}
				}
			} header: {
				Text(String.localized("Sign & Install apps"))
			} footer: {
				Text(String.localized("How each app notifies is chosen with the Local, Cloud and Normal cards on the Sign screen, because it changes what goes into the app. To change it, sign the app again."))
			}
		}
		.navigationTitle(String.localized("Notifications"))
		.onAppear { notify.requestAuthorization() }
		.task { await notify.refreshChecks() }
	}

	@ViewBuilder
	private func cloudStatus(_ bundleId: String) -> some View {
		let known = notify.checks[bundleId]
		let text = known?.detail.isEmpty == false
			? known!.detail
			: (notify.checksLoaded
				? String.localized("Waiting: open the app and sign in once so Assign Web can start checking.")
				: String.localized("Asking Assign Web…"))
		let quiet = known?.state == "active" || known?.state == "paused"
		Text(text)
			.font(.footnote)
			.foregroundStyle(quiet ? Color.secondary : Color.orange)
			.fixedSize(horizontal: false, vertical: true)
	}

	private func connect() {
		err = nil
		let c = code.trimmingCharacters(in: .whitespaces)
		Task {
			do { try await notify.pair(code: c); code = "" }
			catch { err = error.localizedDescription }
		}
	}
}
