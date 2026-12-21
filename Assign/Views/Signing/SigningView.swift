//
//  SigningView.swift
//  Assign
//
//  Created by samara on 14.04.2025.
//

import SwiftUI
import PhotosUI
import NimbleViews
import CoreData

// MARK: - View
struct SigningView: View {
	@Environment(\.dismiss) var dismiss
	@StateObject private var _optionsManager = OptionsManager.shared
	
	@State private var _temporaryOptions: Options
	/// True once the user moves Free account compatibility, so a method change doesn't overwrite it.
	@State private var _compatTouched = false
	@State private var _temporaryCertificate: Int
	@State private var _isAltPickerPresenting = false
	@State private var _isFilePickerPresenting = false
	@State private var _isImagePickerPresenting = false
	@State private var _isSigning = false
	@State private var _selectedPhoto: PhotosPickerItem? = nil
	@State var appIcon: UIImage?
	@ObservedObject private var _appleID = AppleIDManager.shared
	@ObservedObject private var _direct = DirectInstallManager.shared
	@State private var _method: _Method
	@State private var _target: _Target
	@State private var _errorText: String?
	@State private var _isSignForDevicePresenting = false
	@State private var _isAddingCertificate = false
	@State private var _isAppleIDPresenting = false
	/// The install progress sheet is presented from this screen itself. It used to be
	/// handed to a presenter that only the Library tab observes, so from anywhere else
	/// (or while this cover was still animating away) the sheet never appeared.
	@State private var _directJob: DirectInstallJob?
	@ObservedObject private var _notify = NotificationsManager.shared
	/// Local / Cloud / Normal card ticked on the Sign screen (nil = none yet).
	@State private var _signChoice: String? = nil
	@State private var _extensions: [AppExtensionItem] = []
	@State private var _extensionsOff: Set<String> = []
	/// Identifier typed for Apple ID signing. Nil keeps the automatic one (with the .TEAMID fallback).
	@State private var _appleIDCustomIdentifier: String? = nil

	private var _notifyMethod: String {
		switch _signChoice {
		case "local": return "local"
		case "cloud": return "cloud"
		default: return "off"
		}
	}

	private var _needsChoice: Bool { _method == .appleID && _signChoice == nil }

	private func _applySignChoice() {
		guard _method == .appleID, let c = _signChoice else { NormalSignPlan.shared.clear(bundleId: app.identifier); return }
		SignChoiceStore.remember(bundleId: app.identifier, choice: c)
		if c == "normal" {
			let kept = _extensions.filter { !_extensionsOff.contains($0.relativePath) }
			NormalSignPlan.shared.setNormal(bundleId: app.identifier, kept: kept)
			SignChoiceStore.rememberExtensionsOff(bundleId: app.identifier, off: _extensionsOff)
		} else {
			NormalSignPlan.shared.clear(bundleId: app.identifier)
		}
		NotificationsManager.rememberChoice(bundleId: app.identifier, method: _notifyMethod)
	}

	private enum _Method: Hashable { case appleID, certificate }
	private enum _Target: Hashable { case thisDevice, anotherDevice }
	
