//
//  DirectInstallViews.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Guided setup (Developer Mode → Pair → VPN), the install sheet and the 7-day refresh list.
//

import SwiftUI
import UniformTypeIdentifiers
import NimbleExtensions
import NimbleViews
import IDeviceSwift

// MARK: - Presenter
final class DirectInstallPresenter: ObservableObject {
	static let shared = DirectInstallPresenter()
	@Published var job: DirectInstallJob?
}

struct DirectInstallJob: Identifiable {
	enum Kind { case signed, appleID, refresh(DirectRefreshRecord), refreshAssign, updateAssign(AssignRelease) }
	let id = UUID()
	let kind: Kind
	let app: AppInfoPresentable?
	var title: String
	/// Notification method chosen for a Sign & Install (off/local/cloud).
	var notifyMethod: String = "off"
	/// True when the choice was already made on the Sign screen.
	var choiceLocked: Bool = false
	/// Nil uses the default: on for a free Apple ID, off when re-signing Assign itself.
	var freeAccountCompatibility: Bool? = nil

	var kindIsSelfReplace: Bool {
		switch kind {
		case .refreshAssign, .updateAssign: return true
		default: return false
		}
	}
}

// MARK: - Setup overview (Settings › On-device install)
struct DirectInstallSetupView: View {
	@ObservedObject private var manager = DirectInstallManager.shared
	@ObservedObject private var appleID = AppleIDManager.shared
	@AppStorage(AutoRefreshManager.enabledKey) private var autoRefresh = true
	@State private var guideStart: SetupStep.Item?
	@State private var showTest = false
	private let _ticker = Timer.publish(every: 4, on: .main, in: .common).autoconnect()

	var body: some View {
		let states = SetupStep.states(manager, appleID)
		let doneCount = states.filter { $0 }.count
		Form {
			Section {
				VStack(alignment: .leading, spacing: AssignTheme.Space.m) {
					HStack {
						VStack(alignment: .leading, spacing: AssignTheme.Space.xxs) {
							Text(doneCount == states.count ? String.localized("Ready to install") : String.localized("Setup"))
								.font(AssignFont.title)
							Text(String.localized("%lld of %lld steps done", arguments: doneCount, states.count))
								.font(.subheadline)
								.foregroundStyle(.secondary)
						}
						Spacer()
						AssignBadge(
							text: manager.isReady ? String.localized("Ready") : String.localized("Not ready"),
							tone: manager.isReady ? .success : .warning
						)
					}
					AssignStepProgress(done: states)
					if doneCount < states.count {
						Button(String.localized("Continue setup")) {
							guideStart = SetupStep.Item(step: SetupStep.allCases.first(where: { !states[$0.rawValue] }) ?? .appleID)
						}
						.buttonStyle(AssignPrimaryButtonStyle())
					}
				}
				.padding(.vertical, AssignTheme.Space.xs)

				ForEach(SetupStep.allCases) { step in
					Button {
						guideStart = SetupStep.Item(step: step)
					} label: {
						HStack(spacing: AssignTheme.Space.m) {
							AssignIconTile(systemImage: step.icon, tint: states[step.rawValue] ? AssignTheme.success : AssignTheme.accent, size: 30, filled: states[step.rawValue])
							Text(step.title).foregroundStyle(.primary)
							Spacer()
							AssignBadge(text: states[step.rawValue] ? String.localized("Done") : String.localized("To do"), tone: states[step.rawValue] ? .success : .neutral)
							Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
						}
						.accessibilityElement(children: .combine)
					}
				}
			}

			Section {
				Toggle(isOn: $autoRefresh) {
					Label(String.localized("Refresh automatically"), systemImage: "arrow.triangle.2.circlepath")
				}
				.onChange(of: autoRefresh) { on in
					if on { AutoRefreshManager.shared.scheduleBackground() }
				}
				NavigationLink(destination: ShortcutsGuideView()) {
					Label(String.localized("Turn the VPN on with Shortcuts"), systemImage: "bolt.badge.clock")
				}
			} header: {
				HStack {
					Text(String.localized("Automatic refresh"))
					Spacer()
					AssignInfoButton(
						title: String.localized("Automatic refresh"),
						message: String.localized("When Assign opens and the VPN and pairing are ready, apps with under 2 days left are refreshed without asking, Assign itself last. Each app is tried at most once every 12 hours. If Apple needs a new 2FA code, you get a notification instead.")
					)
					.textCase(nil)
				}
			}

			Section {
				Button {
					manager.redoSetup()
					guideStart = SetupStep.Item(step: .appleID)
				} label: {
					Label(String.localized("Redo install setup"), systemImage: "arrow.counterclockwise")
				}
			} footer: {
				Text(String.localized("Setup is remembered once an install works. Use this if installs stop working and you want to go through the steps again."))
			}

			Section {
				if manager.records.isEmpty {
					Text(String.localized("Apps you install here show up with their days left."))
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
				ForEach(manager.records) { record in
					let days = AssignExpiry.daysLeft(record.expiresAt)
					HStack(spacing: AssignTheme.Space.m) {
						VStack(alignment: .leading, spacing: AssignTheme.Space.xs) {
							Text(record.name).font(AssignFont.rowTitle).lineLimit(1)
							AssignBadge(text: AssignExpiry.label(days: days, revoked: false), tone: AssignExpiry.tone(days: days, revoked: false))
						}
						Spacer()
						Button(String.localized("Refresh")) {
							DirectInstallPresenter.shared.job = DirectInstallJob(kind: .refresh(record), app: nil, title: record.name)
						}
						.buttonStyle(AssignPillButtonStyle(prominent: false))
					}
					.swipeActions {
						Button(String.localized("Stop tracking"), role: .destructive) { manager.forget(record) }
					}
				}
				if !manager.records.contains(where: { $0.isAssign }) {
					Button {
						DirectInstallPresenter.shared.job = DirectInstallJob(kind: .refreshAssign, app: nil, title: "Assign")
					} label: {
						Label(String.localized("Refresh Assign itself"), systemImage: "arrow.clockwise")
					}
				}
			} header: {
				Text(String.localized("Apps to refresh"))
			} footer: {
				Text(String.localized("Free Apple ID apps last 7 days. Refresh keeps the app's data."))
			}

			Section {
				DisclosureGroup(isExpanded: $showTest) {
					ConnectionTestView()
				} label: {
					Label(String.localized("Test connection"), systemImage: "stethoscope")
				}
			} header: {
				Text(String.localized("Troubleshooting"))
			}
		}
		.assignTabBarClearance()
		.navigationTitle(String.localized("On-device install"))
		.sheet(item: $guideStart) { item in
			SetupGuideView(start: item.step)
		}
		.onAppear { manager.refreshVPN() }
		.onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
			manager.refreshVPN()
		}
		.onReceive(_ticker) { _ in
			if !manager.vpn.isReady { manager.refreshVPN() }
		}
	}
}

