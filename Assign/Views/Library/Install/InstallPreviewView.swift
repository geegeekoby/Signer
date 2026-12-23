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
import Network

/// Remembers, for one install sheet, whether the install was started, whether the iOS install link was opened,
/// and whether iOS asked the local server for the manifest or the app.
final class InstallRunState {
	var started = false
	var linkOpened = false
	var iosRequested = false
	// 2.13.29: whether the iPhone is on mobile data (without Wi-Fi). On mobile data iOS asks
	// "Download ... Using Mobile Data?" after Install and waits for Download before fetching the app.
	var onCellular = false
	var pathMonitor: NWPathMonitor?
	var startChecks = 0
}

/// 2.13.32: the running install of one install sheet, kept outside the view.
///
/// A system prompt on top of Assign (the iOS install question, and on mobile data the "Download using mobile
/// data?" question) can make SwiftUI build the sheet's content again with fresh @State / @StateObject values.
/// Before, that built a new view model and a new local server on a new port, packaged again, and opened the
/// itms-services link again, so iOS asked Install (and Download over mobile data) a second time, while the
/// first server, the one iOS was fetching from, shut down. Now a rebuilt sheet gets the same install back.

final class InstallSheetSession {
	let viewModel: InstallerStatusViewModel
	let installer: ServerInstaller
	let run = InstallRunState()
	let certificateServerInstall: Bool
	let certificateServerMethod: Int

	private static var current: (key: String, session: InstallSheetSession)?

	private init(viewModel: InstallerStatusViewModel, installer: ServerInstaller, certificate: Bool, serverMethod: Int) {
		self.viewModel = viewModel
		self.installer = installer
		self.certificateServerInstall = certificate
		self.certificateServerMethod = serverMethod
	}

	static func key(for app: AppInfoPresentable, isSharing: Bool) -> String {
		(app.uuid ?? app.identifier ?? "") + (isSharing ? "#share" : "#install")
	}

	/// The install already running for this sheet, or a new one.
	static func obtain(app: AppInfoPresentable, isSharing: Bool) -> InstallSheetSession {
		let key = key(for: app, isSharing: isSharing)
		if let current, current.key == key {
			return current.session
		}
		let certificate = !isSharing && CertificateInstallRoute.usesServerInstall(for: app)
		let serverMethod = CertificateInstallRoute.serverMethod()
		let idevice = !certificate && UserDefaults.standard.integer(forKey: "Assign.installationMethod") == 1
		let viewModel = InstallerStatusViewModel(isIdevice: idevice)
		let installer = try! ServerInstaller(app: app, viewModel: viewModel, serverMethodOverride: certificate ? serverMethod : nil)
		let session = InstallSheetSession(viewModel: viewModel, installer: installer, certificate: certificate, serverMethod: serverMethod)
		current = (key, session)
		return session
	}

	/// The install sheet was closed (not just rebuilt): the next install starts fresh.
	static func sheetClosed() {
		current = nil
	}
}

// MARK: - View
struct InstallPreviewView: View {
	@Environment(\.dismiss) var dismiss

	@AppStorage("Assign.installationMethod") private var _installationMethod: Int = 1
	@AppStorage("Assign.serverMethod") private var _serverMethod: Int = 0
	@State private var _isWebviewPresenting = false
	@State private var progressTask: Task<Void, Never>?
	@State private var _errorText: String?
	@State private var _showSetup = false
	@State private var _awaitingNotifyChoice = false
	@State private var _notifyConfirmed = false
	@State private var _notifyMethod = "off"
	// 2.13.28: onAppear can run again for the same sheet (for example when Assign comes back after the iOS
	// install prompt is answered quickly). These are kept in a reference so a repeated appearance sees them.
	@State private var _installRun: InstallRunState