	// MARK: Fetch
	@FetchRequest(
		entity: CertificatePair.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)],
		animation: .snappy
	) private var certificates: FetchedResults<CertificatePair>
	
	private func _selectedCert() -> CertificatePair? {
		guard certificates.indices.contains(_temporaryCertificate) else { return nil }
		return certificates[_temporaryCertificate]
	}
	
	var app: AppInfoPresentable
	
	var intent: SignIntent?

	init(app: AppInfoPresentable, intent: SignIntent? = nil) {
		self.app = app
		self.intent = intent
		let storedCert = UserDefaults.standard.integer(forKey: "Assign.selectedCert")
		__temporaryCertificate = State(initialValue: storedCert)
		let hasCert = Storage.shared.getAllCertificates().count > 0
		let signedIn = AppleIDManager.shared.signedInAppleID != nil
		let method: _Method = (signedIn || !hasCert || intent == .anotherDevice) ? .appleID : .certificate
		__method = State(initialValue: method)
		__target = State(initialValue: (intent == .anotherDevice || intent == .share) ? .anotherDevice : .thisDevice)
		var options = OptionsManager.shared.options
		options.freeAccountCompatibility = method == .appleID && AppleIDManager.shared.teamIsFree != false
		__temporaryOptions = State(initialValue: options)
		__appleIDCustomIdentifier = State(initialValue: AppleIDManager.identifierOverride(for: app.identifier))
	}

	/// On for a free Apple ID (and when the team isn't known yet). Off for a certificate or a paid team.
	private var _compatDefault: Bool {
		_method == .appleID && _appleID.teamIsFree != false
	}

	private func _applyCompatDefault() {
		guard !_compatTouched else { return }
		_temporaryOptions.freeAccountCompatibility = _compatDefault
	}

	private var _primaryTitle: String {
		switch (_method, _target) {
		case (.appleID, .thisDevice): return .localized("Sign & Install")
		case (.appleID, .anotherDevice): return .localized("Choose Device & Sign")
		case (.certificate, .thisDevice): return .localized("Sign & Install")
		case (.certificate, .anotherDevice): return .localized("Sign & Share")
		}
	}
		
	// MARK: Body
	var body: some View {
		NBNavigationView("", displayMode: .inline) {
			Form {
				_signWith()
				_targetSection()
				if let _errorText {
					Section {
						AssignIssueCard(issue: AssignIssue(raw: _errorText)) {
							if AssignIssue(raw: _errorText).fix == .appleID { _isAppleIDPresenting = true } else { _primaryAction() }
						}
						.listRowInsets(EdgeInsets())
						.listRowBackground(Color.clear)
					}
				}
				_customizationOptions(for: app)
				_customizationProperties(for: app)
				if _method == .appleID { _signChoiceSection() }
				_compatibilitySection()
			}
			.onChange(of: _method) { _ in _applyCompatDefault() }
			.onChange(of: _appleID.teamIsFree) { _ in _applyCompatDefault() }
			.onAppear {
				_extensions = AppExtensionScanner.extensions(in: app)
				if let off = SignChoiceStore.extensionsOff(bundleId: app.identifier) { _extensionsOff = off }
				// Remembered choice is pre-ticked on later visits, never on the first.
				if _signChoice == nil, let last = SignChoiceStore.lastChoice(bundleId: app.identifier) {
					if last != "cloud" || NotifyMethodExplainer.cloudSupported(bundleID: app.identifier) { _signChoice = last }
				}
			}
			.safeAreaInset(edge: .bottom, spacing: 0) {
				VStack(spacing: AssignTheme.Space.s) {
					Button {
						AssignHaptics.tap()
						_primaryAction()
					} label: {
						HStack(spacing: AssignTheme.Space.s) {
							if _isSigning { ProgressView().tint(.white) }
							Text(_isSigning ? String.localized("Signing…") : _primaryTitle)
						}
					}
					.buttonStyle(AssignPrimaryButtonStyle())
					.disabled(_isSigning || _needsChoice || (_method == .appleID && _appleID.signedInAppleID == nil) || (_method == .certificate && _selectedCert() == nil && _temporaryOptions.signingOption == .default))
					Text(_footerLine)
						.font(.caption)
						.foregroundStyle(.secondary)
						.lineLimit(1)
				}
				.padding(.horizontal, AssignTheme.Space.l)
				.padding(.top, AssignTheme.Space.m)
				.padding(.bottom, AssignTheme.Space.s)
				.background(.bar)
			}

			.toolbar {
				NBToolbarButton(role: .dismiss)
				ToolbarItem(placement: .principal) {
					VStack(spacing: 0) {
						Text(.localized("Sign"))
							.font(.system(.headline, design: .rounded))
						Text(app.name ?? "")
							.font(.caption)
							.foregroundStyle(.secondary)
					}
				}
				NBToolbarButton(
					.localized("Reset"),
					style: .text,
					placement: .topBarTrailing
				) {
					_temporaryOptions = OptionsManager.shared.options
					_compatTouched = false
					_temporaryOptions.freeAccountCompatibility = _compatDefault
					appIcon = nil
				}
			}
			.assignFileDrop(AssignDrop.tweakTypes, title: String.localized("Drop to inject tweaks"), systemImage: "puzzlepiece.extension") { urls in
				for url in urls {
					FileManager.default.moveAndStore(url, with: "AssignTweak") { stored in
						_temporaryOptions.injectionFiles.append(stored)
					}
				}
				if !urls.isEmpty { _method = .certificate }
			}
			.sheet(isPresented: $_isSignForDevicePresenting, onDismiss: { dismiss() }) {
				SignForDeviceSheet(app: app, freeAccountCompatibility: _temporaryOptions.freeAccountCompatibility)
			}
			.sheet(item: $_directJob, onDismiss: { dismiss() }) { job in
				DirectInstallSheet(job: job)
			}
			.sheet(isPresented: $_isAddingCertificate) {
				CertificatesAddView()
			}
			.sheet(isPresented: $_isAppleIDPresenting) {
				NavigationView { AppleIDView() }
			}
			.sheet(isPresented: $_isAltPickerPresenting) { SigningAlternativeIconView(app: app, appIcon: $appIcon, isModifing: .constant(true)) }
			.sheet(isPresented: $_isFilePickerPresenting) {
				FileImporterRepresentableView(
					allowedContentTypes:  [.image],
					onDocumentsPicked: { urls in
						guard let selectedFileURL = urls.first else { return }
						self.appIcon = UIImage.fromFile(selectedFileURL)?.resizeToSquare()
					}
				)
				.ignoresSafeArea()
			}
			.photosPicker(isPresented: $_isImagePickerPresenting, selection: $_selectedPhoto)
			.onChange(of: _selectedPhoto) { newValue in
				guard let newValue else { return }
				
				Task {
					if let data = try? await newValue.loadTransferable(type: Data.self),
					   let image = UIImage(data: data)?.resizeToSquare() {
						appIcon = image
					}
				}
			}
			.disabled(_isSigning)
			.animation(.smooth, value: _isSigning)
		}
		.onAppear {
			// ppq protection: on automatically when signing with a developer/enterprise certificate
			_applyDeveloperPpqProtection()
			
			if
				let currentBundleId = app.identifier,
				let newBundleId = _temporaryOptions.identifiers[currentBundleId]
			{
				_temporaryOptions.appIdentifier = newBundleId
			}
			
			if
				let currentName = app.name,
				let newName = _temporaryOptions.displayNames[currentName]
			{
				_temporaryOptions.appName = newName
			}
		}
	}
}