// MARK: - Install sheet (focused progress)
struct DirectInstallSheet: View {
	@Environment(\.dismiss) private var dismiss
	@ObservedObject private var manager = DirectInstallManager.shared
	@ObservedObject private var appleID = AppleIDManager.shared
	@StateObject private var viewModel = InstallerStatusViewModel(isIdevice: true)
	let job: DirectInstallJob
	@State private var notifyMethod = "off"
	@State private var errorText: String?
	@State private var started = false
	@State private var finished = false
	@State private var guideStart: SetupStep.Item?
	@State private var removedNote: AssignCompat.Report?

	private var _working: Bool { started && !finished && errorText == nil }

	var body: some View {
		NavigationView {
			VStack(spacing: 0) {
				ScrollView {
					VStack(spacing: AssignTheme.Space.xl) {
						_header()
						if case .appleID = job.kind, !started, !job.choiceLocked { _notifyRow() }
						if !manager.isReady && !started {
							_setupCard()
						}
						if job.kindIsSelfReplace, !finished {
							Label(String.localized("Assign closes when the install finishes. Open it again afterwards."), systemImage: "info.circle")
								.font(.footnote).foregroundStyle(.secondary)
								.frame(maxWidth: .infinity, alignment: .leading)
						}
						if started && errorText == nil {
							_progress()
						}
						if finished, let removedNote, !removedNote.names.isEmpty {
							_removedCard(removedNote)
						}
						if let errorText {
							AssignIssueCard(issue: AssignIssue(raw: errorText)) {
								switch AssignIssue(raw: errorText).fix {
								case .setup:
									// Only the step that's actually missing, not the whole flow.
									let live = SetupStep.states(manager, appleID)
									guideStart = SetupStep.Item(step: SetupStep.allCases.first(where: { !live[$0.rawValue] }) ?? .pair)
								case .appleID: guideStart = SetupStep.Item(step: .appleID)
								case .retry, .resign: _start()
								case .resignAssign, .none: break
								}
							}
							.transition(.opacity.combined(with: .move(edge: .bottom)))
						}
					}
					.padding(AssignTheme.Space.xl)
					.animation(AssignTheme.spring, value: errorText)
					.animation(AssignTheme.spring, value: finished)
				}
				_bottomBar()
			}
			.background(AssignTheme.background.ignoresSafeArea())
			.navigationTitle(String.localized("Install on this iPhone"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) { Button(String.localized("Close")) { dismiss() } }
			}
			.onAppear {
				if job.choiceLocked {
					notifyMethod = job.notifyMethod
				} else if case .appleID = job.kind {
					// Started outside the Sign screen, so it keeps the usual extension stripping.
					NormalSignPlan.shared.clear(bundleId: job.app?.identifier)
				}
			}
			.sheet(item: $guideStart, onDismiss: { manager.refreshVPN() }) { item in
				SetupGuideView(start: item.step)
			}
			.onAppear { manager.refreshVPN() }
		}
	}

