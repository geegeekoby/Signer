//
//  SignChoiceCards.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

import SwiftUI

/// Three stacked cards on the Sign screen: Local, Cloud, Normal. Only one can be ticked.
struct SignChoiceCards: View {
	let bundleID: String?
	@Binding var choice: String?
	let extensions: [AppExtensionItem]
	@Binding var extensionsOff: Set<String>
	@ObservedObject private var notify = NotificationsManager.shared

	private var cloudSupported: Bool { NotifyMethodExplainer.cloudSupported(bundleID: bundleID) }
	private var accountCheck: Bool { NotifyMethodExplainer.accountCheckSupported(bundleID: bundleID) }
	private var cloudBlocked: String? { NotifyMethodExplainer.cloudBlockReason(bundleID: bundleID) }
	private var keptCount: Int { extensions.filter { !extensionsOff.contains($0.relativePath) }.count }
	/// App IDs the ticked card would use at most (an App ID Apple already has for this app isn't counted again).
	private var neededAppIDs: Int? {
		switch choice {
		case "local", "cloud": return 1
		case "normal": return 1 + keptCount
		default: return nil
		}
	}

	var body: some View {
		VStack(spacing: AssignTheme.Space.s) {
			_card(
				id: "local",
				title: String.localized("Local"),
				pros: [String.localized("Uses 1 App ID"), String.localized("No server and no ntfy needed"), String.localized("Alerts show instantly")],
				cons: [String.localized("Extensions are removed"), String.localized("Alerts only while the app is open or just closed")]
			)
			_card(
				id: "cloud",
				title: String.localized("Cloud"),
				pros: accountCheck
					? [String.localized("Uses 1 App ID"), String.localized("Alerts even when the app is closed or your phone is locked")]
					: [String.localized("Uses 1 App ID"), String.localized("Alerts the app posts are delivered through ntfy")],
				cons: accountCheck
					? [String.localized("Extensions are removed"), String.localized("Needs Assign paired with Assign Web and ntfy installed"), String.localized("Alerts can take up to about a minute"), String.localized("The small icon on each alert is ntfy's")]
					: [String.localized("Extensions are removed"), String.localized("Needs Assign paired with Assign Web and ntfy installed"), String.localized("Assign Web can't check this app's account while it's closed"), String.localized("In-app banners that never become notifications aren't sent"), String.localized("The small icon on each alert is ntfy's")],
				disabled: !cloudSupported,
				note: cloudBlocked.map { String.localized($0) } ?? (notify.isPaired ? nil : String.localized("Pair in Settings › Notifications first"))
			)
			_card(
				id: "normal",
				title: String.localized("Normal"),
				pros: [String.localized("Share sheet, widgets and other extensions kept"), String.localized("No Assign notifications")],
				cons: [String.localized("Uses an extra App ID per extension, against the free 10-per-week limit and the 3-app limit"), String.localized("No push notifications on a free Apple ID")]
			)
			AppIDQuotaLine(needed: neededAppIDs)
				.padding(.horizontal, AssignTheme.Space.xs)
		}
	}

	@ViewBuilder
	private func _card(id: String, title: String, pros: [String], cons: [String], disabled: Bool = false, note: String? = nil) -> some View {
		let ticked = choice == id
		VStack(alignment: .leading, spacing: AssignTheme.Space.s) {
			Button {
				guard !disabled else { return }
				AssignHaptics.selection()
				withAnimation(AssignTheme.spring) { choice = ticked ? nil : id }
			} label: {
				HStack(alignment: .top, spacing: AssignTheme.Space.m) {
					Image(systemName: ticked ? "checkmark.square.fill" : "square")
						.font(.title3)
						.foregroundStyle(ticked ? Color.accentColor : Color.secondary)
					VStack(alignment: .leading, spacing: AssignTheme.Space.xs) {
						Text(title).font(AssignFont.rowTitle).foregroundStyle(.primary)
						ForEach(pros, id: \.self) { _line($0, icon: "checkmark", color: .green) }
						ForEach(cons, id: \.self) { _line($0, icon: "xmark", color: .secondary) }
						if let note {
							Text(note).font(.footnote).foregroundStyle(disabled ? Color.secondary : Color.orange)
						}
					}
					Spacer(minLength: 0)
				}
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.disabled(disabled)
			.opacity(disabled ? 0.55 : 1)

			if id == "normal" && ticked {
				Divider()
				if extensions.isEmpty {
					Text(String.localized("This app has no extensions"))
						.font(.footnote).foregroundStyle(.secondary)
				} else {
					ForEach(extensions) { item in
						Toggle(isOn: Binding(
							get: { !extensionsOff.contains(item.relativePath) },
							set: { on in
								if on { extensionsOff.remove(item.relativePath) } else { extensionsOff.insert(item.relativePath) }
								SignChoiceStore.rememberExtensionsOff(bundleId: bundleID, off: extensionsOff)
							}
						)) {
							VStack(alignment: .leading, spacing: 2) {
								Text(item.name).font(.subheadline)
								Text(item.relativePath).font(.caption2).foregroundStyle(.secondary)
							}
						}
					}
				}
				Text(keptCount == 0 ? String.localized("Uses 1 App ID") : String.localized("Uses 1 + %lld App IDs", arguments: keptCount))
					.font(.footnote.weight(.semibold))
			}
		}
		.padding(AssignTheme.Space.m)
		.frame(maxWidth: .infinity, alignment: .leading)
		.assignCardBackground()
		.overlay(
			RoundedRectangle(cornerRadius: AssignTheme.Radius.card, style: .continuous)
				.strokeBorder(ticked ? Color.accentColor : Color.clear, lineWidth: 1.5)
		)
	}

	private func _line(_ text: String, icon: String, color: Color) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 6) {
			Image(systemName: icon).font(.caption2.weight(.bold)).foregroundStyle(color).frame(width: 12)
			Text(text).font(.footnote).foregroundStyle(.secondary)
				.fixedSize(horizontal: false, vertical: true)
		}
	}
}