// MARK: - Extension: View
extension SigningView {
	@ViewBuilder
	private func _customizationOptions(for app: AppInfoPresentable) -> some View {
		NBSection(.localized("App")) {
			Menu {
				Button(.localized("Select Alternative Icon"), systemImage: "app.dashed") { _isAltPickerPresenting = true }
				Button(.localized("Choose from Files"), systemImage: "folder") { _isFilePickerPresenting = true }
				Button(.localized("Choose from Photos"), systemImage: "photo") { _isImagePickerPresenting = true }
			} label: {
				if let icon = appIcon {
					Image(uiImage: icon)
						.appIconStyle()
				} else {
					FRAppIconView(app: app, size: 56)
				}
			}
			
			_infoCell(.localized("Name"), desc: _temporaryOptions.appName ?? app.name) {
				SigningPropertiesView(
					title: .localized("Name"),
					initialValue: _temporaryOptions.appName ?? (app.name ?? ""),
					bindingValue: $_temporaryOptions.appName
				)
			}
			if _method == .appleID {
				_infoCell(.localized("Identifier"), desc: _appleIDIdentifier) {
					SigningPropertiesView(
						title: .localized("Identifier"),
						initialValue: _appleIDIdentifier ?? (app.identifier ?? ""),
						bindingValue: $_appleIDCustomIdentifier
					)
				}
			} else {
				_infoCell(.localized("Identifier"), desc: _temporaryOptions.appIdentifier ?? app.identifier) {
					SigningPropertiesView(
						title: .localized("Identifier"),
						initialValue: _temporaryOptions.appIdentifier ?? (app.identifier ?? ""),
						bindingValue: $_temporaryOptions.appIdentifier
					)
				}
			}
			_infoCell(.localized("Version"), desc: _temporaryOptions.appVersion ?? app.version) {
				SigningPropertiesView(
					title: .localized("Version"),
					initialValue: _temporaryOptions.appVersion ?? (app.version ?? ""),
					bindingValue: $_temporaryOptions.appVersion
				)
			}
		}
	}
	