	@ViewBuilder private func _notifyRow() -> some View {
		VStack(alignment: .leading, spacing: AssignTheme.Space.xs) {
			Picker(selection: $notifyMethod) {
				Text(String.localized("Normal")).tag("off")
				Text(String.localized("Local")).tag("local")
				Text(String.localized("Cloud")).tag("cloud")
					.disabled(!NotifyMethodExplainer.cloudSupported(bundleID: job.app?.identifier))
			} label: {
				Label(String.localized("Notifications"), systemImage: "bell.badge")
			}
			.pickerStyle(.menu)
			NotifyMethodExplainer(method: notifyMethod, bundleID: job.app?.identifier)
		}
		.padding(AssignTheme.Space.l)
		.frame(maxWidth: .infinity, alignment: .leading)
		.assignCardBackground()
		.onAppear {
			if !job.choiceLocked { notifyMethod = NotificationsManager.defaultMethod(bundleId: job.app?.identifier) }
		}
	}

	@ViewBuilder private func _header() -> some View {
		VStack(spacing: AssignTheme.Space.m) {
			ZStack(alignment: .bottomTrailing) {
				if let app = job.app {
					FRAppIconView(app: app, size: 76)
				} else {
					AssignIconTile(systemImage: "arrow.clockwise", size: 76, filled: false)
				}
				if finished {
					Image(systemName: "checkmark.circle.fill")
						.font(.system(size: 28))
						.symbolRenderingMode(.palette)
						.foregroundStyle(.white, AssignTheme.success)
						.offset(x: 8, y: 8)
						.transition(.scale.combined(with: .opacity))
				}
			}
			.accessibilityHidden(true)
			Text(job.title).font(AssignFont.title).multilineTextAlignment(.center)
			AssignBadge(text: _phaseLabel, tone: finished ? .success : (errorText != nil ? .danger : (_working ? .accent : .neutral)))
		}
		.frame(maxWidth: .infinity)
	}

	private var _phaseLabel: String {
		if finished { return .localized("Installed") }
		if errorText != nil { return .localized("Didn't finish") }
		if !started { return manager.isReady ? String.localized("Ready") : String.localized("Setup needed") }
		if viewModel.installProgress > 0 { return .localized("Installing") }
		if viewModel.uploadProgress > 0 { return .localized("Uploading") }
		return .localized("Preparing")
	}

	@ViewBuilder private func _setupCard() -> some View {
		let states = SetupStep.states(manager, appleID)
		VStack(alignment: .leading, spacing: AssignTheme.Space.m) {
			Text(String.localized("Finish setup to install")).font(AssignFont.label)
			AssignStepProgress(done: states)
			ForEach(SetupStep.allCases.filter { !states[$0.rawValue] }) { step in
				Label(step.title, systemImage: step.icon).font(.subheadline).foregroundStyle(.secondary)
			}
		}
		.padding(AssignTheme.Space.l)
		.frame(maxWidth: .infinity, alignment: .leading)
		.assignCardBackground()
	}

	@ViewBuilder private func _progress() -> some View {
		VStack(alignment: .leading, spacing: AssignTheme.Space.l) {
			_phaseRow(String.localized("Prepare"), value: viewModel.uploadProgress > 0 || finished ? 1 : nil)
			_phaseRow(String.localized("Upload"), value: finished ? 1 : viewModel.uploadProgress)
			_phaseRow(String.localized("Install"), value: finished ? 1 : viewModel.installProgress)
			if !finished, let status = appleID.status ?? manager.refreshStatus {
				Text(status).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
			}
		}
		.padding(AssignTheme.Space.l)
		.assignCardBackground()
	}

