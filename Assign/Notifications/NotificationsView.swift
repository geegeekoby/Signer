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
				Text(String.localized("Open Assign Web on this iPhone, unlock it, open the Notifications card and tap \"Show pairing code\", then enter it here. Install the free ntfy app, then tap Copy Topic, open ntfy, tap + and paste the topic to subscribe."))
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
							Text(String.localized("Off")).tag("off")
							Text(String.localized("Local")).tag("local")
							Text(String.localized("Cloud")).tag("cloud")
								.disabled(!NotifyMethodExplainer.cloudSupported(bundleID: app.bundleIdentifier))
						}
						.pickerStyle(.menu)
						.labelsHidden()
					}
					NotifyMethodExplainer(method: app.notify ?? "off", bundleID: app.bundleIdentifier)
					}
				}
			} header: {
				Text(String.localized("Run in Assign apps"))
			} footer: {
				Text(String.localized("Cloud pushes to your lock screen via ntfy even when the app is closed (Instagram first). Local shows on-device notifications while the app runs. A notification tap opens the app via assign://run."))
			}
			Section {
				if notify.signedApps.isEmpty {
					Text(String.localized("No Sign & Install apps registered yet. Pick Local or Cloud under Notifications on the Sign screen."))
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
						Picker("", selection: Binding(
							get: { app.method },
							set: { notify.setSignedMethod(app, method: $0) }
						)) {
							Text(String.localized("Off")).tag("off")
							Text(String.localized("Local")).tag("local")
							Text(String.localized("Cloud")).tag("cloud")
								.disabled(!NotifyMethodExplainer.cloudSupported(bundleID: app.bundleId))
						}
						.pickerStyle(.menu)
						.labelsHidden()
					}
					NotifyMethodExplainer(method: app.method, bundleID: app.bundleId)
					}
				}
			} header: {
				Text(String.localized("Sign & Install apps"))
			} footer: {
				Text(String.localized("Apps you signed & installed with Assign and gave Local or Cloud notifications. Changing Cloud here updates Assign Web, but the notifier inside an installed app is only added when you sign & install it again with Cloud."))
			}
		}
		.navigationTitle(String.localized("Notifications"))
		.onAppear { notify.requestAuthorization() }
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