	/// What Apple ID signing will actually install. A free team gets the team ID appended; a paid team does not.
	private var _appleIDIdentifier: String? {
		guard let original = app.identifier else { return nil }
		if let custom = _appleIDCustomIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty { return custom }
		if let remembered = AppleIDManager.rememberedIdentifier(for: original) { return remembered }
		guard _appleID.signedInAppleID != nil, let team = _appleID.teamID else { return original }
		return ResignEntitlements.signedBundleIdentifier(original: original, teamID: team, freeTeam: _appleID.teamIsFree ?? true)
	}

	private var _appleIDFooter: String {
		guard _appleID.signedInAppleID != nil else {
			return String.localized("Sign in with an Apple ID. A free account adds its team ID to the bundle identifier, separate from PPQ Protection. Switch to Certificate to change the name, icon, or other options.")
		}
		if let team = _appleID.teamID, _appleID.teamIsFree ?? true {
			return String.localized("A free Apple ID can't register this app's bundle ID, so Assign adds .%@. That is separate from PPQ Protection. Tap Identifier to type your own.", arguments: team)
		}
		return String.localized("Apple ID signing keeps this app's bundle ID. If Apple says it is taken, Assign adds your team ID. Tap Identifier to type your own.")
	}

	private var _footerLine: String {
		switch _method {
		case .appleID:
			if let id = _appleID.signedInAppleID { return String.localized("Signing with %@", arguments: id) }
			return String.localized("Sign in with an Apple ID first")
		case .certificate:
			if let cert = _selectedCert() {
				return String.localized("Signing with %@", arguments: cert.nickname ?? Storage.shared.getProvisionFileDecoded(for: cert)?.Name ?? "")
			}
			return String.localized("Import a certificate first")
		}
	}

	@ViewBuilder
	private func _signWith() -> some View {
		Section {
			Picker(String.localized("Sign with"), selection: $_method.animation(AssignTheme.spring)) {
				Text(String.localized("Apple ID")).tag(_Method.appleID)
				Text(String.localized("Certificate")).tag(_Method.certificate)
			}
			.pickerStyle(.segmented)
			.onChange(of: _method) { _ in AssignHaptics.selection(); _errorText = nil }

			switch _method {
			case .appleID:
				if let id = _appleID.signedInAppleID {
					HStack(spacing: AssignTheme.Space.m) {
						AssignIconTile(systemImage: "person.crop.circle.fill", size: 36, filled: false)
						VStack(alignment: .leading, spacing: AssignTheme.Space.xxs) {
							Text(id).font(AssignFont.rowTitle).lineLimit(1)
							if let team = _appleID.teamName { Text(team).font(.caption).foregroundStyle(.secondary) }
						}
						Spacer(minLength: 0)
						AssignBadge(text: String.localized("Signed in"), tone: .success)
					}
				} else {
					Button {
						_isAppleIDPresenting = true
					} label: {
						Label(String.localized("Sign in with Apple ID"), systemImage: "person.crop.circle.badge.plus")
					}
				}
			case .certificate:
				if let cert = _selectedCert() {
					NavigationLink {
						CertificatesView(selectedCert: $_temporaryCertificate)
					} label: {
						CertificatesCellView(cert: cert)
					}
				}
				Button {
					_isAddingCertificate = true
				} label: {
					Label(_selectedCert() == nil ? String.localized("Import a certificate") : String.localized("Import another certificate"), systemImage: "plus.circle")
				}
			}
		} header: {
			Text(String.localized("Sign with"))
		} footer: {
			if _method == .appleID {
				Text(_appleIDFooter)
			}
		}
	}

	@ViewBuilder
	private func _compatibilitySection() -> some View {
		Section {
			Toggle(isOn: Binding(
				get: { _temporaryOptions.freeAccountCompatibility },
				set: {
					_temporaryOptions.freeAccountCompatibility = $0
					_compatTouched = true
				}
			)) {
				Label(String.localized("Free account compatibility"), systemImage: "lifepreserver")
			}
		} footer: {
			Text(String.localized("On for a free Apple ID, off for a certificate or a paid team. When signing has to drop Siri, App Groups, Push or iCloud, Assign adds a small helper: Siri vocabulary calls do nothing, app groups get a folder inside the app, push reports a failure, and iCloud doesn't crash."))
		}
	}