	@ViewBuilder private func _notifyChoice() -> some View {
		VStack(alignment: .leading, spacing: AssignTheme.Space.s) {
			Text(String.localized("Notifications")).font(AssignFont.label)
			Picker(String.localized("Notifications"), selection: $_notifyMethod) {
				Text(String.localized("Normal")).tag("off")
				Text(String.localized("Local")).tag("local")
				Text(String.localized("Cloud")).tag("cloud")
					.disabled(!NotifyMethodExplainer.cloudSupported(bundleID: app.identifier))
			}
			.pickerStyle(.segmented)
			NotifyMethodExplainer(method: _notifyMethod, bundleID: app.identifier)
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
	
	/// Apps signed with an imported (developer or enterprise) certificate install through iOS's own
	/// installer and Assign's local server, with no loopback VPN or pairing.
	private let _certificateServerInstall: Bool
	/// Server type used for a certificate install (0 fully local, 1 semi local).
	private let _certificateServerMethod: Int

	init(app: AppInfoPresentable, isSharing: Bool = false) {
		self.app = app
		self.isSharing = isSharing
		// 2.13.32: reuse the install if SwiftUI builds this sheet's content again (see InstallSheetSession).
		let session = InstallSheetSession.obtain(app: app, isSharing: isSharing)
		_certificateServerInstall = session.certificateServerInstall
		_certificateServerMethod = session.certificateServerMethod
		self._viewModel = StateObject(wrappedValue: session.viewModel)
		self._installer = StateObject(wrappedValue: session.installer)
		self.__installRun = State(wrappedValue: session.run)
	}

	/// True when this install goes through the local server (itms-services) rather than idevice.
	private var _serverRoute: Bool { _certificateServerInstall || _installationMethod == 0 }
	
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
			if _serverRoute {
				if case .ready = newStatus {
					// 2.13.28: open the install link once per install. onReceive also gets the current status again
					// if the view subscribes again, and while the status is still Ready that opened the prompt again.
					if !_installRun.linkOpened {
					_installRun.linkOpened = true
					if _certificateServerInstall {
						// Certificate install: open the install link directly. Semi local uses the HTTPS manifest generator.
						let link = _certificateServerMethod == 1 ? installer.iTunesLinkExternal : installer.iTunesLink
						if let url = URL(string: link) { UIApplication.shared.open(url) }
					} else if _serverMethod == 0 {
						UIApplication.shared.open(URL(string: installer.iTunesLink)!)
					} else if _serverMethod == 1 {
						_isWebviewPresenting = true
					}
					}
				}
				
				switch newStatus {
				case .sendingManifest, .sendingPayload, .installing, .completed:
					_installRun.iosRequested = true
				default:
					break
				}

				if case .sendingPayload = newStatus, !_certificateServerInstall, _serverMethod == 1 {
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
			// 2.13.28: start the install only once. A second start packaged again, set Ready again, and opened
			// the iOS install prompt a second time.
			guard !_installRun.started else { return }
			_installRun.started = true
			guard !isSharing else { _install(); return }
			// How the app notifies was picked on the Sign screen (Local / Cloud / Normal cards) when it was
			// signed, so installing it doesn't ask again.
			switch SignChoiceStore.lastChoice(bundleId: app.identifier) {
			case "local": _notifyMethod = "local"
			case "cloud": _notifyMethod = "cloud"
			case "normal": _notifyMethod = "off"
			default: _notifyMethod = NotificationsManager.lastChoice(bundleId: app.identifier) ?? "off"
			}
			_notifyConfirmed = true
			_applyNotifyChoice()
			_install()
		}
		
		#if !targetEnvironment(macCatalyst)
		.onAppear {
			BackgroundAudioManager.shared.start()
		}
		#endif
		.onAppear {
			// 2.13.32: if the sheet's content was built again while iOS was installing, keep following progress.
			if case .installing = viewModel.status, progressTask == nil, let bundleID = app.identifier {
				progressTask = startInstallProgressPolling(bundleID: bundleID, viewModel: viewModel)
			}
		}
		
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
		guard isSharing || app.identifier != Bundle.main.bundleIdentifier! || !_serverRoute else {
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
					// 2.13.26: developer-certificate install with "Shield for this iPhone": let verification through
					// for this iPhone only, briefly, before iOS starts installing. Never blocks the install.
					if await _certificateServerInstall || CertificateInstallRoute.usesServerInstall(for: app) {
						await ShieldPhone.allowForCertificateInstall()
					}
					if await _serverRoute {
						await MainActor.run {
							installer.packageUrl = packageUrl
							viewModel.status = .ready
							// iOS 27 silently ignores itms-services installs of free Apple ID apps. Don't hang at Ready.
							_startNetworkWatch()
							_scheduleInstallStartCheck(after: 45)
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
					// Export IPA: keep a copy in Archives and always offer the share sheet, so the .ipa can be
					// saved to Files, AirDropped or sent somewhere else.
					let package = try await handler.moveToArchive(packageUrl, shouldOpen: false)
					await MainActor.run {
						dismiss()
						if let package {
							DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
								AssignShareSheet.present([package])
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
	
	/// Watches whether the iPhone is using mobile data during this install.
	private func _startNetworkWatch() {
		guard _installRun.pathMonitor == nil else { return }
		let monitor = NWPathMonitor()
		let run = _installRun
		monitor.pathUpdateHandler = { path in
			let cellular = path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi)
			DispatchQueue.main.async { run.onCellular = cellular }
		}
		monitor.start(queue: DispatchQueue.global(qos: .utility))
		_installRun.pathMonitor = monitor
	}

	/// 2.13.29: "iOS didn't start the install" after 45 s at Ready, unless iOS already asked for the manifest
	/// or the app. On mobile data iOS shows "Download ... Using Mobile Data?" after the Install tap and only
	/// fetches the app once Download is tapped, so the status stays Ready while that question is up. On mobile
	/// data keep checking every 15 s, for up to 10 minutes, and never put this alert over that question.
	private func _scheduleInstallStartCheck(after delay: TimeInterval) {
		let run = _installRun
		run.startChecks += 1
		DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
			// 2.13.28: not if iOS already asked for the manifest or the app, even if the status is Ready again.
			guard case .ready = viewModel.status, !run.iosRequested else {
				run.pathMonitor?.cancel()
				return
			}
			let waited = 45 + 15 * Double(run.startChecks - 1)
			if run.onCellular && waited < 600 {
				_scheduleInstallStartCheck(after: 15)
				return
			}
			run.pathMonitor?.cancel()
			UIAlertController.showAlertWithOk(
				title: .localized("Install"),
				message: _certificateServerInstall
					? .localized("iOS didn't start the install. Make sure you tapped Install when iOS asked, and that Assign is allowed to use the local network. You can also use Install on this iPhone from the app's menu, which uses the loopback VPN.")
					: .localized("iOS didn't start the install. Server installs don't work on iOS 27 for apps signed with a free Apple ID. Switch to idevice in Settings › Installation, then try again.")
			)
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
