//
//  InstallPreview.swift
//  Assign
//
//  Created by samara on 22.04.2025.
//

import SwiftUI
import NimbleViews
import IDeviceSwift
import OSLog

// MARK: - View
struct InstallPreviewView: View {
	@Environment(\.dismiss) var dismiss

	@AppStorage("Assign.useShareSheetForArchiving") private var _useShareSheet: Bool = false
	@AppStorage("Assign.installationMethod") private var _installationMethod: Int = 1
	@AppStorage("Assign.serverMethod") private var _serverMethod: Int = 0
	@State private var _isWebviewPresenting = false
	@State private var progressTask: Task<Void, Never>?
	@State private var _errorText: String?
	@State private var _showSetup = false
	@State private var _awaitingNotifyChoice = false
	@State private var _notifyConfirmed = false
	@State private var _notifyMethod = "off"

	@ViewBuilder private func _notifyChoice() -> some View {
		VStack(alignment: .leading, spacing: AssignTheme.Space.s) {
			Text(String.localized("Notifications")).font(AssignFont.label)
			Picker(String.localized("Notifications"), selection: $_notifyMethod) {
				Text(String.localized("Off")).tag("off")
				Text(String.localized("Local")).tag("local")
				Text(String.localized("Cloud")).tag("cloud")
			}
			.pickerStyle(.segmented)
			if _notifyMethod == "cloud" && !NotificationsManager.shared.isPaired {
				Text(String.localized("Assign isn't connected to Assign Web yet. Pair it in Settings › Notifications."))
					.font(.footnote).foregroundStyle(.secondary)
			} else if _notifyMethod == "cloud" {
				Text(String.localized("Cloud works if this app was signed with Cloud (it contains Assign's notifier). Assign remembers this choice for next time."))
					.font(.footnote).foregroundStyle(.secondary)
			}
			Button(String.localized("Continue")) {
				AssignHaptics.tap()
				_awaitingNotifyChoice = false
				_notifyConfirmed = true
				NotificationsManager.rememberChoice(bundleId: app.identifier, method: _notifyMethod)
				_applyNotifyChoice()
				_install()
			}
			.buttonStyle(AssignPrimaryButtonStyle())
		}
		.padding(AssignTheme.Space.m)
		.assignCardBackground()
	}

	private func _applyNotifyChoice() {
		guard _notifyMethod != "off", let bid = app.identifier else { return }
		NotificationsManager.shared.recordSigned(bundleId: bid, name: app.name ?? bid, method: _notifyMethod)
	}
	
	var app: AppInfoPresentable
	@StateObject var viewModel: InstallerStatusViewModel
	@StateObject var installer: ServerInstaller
	
	@State var isSharing: Bool
	
	init(app: AppInfoPresentable, isSharing: Bool = false) {
		self.app = app
		self.isSharing = isSharing
		let viewModel = InstallerStatusViewModel(isIdevice: UserDefaults.standard.integer(forKey: "Assign.installationMethod") == 1)
		self._viewModel = StateObject(wrappedValue: viewModel)
		self._installer = StateObject(wrappedValue: try! ServerInstaller(app: app, viewModel: viewModel))
	}
	
	// MARK: Body
	var body: some View {
		VStack(alignment: .leading, spacing: AssignTheme.Space.l) {
			if _awaitingNotifyChoice { _notifyChoice() }
			HStack(spacing: AssignTheme.Space.m) {
				InstallProgressView(app: app, viewModel: viewModel)
					.frame(width: 60, height: 60)
				VStack(alignment: .leading, spacing: AssignTheme.Space.xs) {
					Text(app.name ?? .localized("Unknown"))
						.font(AssignFont.rowTitle)
						.lineLimit(1)
					_status()
				}
				Spacer(minLength: 0)
			}
			if let _errorText {
				ScrollView {
					AssignIssueCard(issue: AssignIssue(raw: _errorText)) {
						if [.retry, .resign].contains(AssignIssue(raw: _errorText).fix) {
							HeartbeatManager.shared.start(true)
							dismiss()
						} else {
							_showSetup = true
						}
					}
				}
			} else {
				_button()
			}
		}
		.padding(AssignTheme.Space.xl)
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
		.background(AssignTheme.surface.ignoresSafeArea())
		.onChange(of: viewModel.isCompleted) { done in
			if done { AssignHaptics.success() }
		}
		.sheet(isPresented: $_showSetup) {
			SetupGuideView()
		}
		.sheet(isPresented: $_isWebviewPresenting) {
			SafariRepresentableView(url: installer.pageEndpoint).ignoresSafeArea()
		}
		.onReceive(viewModel.$status) { newStatus in
			if _installationMethod == 0 {
				if case .ready = newStatus {
					if _serverMethod == 0 {
						UIApplication.shared.open(URL(string: installer.iTunesLink)!)
					} else if _serverMethod == 1 {
						_isWebviewPresenting = true
					}
				}
				
				if case .sendingPayload = newStatus, _serverMethod == 1 {
					_isWebviewPresenting = false
				}
				
				if case .installing = newStatus {
					if progressTask == nil {
						progressTask = startInstallProgressPolling(
							bundleID: app.identifier!,
							viewModel: viewModel
						)
					}
				}
				
				switch newStatus {
				case .completed, .broken(_):
					progressTask?.cancel()
					progressTask = nil
					#if !targetEnvironment(macCatalyst)
					BackgroundAudioManager.shared.stop()
					#endif
				default:
					break
				}
			}
		}
		.onAppear {
			guard !isSharing else { _install(); return }
			if let last = NotificationsManager.lastChoice(bundleId: app.identifier) {
				_notifyMethod = last
				_notifyConfirmed = true
				_applyNotifyChoice()
				_install()
			} else {
				_notifyMethod = NotificationsManager.defaultMethod(bundleId: app.identifier)
				_awaitingNotifyChoice = true
			}
		}
		
		#if !targetEnvironment(macCatalyst)
		.onAppear {
			BackgroundAudioManager.shared.start()
		}
		#endif
		
		.onDisappear {
			if _errorText != nil { HeartbeatManager.shared.start(true) }
			progressTask?.cancel()
			progressTask = nil
			
			#if !targetEnvironment(macCatalyst)
			BackgroundAudioManager.shared.stop()
			#endif
		}
	}
	