	@ViewBuilder
	private func _signChoiceSection() -> some View {
		Section {
			SignChoiceCards(bundleID: app.identifier, choice: $_signChoice, extensions: _extensions, extensionsOff: $_extensionsOff)
				.listRowInsets(EdgeInsets())
				.listRowBackground(Color.clear)
		} header: {
			Text(String.localized("Notifications & Extensions"))
		} footer: {
			Text(_signChoice == nil ? String.localized("Tick one to enable signing.") : String.localized("Assign remembers this choice for this app."))
		}
	}

	@ViewBuilder
	private func _targetSection() -> some View {
		Section {
			Picker(selection: $_target.animation(AssignTheme.spring)) {
				Label(String.localized("This iPhone"), systemImage: "iphone").tag(_Target.thisDevice)
				Label(String.localized("Another device"), systemImage: "iphone.gen3.radiowaves.left.and.right").tag(_Target.anotherDevice)
			} label: {
				Label(String.localized("Device"), systemImage: "iphone")
			}
			.onChange(of: _target) { _ in AssignHaptics.selection() }
		} header: {
			Text(String.localized("Install on"))
		} footer: {
			switch (_method, _target) {
			case (.appleID, .thisDevice):
				Text(_direct.isReady ? String.localized("Installs straight onto this iPhone.") : String.localized("Installs with your install method. Finish on-device setup for direct installs."))
			case (.appleID, .anotherDevice):
				Text(String.localized("Pick the device next. You get an .ipa to install with a computer."))
			case (.certificate, .thisDevice):
				Text(String.localized("Installs after signing."))
			case (.certificate, .anotherDevice):
				Text(String.localized("Signs, then opens the share sheet with the .ipa."))
			}
		}
	}
	
	@ViewBuilder
	private func _customizationProperties(for app: AppInfoPresentable) -> some View {
		NBSection(.localized("Tweaks & Options")) {
			DisclosureGroup(.localized("Modify")) {
				NavigationLink(.localized("Existing Dylibs")) {
					SigningDylibView(
						app: app,
						options: $_temporaryOptions.optional()
					)
				}
				
				NavigationLink(.localized("Frameworks & PlugIns")) {
					SigningFrameworksView(
						app: app,
						options: $_temporaryOptions.optional()
					)
				}
			
				NavigationLink(.localized("Entitlements") + " (BETA)") {
					SigningEntitlementsView(
						bindingValue: $_temporaryOptions.appEntitlementsFile
					)
				}
				
				NavigationLink(.localized("Tweaks")) {
					SigningTweaksView(
						options: $_temporaryOptions
					)
				}
			}
			
			NavigationLink(.localized("Properties")) {
				Form { SigningOptionsView(
					options: $_temporaryOptions,
					temporaryOptions: _optionsManager.options
				)}
				.navigationTitle(.localized("Properties"))
			}
		}
	}
	
	@ViewBuilder
	private func _infoCell<V: View>(_ title: String, desc: String?, @ViewBuilder destination: () -> V) -> some View {
		NavigationLink {
			destination()
		} label: {
			LabeledContent(title) {
				Text(desc ?? .localized("Unknown"))
			}
		}
	}
}

// MARK: - Extension: View (import)
extension SigningView {
	private func _primaryAction() {
		_errorText = nil
		_applySignChoice()
		if _method == .appleID {
			AppleIDManager.setIdentifierOverride(_appleIDCustomIdentifier, for: app.identifier)
		}
		switch (_method, _target) {
		case (.appleID, .thisDevice):
			if _direct.isReady {
				AssignHaptics.tap()
				_directJob = DirectInstallJob(kind: .appleID, app: app, title: app.name ?? "App", notifyMethod: _notifyMethod, choiceLocked: true, freeAccountCompatibility: _temporaryOptions.freeAccountCompatibility)
			} else {
				_isSigning = true
				let chosen = _notifyMethod
				_appleID.signAndInstall(app, method: chosen, freeAccountCompatibility: _temporaryOptions.freeAccountCompatibility) { error in
					_isSigning = false
					if let error {
						_errorText = error.localizedDescription
					} else {
						if chosen != "off" {
							NotificationsManager.shared.recordSigned(bundleId: app.identifier, name: app.name ?? (app.identifier ?? "App"), method: chosen)
						}
						AssignHaptics.success()
						_finishSigning()
					}
				}
			}
		case (.appleID, .anotherDevice):
			_isSignForDevicePresenting = true
		case (.certificate, .thisDevice):
			_temporaryOptions.post_installAppAfterSigned = true
			_start()
		case (.certificate, .anotherDevice):
			_temporaryOptions.post_installAppAfterSigned = false
			_start(share: true)
		}
	}