	private func _phaseRow(_ title: String, value: Double?) -> some View {
		let complete = (value ?? 0) >= 1
		return VStack(alignment: .leading, spacing: AssignTheme.Space.xs) {
			HStack {
				Image(systemName: complete ? "checkmark.circle.fill" : "circle.dotted")
					.foregroundStyle(complete ? AssignTheme.success : Color.secondary)
				Text(title).font(.subheadline.weight(.semibold))
				Spacer()
				if let value, !complete, value > 0 {
					Text(verbatim: "\(Int(value * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
				}
			}
			if let value, !complete {
				ProgressView(value: value).tint(AssignTheme.accent)
			} else if value == nil {
				ProgressView(value: 0).tint(AssignTheme.accent).opacity(0.4)
			}
		}
		.accessibilityElement(children: .combine)
	}

	@ViewBuilder private func _removedCard(_ report: AssignCompat.Report) -> some View {
		VStack(alignment: .leading, spacing: AssignTheme.Space.s) {
			Text(String.localized("Removed for this account")).font(AssignFont.label)
			Text(report.names.joined(separator: ", "))
				.font(.subheadline)
			Text(report.message)
				.font(.footnote)
				.foregroundStyle(.secondary)
		}
		.padding(AssignTheme.Space.l)
		.frame(maxWidth: .infinity, alignment: .leading)
		.assignCardBackground()
	}

	@ViewBuilder private func _bottomBar() -> some View {
		VStack {
			if finished {
				if let id = job.app?.identifier {
					Button(String.localized("Open App")) { UIApplication.openApp(with: id) }
						.buttonStyle(AssignPrimaryButtonStyle())
				} else {
					Button(String.localized("Done")) { dismiss() }
						.buttonStyle(AssignPrimaryButtonStyle())
				}
			} else if !manager.isReady && !started {
				Button(String.localized("Set up")) {
					let states = SetupStep.states(manager, appleID)
					guideStart = SetupStep.Item(step: SetupStep.allCases.first(where: { !states[$0.rawValue] }) ?? .pair)
				}
				.buttonStyle(AssignPrimaryButtonStyle())
			} else {
				Button {
					_start()
				} label: {
					HStack(spacing: AssignTheme.Space.s) {
						if _working { ProgressView().tint(.white) }
						Text(_working ? String.localized("Installing…") : (errorText != nil ? String.localized("Try again") : String.localized("Install")))
					}
				}
				.buttonStyle(AssignPrimaryButtonStyle())
				.disabled(_working || !manager.hasPairing)
			}
		}
		.padding(.horizontal, AssignTheme.Space.xl)
		.padding(.vertical, AssignTheme.Space.m)
		.background(.bar)
	}

	private func _start() {
		AssignHaptics.tap()
		started = true
		finished = false
		errorText = nil
		removedNote = nil
		AssignCompat.latest = nil
		viewModel.uploadProgress = 0
		viewModel.installProgress = 0
		Task { @MainActor in
			do {
				switch job.kind {
				case .signed:
					guard let app = job.app else { return }
					// 2.13.26: an app signed with a developer/enterprise certificate may need verification on first
					// launch. Open this iPhone's short Shield window first. Never blocks the install.
					if CertificateInstallRoute.usesServerInstall(for: app) {
						await ShieldPhone.allowForCertificateInstall()
					}
					try await manager.install(app, viewModel: viewModel)
				case .appleID:
					guard let app = job.app else { return }
					try await manager.signWithAppleIDAndInstall(app, viewModel: viewModel, notifyMethod: notifyMethod, freeAccountCompatibility: job.freeAccountCompatibility)
				case .refresh(let record):
					try await manager.refresh(record, viewModel: viewModel)
				case .refreshAssign:
					try await manager.refreshAssign(viewModel: viewModel)
				case .updateAssign(let release):
					try await manager.updateAssign(release, viewModel: viewModel)
				}
				finished = true
				removedNote = AssignCompat.latest
				AssignHaptics.success()
			} catch {
				appleID.status = nil
				errorText = InstallFailureText.display(localized: (error as? LocalizedError)?.errorDescription, fallback: String(describing: error))
				manager.noteInstallFailure(errorText ?? "")
			}
		}
	}
}