	static let sheetHeight: CGFloat = 230

	private var _tone: AssignTone {
		switch viewModel.status {
		case .completed: return .success
		case .broken: return .danger
		case .ready: return .info
		default: return .accent
		}
	}

	private var _isWorking: Bool {
		switch viewModel.status {
		case .completed, .broken: return false
		default: return true
		}
	}

	@ViewBuilder
	private func _status() -> some View {
		HStack(spacing: AssignTheme.Space.s) {
			AssignBadge(text: isSharing && _isWorking ? String.localized("Preparing") : viewModel.statusLabel, systemImage: viewModel.statusImage, tone: _tone)
			if _isWorking {
				Text(verbatim: "\(Int(viewModel.overallProgress * 100))%")
					.font(.caption.monospacedDigit())
					.foregroundStyle(.secondary)
			}
		}
		.animation(AssignTheme.spring, value: viewModel.statusImage)
		.accessibilityElement(children: .combine)
		.accessibilityLabel(Text(String.localized("Status: %@", arguments: viewModel.statusLabel)))
	}
	
	@ViewBuilder
	private func _button() -> some View {
		ZStack {
			if viewModel.isCompleted && !isSharing {
				Button {
					AssignHaptics.tap()
					UIApplication.openApp(with: app.identifier ?? "")
				} label: {
					Label(String.localized("Open"), systemImage: "arrow.up.forward.app")
				}
				.buttonStyle(AssignPrimaryButtonStyle())
				.transition(.move(edge: .bottom).combined(with: .opacity))
			} else {
				VStack(alignment: .leading, spacing: AssignTheme.Space.s) {
					ProgressView(value: viewModel.overallProgress)
						.tint(AssignTheme.accent)
					Text(isSharing ? String.localized("Packaging the app for export.") : String.localized("Keep Assign open until the install finishes."))
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
				.transition(.opacity)
			}
		}
		.animation(AssignTheme.spring, value: viewModel.isCompleted)
	}
	
	private func _install() {
		guard isSharing || app.identifier != Bundle.main.bundleIdentifier! || _installationMethod == 1 else {
			UIAlertController.showAlertWithOk(
				title: .localized("Install"),
				message: .localized("You cannot update ‘%@‘ with itself, please use an alternative tool to update it.", arguments: Bundle.main.name)
			)
			return
		}
				
		Task.detached {
			do {
				let handler = await ArchiveHandler(app: app, viewModel: viewModel)
				try await handler.move()
				
				let packageUrl = try await handler.archive()
				
				if await !isSharing {
					if await _installationMethod == 0 {
						await MainActor.run {
							installer.packageUrl = packageUrl
							viewModel.status = .ready
							// iOS 27 silently ignores itms-services installs of free Apple ID apps. Don't hang at Ready.
							DispatchQueue.main.asyncAfter(deadline: .now() + 45) {
								if case .ready = viewModel.status {
									UIAlertController.showAlertWithOk(
										title: .localized("Install"),
										message: .localized("iOS didn't start the install. Server installs don't work on iOS 27 for apps signed with a free Apple ID. Switch to idevice in Settings › Installation, then try again.")
									)
								}
							}
						}
						
						if case .installing = await viewModel.status {
							let task = await startInstallProgressPolling(
								bundleID: app.identifier!,
								viewModel: viewModel
							)

							await MainActor.run {
								progressTask = task
							}
						}
					} else if await _installationMethod == 1 {
						let handler = await InstallationProxy(viewModel: viewModel)
						try await handler.install(at: packageUrl, suspend: app.identifier == Bundle.main.bundleIdentifier!)
					}
				} else {
					let package = try await handler.moveToArchive(packageUrl, shouldOpen: !_useShareSheet)
					
					if await !_useShareSheet {
						await MainActor.run {
							dismiss()
						}
					} else {
						if let package {
							await MainActor.run {
								dismiss()
								UIActivityViewController.show(activityItems: [package])
							}
						}
					}
				}
			} catch {
				await progressTask?.cancel()
				
				await MainActor.run {
					_errorText = String(describing: error)
				}
			}
		}
	}
	
	private func startInstallProgressPolling(
		bundleID: String,
		viewModel: InstallerStatusViewModel
	) -> Task<Void, Never> {

		Task.detached(priority: .background) {
			var hasStarted = false

			while !Task.isCancelled {
				let rawProgress = await UIApplication.installProgress(for: bundleID) ?? 0.0

				if rawProgress > 0 {
					hasStarted = true
				}

				let progress = await hasStarted
					? _normalizeInstallProgress(rawProgress)
					: 0.0

				Logger.misc.info("Install progress for \(bundleID): \(progress)")

				await MainActor.run {
					viewModel.installProgress = progress
				}

				if hasStarted && rawProgress == 0 {
					await MainActor.run {
						viewModel.installProgress = 1.0
						viewModel.status = .completed(.success(()))
					}
					break
				}

				try? await Task.sleep(nanoseconds: 1_000_000) // 1 ms
			}
		}
	}

	private func _normalizeInstallProgress(_ rawProgress: Double) -> Double {
		min(1.0, max(0.0, (rawProgress - 0.6) / 0.3))
	}
}