	/// 2.13.25: a developer/enterprise certificate sign starts with PPQ Protection on, even if it was turned off
	/// in Settings. Apple ID signing is left alone. The suffix is still only appended when the certificate's
	/// profile has PPQ checking, and a bundle ID chosen by the saved identifier rules still wins.
	private func _applyDeveloperPpqProtection() {
		guard _method == .certificate, let cert = _selectedCert() else { return }
		_temporaryOptions.ppqProtection = true
		guard
			cert.ppQCheck,
			let identifier = app.identifier,
			_temporaryOptions.identifiers[identifier] == nil
		else { return }
		guard _temporaryOptions.appIdentifier == nil || _temporaryOptions.appIdentifier == identifier else { return }
		// 2.13.29: installing the same app again should update the installed copy and keep its data.
		// iOS only replaces an installed app when the bundle ID is the same, so keep the bundle ID this app
		// was signed with before in Assign (with or without the PPQ string). If Assign hasn't signed it
		// before, keep the IPA's own bundle ID, which is what a copy installed by another signer has.
		if let previous = Self._previousSignedIdentifier(for: identifier), previous != identifier {
			_temporaryOptions.appIdentifier = previous
		} else {
			_temporaryOptions.appIdentifier = nil
		}
	}

	/// Bundle ID of the newest copy of this app that Assign signed before, if any. Matches the IPA's own
	/// ID and any ID made from it by adding a suffix (PPQ string or team ID).
	static func _previousSignedIdentifier(for identifier: String) -> String? {
		let request = NSFetchRequest<Signed>(entityName: "Signed")
		request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
		let all = (try? Storage.shared.container.viewContext.fetch(request)) ?? []
		return all.compactMap { $0.identifier }.first { $0 == identifier || $0.hasPrefix(identifier + ".") }
	}
	
	private func _start(share: Bool = false) {
		guard
			_selectedCert() != nil || _temporaryOptions.signingOption != .default
		else {
			UIAlertController.showAlertWithOk(
				title: .localized("No Certificate"),
				message: .localized("Please go to settings and import a valid certificate"),
				isCancel: true
			)
			return
		}

		_applyDeveloperPpqProtection()
		
		let generator = UIImpactFeedbackGenerator(style: .light)
		generator.impactOccurred()
		_isSigning = true
		
		FR.signPackageFile(
			app,
			using: _temporaryOptions,
			icon: appIcon,
			certificate: _selectedCert()
		) { error in
			if let error {
				let ok = UIAlertAction(title: .localized("Dismiss"), style: .cancel) { _ in
					dismiss()
				}
				
				UIAlertController.showAlert(
					title: "Error",
					message: error.localizedDescription,
					actions: [ok]
				)
			} else {
				if
					_temporaryOptions.post_deleteAppAfterSigned,
					!app.isSigned
				{
					Storage.shared.deleteApp(for: app)
				}
				
				if share {
					DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
						NotificationCenter.default.post(name: Notification.Name("Assign.installApp"), object: "share")
					}
				} else if _temporaryOptions.post_installAppAfterSigned {
					DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
						NotificationCenter.default.post(name: Notification.Name("Assign.installApp"), object: nil)
					}
				}
				_finishSigning()
			}
		}
	}

	/// Shows which entitlements were removed, then closes the sign screen.
	private func _finishSigning() {
		guard let report = AssignCompat.latest, !report.names.isEmpty else {
			dismiss()
			return
		}
		UIAlertController.showAlertWithOk(
			title: String.localized("Removed for this account"),
			message: report.names.joined(separator: "\n") + "\n\n" + report.message,
			action: { dismiss() }
		)
	}
}
