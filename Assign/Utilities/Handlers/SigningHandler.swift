//
//  SigningHandler.swift
//  Assign
//
//  Created by samara on 17.04.2025.
//

import Foundation
import ZsignC
import Zsign
import UIKit
import OSLog

final class SigningHandler: NSObject {
	private let _fileManager = FileManager.default
	private let _uuid = UUID().uuidString
	private var _movedAppPath: URL?
	// using uuid string is the best way to find the
	// app we want to sign, it does not matter what
	// type of app it is
	private var _app: AppInfoPresentable
	private var _options: Options
	private let _uniqueWorkDir: URL
	// the options struct is not gonna decode these so
	// we're just going to do this. If appicon is not
	// specified, we're not going to modify the app
	// icon. If the cert pair is not there, fallback
	// to adhoc signing (if the option is on, otherwise
	// throw an error
	var appIcon: UIImage?
	var appCertificate: CertificatePair?
	/// Original entitlements read before keychain strings are patched, keyed by executable path.
	private var _entitlementsByExecutable: [String: [String: Any]] = [:]
	private var _resignedBundleID: (original: String, signed: String)?
	
	init(app: AppInfoPresentable, options: Options = OptionsManager.shared.options) {
		self._app = app
		self._options = options
		self._uniqueWorkDir = _fileManager.temporaryDirectory
			.appendingPathComponent("AssignSigning_\(_uuid)", isDirectory: true)
		super.init()
	}
	
	func copy() async throws {
		guard let appUrl = Storage.shared.getAppDirectory(for: _app) else {
			throw SigningFileHandlerError.appNotFound
		}

		try _fileManager.createDirectoryIfNeeded(at: _uniqueWorkDir)
		
		let movedAppURL = _uniqueWorkDir.appendingPathComponent(appUrl.lastPathComponent)
		
		try _fileManager.copyItem(at: appUrl, to: movedAppURL)
		_movedAppPath = movedAppURL
		Logger.misc.info("[\(self._uuid)] Moved Payload to: \(movedAppURL.path)")
	}
	
	func modify() async throws {
		guard let movedAppPath = _movedAppPath else {
			throw SigningFileHandlerError.appNotFound
		}
		
		guard
			let infoDictionary = NSDictionary(
				contentsOf: movedAppPath.appendingPathComponent("Info.plist")
			)!.mutableCopy() as? NSMutableDictionary
		else {
			throw SigningFileHandlerError.infoPlistNotFound
		}
		let originalBundleID = infoDictionary["CFBundleIdentifier"] as? String
		
		if
			let identifier = _options.appIdentifier,
			let oldIdentifier = infoDictionary["CFBundleIdentifier"] as? String
		{
			try await _modifyPluginIdentifiers(old: oldIdentifier, new: identifier, for: movedAppPath)
		}
		
		try await _modifyDict(using: infoDictionary, with: _options, to: movedAppPath)
		
		if let icon = appIcon {
			try await _modifyDict(using: infoDictionary, for: icon, to: movedAppPath)
		}
		
		if let name = _options.appName {
			try await _modifyLocalesForName(name, for: movedAppPath)
		}
		
		if !_options.removeFiles.isEmpty {
			try await _removeFiles(for: movedAppPath, from: _options.removeFiles)
		}
		
		// 2.13.30: Signing Type Modify keeps the app's existing signature, so leave _CodeSignature and
		// embedded.mobileprovision in place. Removing them made an already-signed IPA (for example an
		// App Store IPA that installs when AirDropped) fail to install or crash on launch.
		if _options.signingOption != .onlyModify {
			try await _removePresetFiles(for: movedAppPath)
		}
		try await _removeWatchIfNeeded(for: movedAppPath)
		
		if _options.experiment_supportLiquidGlass {
			try await _locateMachosAndChangeToSDK26(for: movedAppPath)
		}
		
		// Cloud notifier: if Sign & Install chose Cloud, inject the Assign notifier dylib into the guest.
		if let pend = UserDefaults.standard.dictionary(forKey: "Assign.notify.pendingSign") as? [String: String] {
			UserDefaults.standard.removeObject(forKey: "Assign.notify.pendingSign")
			if let dylib = AssignNotifier.stagedDylib() {
				AssignNotifier.writeConfig(pend, into: movedAppPath)
				_options.injectionFiles.append(dylib)
			}
		}

		if _options.experiment_replaceSubstrateWithEllekit {
			try await _inject(for: movedAppPath, with: _options)
		} else {
			if !_options.injectionFiles.isEmpty {
				try await _inject(for: movedAppPath, with: _options)
			}
		}
		
		// iOS "26" (19) needs special treatment
		// 2.13.30: Modify without injected files leaves the binaries as they are, so the existing signature stays valid.
		if _options.signingOption != .onlyModify || !_options.injectionFiles.isEmpty {
			try await _locateMachosAndFixupArm64eSlice(for: movedAppPath)
		}
		
		if _options.appEntitlementsFile == nil, let originalBundleID {
			_applyProfileEntitlements(originalBundleID: originalBundleID, app: movedAppPath)
		}
		if _options.mergeEntitlements && _options.appEntitlementsFile == nil {
			try await _mergeEntitlements(for: movedAppPath, with: _options)
		}

		AssignCompat.latest = nil
		if let originalBundleID {
			_applyFreeAccountCompatibility(originalBundleID: originalBundleID, app: movedAppPath)
		}
		
		let handler = ZsignHandler(appUrl: movedAppPath, options: _options, cert: appCertificate)
		try await handler.disinject()
		
		if
			_options.signingOption == .default,
			appCertificate != nil
		{
			try await handler.sign()
			// iOS refuses a developer-signed app without its profile (0xe8008015), so never hand one on.
			if handler.hadError == nil, !_options.removeProvisioning,
			   !_fileManager.fileExists(atPath: movedAppPath.appendingPathComponent("embedded.mobileprovision").path) {
				throw SigningFileHandlerError.missingProvisioningProfile
			}
			// Normal: give each kept extension its own profile and sign it again with that profile.
			if handler.hadError == nil, let cert = appCertificate, !NormalSignPlan.shared.extensionProfiles.isEmpty {
				try _signKeptExtensions(in: movedAppPath, certificate: cert)
			}
//		} else if _options.signingOption == .adhoc {
//			try await handler.adhocSign()
		} else if _options.signingOption == .onlyModify {
			//
		} else {
			throw SigningFileHandlerError.missingCertifcate
		}
		
		try await self.move()
		try await self.addToDatabase()
		
		if let error = handler.hadError {
			throw error
		}
	}
	
	func move() async throws {
		guard let movedAppPath = _movedAppPath else {
			throw SigningFileHandlerError.appNotFound
		}
		
		var destinationURL = try await _directory()
		
		try _fileManager.createDirectoryIfNeeded(at: destinationURL)
		
		destinationURL = destinationURL.appendingPathComponent(movedAppPath.lastPathComponent)
		
		try _fileManager.moveItem(at: movedAppPath, to: destinationURL)
		Logger.misc.info("[\(self._uuid)] Moved App to: \(destinationURL.path)")
		
		try? _fileManager.removeItem(at: _uniqueWorkDir)
	}
	
	func addToDatabase() async throws {
		let app = try await _directory()
		
		guard let appUrl = _fileManager.getPath(in: app, for: "app") else {
			return
		}
		
		await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
			let bundle = Bundle(url: appUrl)
			
			Storage.shared.addSigned(
				uuid: _uuid,
				source: _app.source,
				certificate: _options.signingOption != .default ? nil : appCertificate,
				appName: bundle?.name,
				appIdentifier: bundle?.bundleIdentifier,
				appVersion: bundle?.version,
				appIcon: bundle?.iconFileName
			) { _ in
				Logger.signing.info("[\(self._uuid)] Added to database")
				continuation.resume()
			}
		}
		
		Storage.shared.copySourceMetadata(
			from: _app.uuid,
			to: _uuid,
			kind: .signed
		)
	}
	
	private func _directory() async throws -> URL {
		// Documents/Signed/\(UUID)
		_fileManager.signed(_uuid)
	}
	
	func clean() async throws {
		try _fileManager.removeFileIfNeeded(at: _uniqueWorkDir)
	}
}

extension SigningHandler {
	private func _modifyDict(using infoDictionary: NSMutableDictionary, with options: Options, to app: URL) async throws {
		if options.fileSharing { infoDictionary.setObject(true, forKey: "UISupportsDocumentBrowser" as NSCopying) }
		if options.itunesFileSharing { infoDictionary.setObject(true, forKey: "UIFileSharingEnabled" as NSCopying) }
		if options.proMotion { infoDictionary.setObject(true, forKey: "CADisableMinimumFrameDurationOnPhone" as NSCopying) }
		if options.gameMode { infoDictionary.setObject(true, forKey: "GCSupportsGameMode" as NSCopying)}
		if options.ipadFullscreen { infoDictionary.setObject(true, forKey: "UIRequiresFullScreen" as NSCopying) }
		if options.removeURLScheme { infoDictionary.removeObject(forKey: "CFBundleURLTypes") }
		
		if options.appAppearance != .default {
			infoDictionary.setObject(options.appAppearance.rawValue, forKey: "UIUserInterfaceStyle" as NSCopying)
		}
		if options.minimumAppRequirement != .default {
			infoDictionary.setObject(options.minimumAppRequirement.rawValue, forKey: "MinimumOSVersion" as NSCopying)
		}
		
		if options.experiment_disableLiquidGlass { infoDictionary.setObject(true, forKey: "UIDesignRequiresCompatibility" as NSCopying) }
		if options.experiment_supportLiquidGlass { infoDictionary.setObject(false, forKey: "UIDesignRequiresCompatibility" as NSCopying) }
		
		// useless crap
		if infoDictionary["UISupportedDevices"] != nil {
			infoDictionary.removeObject(forKey: "UISupportedDevices")
		}
		
		// MARK: Prominant values
		
		if let customIdentifier = options.appIdentifier {
			infoDictionary.setObject(customIdentifier, forKey: "CFBundleIdentifier" as NSCopying)
		}
		if let customName = options.appName {
			infoDictionary.setObject(customName, forKey: "CFBundleDisplayName" as NSCopying)
			infoDictionary.setObject(customName, forKey: "CFBundleName" as NSCopying)
		}
		if let customVersion = options.appVersion {
			infoDictionary.setObject(customVersion, forKey: "CFBundleShortVersionString" as NSCopying)
			infoDictionary.setObject(customVersion, forKey: "CFBundleVersion" as NSCopying)
		}
		
		// 2.13.30: Modify with no property changes doesn't rewrite Info.plist, because rewriting it can change
		// its bytes and break the signature the app already has.
		let plistURL = app.appendingPathComponent("Info.plist")
		if options.signingOption == .onlyModify,
		   let onDisk = NSDictionary(contentsOf: plistURL),
		   onDisk.isEqual(infoDictionary) {
			return
		}
		try infoDictionary.write(to: plistURL)
	}
	
	private func _modifyDict(using infoDictionary: NSMutableDictionary, for image: UIImage, to app: URL) async throws {
		let imageSizes = [
			(width: 120, height: 120, name: "FRIcon60x60@2x.png"),
			(width: 152, height: 152, name: "FRIcon76x76@2x~ipad.png")
		]
		
		for imageSize in imageSizes {
			let resizedImage = image.resize(imageSize.width, imageSize.height)
			let imageData = resizedImage.pngData()
			let fileURL = app.appendingPathComponent(imageSize.name)
			
			try imageData?.write(to: fileURL)
		}
		
		let cfBundleIcons: [String: Any] = [
			"CFBundlePrimaryIcon": [
				"CFBundleIconFiles": ["FRIcon60x60"],
				"CFBundleIconName": "FRIcon"
			]
		]
		
		let cfBundleIconsIpad: [String: Any] = [
			"CFBundlePrimaryIcon": [
				"CFBundleIconFiles": ["FRIcon60x60", "FRIcon76x76"],
				"CFBundleIconName": "FRIcon"
			]
		]
		
		infoDictionary["CFBundleIcons"] = cfBundleIcons
		infoDictionary["CFBundleIcons~ipad"] = cfBundleIconsIpad
		
		try infoDictionary.write(to: app.appendingPathComponent("Info.plist"))
	}
	
	private func _modifyLocalesForName(_ name: String, for app: URL) async throws {
		let localizationBundles = try _fileManager
			.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)
			.filter { $0.pathExtension == "lproj" }
		
		localizationBundles.forEach { bundleURL in
			let plistURL = bundleURL.appendingPathComponent("InfoPlist.strings")
			
			guard
				_fileManager.fileExists(atPath: plistURL.path),
				let dictionary = NSMutableDictionary(contentsOf: plistURL)
			else {
				return
			}
			
			dictionary["CFBundleDisplayName"] = name
			dictionary.write(toFile: plistURL.path, atomically: true)
		}
	}
	
	private func _modifyPluginIdentifiers(
		old oldIdentifier: String,
		new newIdentifier: String,
		for app: URL
	) async throws {
		let pluginBundles = _enumerateFiles(at: app) {
			$0.hasSuffix(".app") || $0.hasSuffix(".appex")
		}
		
		for bundleURL in pluginBundles {
			let infoPlistURL = bundleURL.appendingPathComponent("Info.plist")
			
			guard let infoDict = NSDictionary(contentsOf: infoPlistURL)?.mutableCopy() as? NSMutableDictionary else {
				continue
			}
			
			var didChange = false
			
			// CFBundleIdentifier
			if let oldValue = infoDict["CFBundleIdentifier"] as? String {
				let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
				if oldValue != newValue {
					infoDict["CFBundleIdentifier"] = newValue
					didChange = true
				}
			}
			
			// WKCompanionAppBundleIdentifier
			if let oldValue = infoDict["WKCompanionAppBundleIdentifier"] as? String {
				let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
				if oldValue != newValue {
					infoDict["WKCompanionAppBundleIdentifier"] = newValue
					didChange = true
				}
			}
			if let extensionDict = (infoDict["NSExtension"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary {
				// NSExtension → NSExtensionAttributes → WKAppBundleIdentifier
				if
					let attributes = extensionDict["NSExtensionAttributes"] as? NSMutableDictionary,
					let oldValue = attributes["WKAppBundleIdentifier"] as? String
				{
					let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
					if oldValue != newValue {
						attributes["WKAppBundleIdentifier"] = newValue
						didChange = true
					}
				}
                
				// NSExtension → NSExtensionFileProviderDocumentGroup
				if
					let oldValue = extensionDict["NSExtensionFileProviderDocumentGroup"] as? String
				{
					let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
					if oldValue != newValue {
						extensionDict["NSExtensionFileProviderDocumentGroup"] = newValue
						didChange = true
					}
				}
                
				infoDict["NSExtension"] = extensionDict
			}
			
			if didChange {
				infoDict.write(to: infoPlistURL, atomically: true)
			}
		}
	}
	
	private func _removePresetFiles(for app: URL) async throws {
		var files = [
			"_CodeSignature", // Fallbaccck for some reason the locate doesnt work
			"embedded.mobileprovision", // Remove this because zsign doesn't replace it
			"com.apple.WatchPlaceholder", // Useless
			"SignedByEsign" // Useless
		].map {
			app.appendingPathComponent($0)
		}
		
		await files += try _locateCodeSignatureDirectories(for: app)
		
		for file in files {
			try _fileManager.removeFileIfNeeded(at: file)
		}
	}
	
	// horrible edge-case
	private func _removeWatchIfNeeded(for app: URL) async throws {
		let watchDir = app.appendingPathComponent("Watch")
		guard _fileManager.fileExists(atPath: watchDir.path) else { return }
		
		let contents = try _fileManager.contentsOfDirectory(at: watchDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
		
		for app in contents where app.pathExtension == "app" {
			let infoPlist = app.appendingPathComponent("Info.plist")
			if !_fileManager.fileExists(atPath: infoPlist.path) {
				try? _fileManager.removeItem(at: app)
			}
		}
	}
	
	private func _signKeptExtensions(in app: URL, certificate: CertificatePair) throws {
		let profiles = NormalSignPlan.shared.extensionProfiles
		NormalSignPlan.shared.extensionProfiles = [:]
		let keyPath = Storage.shared.getFile(.certificate, from: certificate)?.path ?? ""
		for (folder, ext) in AppExtensionScanner.folders {
			let folderURL = app.appendingPathComponent(folder)
			guard let names = try? _fileManager.contentsOfDirectory(atPath: folderURL.path) else { continue }
			for n in names where (n as NSString).pathExtension == ext {
				let bundle = folderURL.appendingPathComponent(n)
				guard let id = (NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any])?["CFBundleIdentifier"] as? String,
					  let profile = profiles[id] else { continue }
				let tmp = _fileManager.temporaryDirectory.appendingPathComponent("AssignExt_\(UUID().uuidString).mobileprovision")
				try profile.write(to: tmp)
				let entitlementsURL = _extensionEntitlementsFile(bundle: bundle, profile: profile)
				defer {
					try? _fileManager.removeItem(at: tmp)
					if let entitlementsURL { try? _fileManager.removeItem(at: entitlementsURL) }
				}
				var ok = false
				_ = Zsign.sign(appPath: bundle.relativePath, provisionPath: tmp.path, p12Path: keyPath, p12Password: certificate.password ?? "", entitlementsPath: entitlementsURL?.path ?? "", removeProvision: true, completion: { ok = $0 })
				if !ok || !_fileManager.fileExists(atPath: bundle.appendingPathComponent("embedded.mobileprovision").path) {
					throw SigningFileHandlerError.signFailed
				}
			}
		}
	}

	private func _removeFiles(for app: URL, from appendingComponent: [String]) async throws {
		let filesToRemove = appendingComponent.map {
			app.appendingPathComponent($0)
		}
		
		for url in filesToRemove {
			try _fileManager.removeFileIfNeeded(at: url)
		}
	}
	
	private func _inject(for app: URL, with options: Options) async throws {
		let handler = TweakHandler(app: app, options: options)
		try await handler.getInputFiles()
	}
	
	private func _locateMachosAndChangeToSDK26(for app: URL) async throws {
		if let url = Bundle(url: app)?.executableURL {
			LCPatchMachOForSDK26(app.appendingPathComponent(url.relativePath).relativePath)
		}
	}
	
	private func _locateCodeSignatureDirectories(for app: URL) async throws -> [URL] {
		_enumerateFiles(at: app) { $0.hasSuffix("_CodeSignature") }
	}
	
	// this is mainly for CydiaSubstrate where it often contains legacy arm64e slices
	// which cause the app to crash when loaded on ios 26+,
	// avoids `(cpu type/subtype in slice (arm64e.old) does not match fat header (arm64e))`
	private func _locateMachosAndFixupArm64eSlice(for app: URL) async throws {
		let machoFiles = _enumerateFiles(at: app) {
			$0.hasSuffix(".dylib") || $0.hasSuffix(".framework")
		}
		
		for fileURL in machoFiles {
			switch fileURL.pathExtension {
			case "dylib":
				LCPatchMachOFixupARM64eSlice(fileURL.path)
			case "framework":
				if
					let bundle = Bundle(url: fileURL),
					let execURL = bundle.executableURL
				{
					LCPatchMachOFixupARM64eSlice(execURL.path)
				}
			default:
				continue
			}
		}
	}
	
	/// When the bundle ID or team changes, sign with entitlements the provisioning profile actually
	/// grants: the app's own keychain group, the original groups under the new team, and only the
	/// app groups / iCloud containers that ended up in the profile.
	private func _applyProfileEntitlements(originalBundleID: String, app: URL) {
		// 2.13.31: certificate signing keeps the bundle ID (2.13.29), so appIdentifier is usually empty.
		// Still rewrite when the app's entitlements belong to another team, for example old Beeper 2.4.2
		// signed with a developer certificate. Otherwise zsign embeds the profile as it is, including a
		// wildcard application-identifier, and the keychain group in Info.plist keeps the old team.
		guard _options.signingOption == .default else { return }
		let signedBundleID = _options.appIdentifier ?? originalBundleID
		guard let cert = appCertificate,
			  let provURL = Storage.shared.getFile(.provision, from: cert),
			  let provData = try? Data(contentsOf: provURL),
			  let profile = ResignEntitlements.readProvision(provData)
		else { return }
		let executables = _embeddedExecutables(in: app)
		var allGroups: [String] = []
		for exec in executables {
			let entitlements = BundleEntitlements.read(executable: exec)
			_entitlementsByExecutable[exec.path] = entitlements
			allGroups.append(contentsOf: ResignEntitlements.strings(entitlements["keychain-access-groups"]))
			if let appID = entitlements["application-identifier"] as? String, !appID.isEmpty {
				allGroups.append(appID)
			}
		}
		let mainEntitlements = BundleEntitlements.readApp(app)
		guard ResignEntitlements.needsResign(originalBundleID: originalBundleID, signedBundleID: signedBundleID, originalEntitlements: mainEntitlements, teamID: profile.teamID) else { return }
		_resignedBundleID = (originalBundleID, signedBundleID)
		let resigned = ResignEntitlements.resign(
			originalBundleID: originalBundleID,
			signedBundleID: signedBundleID,
			originalEntitlements: mainEntitlements,
			profileEntitlements: profile.entitlements,
			teamID: profile.teamID
		)
		guard let plist = try? PropertyListSerialization.data(fromPropertyList: resigned, format: .xml, options: 0) else { return }
		let url = _uniqueWorkDir.appendingPathComponent("entitlements.plist")
		do {
			try plist.write(to: url, options: .atomic)
			_options.appEntitlementsFile = url
		} catch {
			Logger.signing.error("Couldn't write resigned entitlements: \(error.localizedDescription, privacy: .public)")
			return
		}
		_rewriteSupportPlists(in: app, originalBundleID: originalBundleID, signedBundleID: signedBundleID, teamID: profile.teamID, signedEntitlements: resigned)
		ResignEntitlements.patchKeychainGroups(in: app, groups: allGroups, teamID: profile.teamID)
		Logger.signing.info("Rewrote entitlements for \(signedBundleID, privacy: .public) under team \(profile.teamID, privacy: .public)")
	}

	private func _extensionEntitlementsFile(bundle: URL, profile: Data) -> URL? {
		guard let parsed = ResignEntitlements.readProvision(profile),
			  let signed = (NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any])?["CFBundleIdentifier"] as? String,
			  let pair = _resignedBundleID
		else { return nil }
		let original = signed.replacingOccurrences(of: pair.signed, with: pair.original)
		let exec = Bundle(url: bundle)?.executableURL
		let entitlements = exec.flatMap { _entitlementsByExecutable[$0.path] } ?? exec.map { BundleEntitlements.read(executable: $0) } ?? [:]
		guard ResignEntitlements.needsResign(originalBundleID: original, signedBundleID: signed, originalEntitlements: entitlements, teamID: parsed.teamID) else { return nil }
		let resigned = ResignEntitlements.resign(
			originalBundleID: original,
			signedBundleID: signed,
			originalEntitlements: entitlements,
			profileEntitlements: parsed.entitlements,
			teamID: parsed.teamID
		)
		guard let data = try? PropertyListSerialization.data(fromPropertyList: resigned, format: .xml, options: 0) else { return nil }
		let url = _uniqueWorkDir.appendingPathComponent("ext-\(UUID().uuidString).plist")
		do {
			try data.write(to: url, options: .atomic)
			return url
		} catch {
			return nil
		}
	}

	private func _embeddedExecutables(in app: URL) -> [URL] {
		var urls: [URL] = []
		if let exec = Bundle(url: app)?.executableURL { urls.append(exec) }
		for bundle in _enumerateFiles(at: app, where: { $0.hasSuffix(".app") || $0.hasSuffix(".appex") }) {
			if let exec = Bundle(url: bundle)?.executableURL { urls.append(exec) }
		}
		return urls
	}

	private func _rewriteSupportPlists(in app: URL, originalBundleID: String, signedBundleID: String, teamID: String, signedEntitlements: [String: Any]) {
		let bundles = [app] + _enumerateFiles(at: app, where: { $0.hasSuffix(".app") || $0.hasSuffix(".appex") })
		for bundle in bundles {
			let url = bundle.appendingPathComponent("Info.plist")
			guard let info = NSDictionary(contentsOf: url) as? [String: Any] else { continue }
			var rewritten = ResignEntitlements.rewritingInfoPlist(info, originalBundleID: originalBundleID, signedBundleID: signedBundleID, teamID: teamID) ?? info
			// 2.13.31: the app group this bundle names in Info.plist (Beeper: applicationGroupIdentifier)
			// follows the group the signed entitlements actually grant, when that group was renamed.
			if let aligned = ResignEntitlements.aligningInfoPlistGroups(rewritten, signedEntitlements: signedEntitlements) {
				rewritten = aligned
			}
			guard !(rewritten as NSDictionary).isEqual(to: info) else { continue }
			(rewritten as NSDictionary).write(to: url, atomically: true)
		}
	}

	// shit ass code
	private func _mergeEntitlements(for app: URL, with options: Options) async throws {
		guard let appBinPath = Bundle(url: app)?.executableURL else {
			throw SigningFileHandlerError.appNotFound
		}
		
		guard 
			let binaryProfile = LCGetMachOEntitlements(appBinPath.path),
			let binaryEntitlementsDict = (try? PropertyListSerialization.propertyList(
				from: binaryProfile,
				options: [],
				format: nil
			)) as? [String: Any]
		else {
			return
		}
		
		guard 
			let cert = self.appCertificate, 
			let ourEntitlements = CertificateReader(Storage.shared.getFile(.provision, from: cert)).decoded
		else {
			return 
		}
		
		let ourTeamIdentifier = ourEntitlements.TeamIdentifier[0]
		let ourBundleIdentifer = options.appIdentifier ?? _app.identifier
		
		var baseDictionary: [String: Any] = (ourEntitlements.Entitlements ?? [:]).mapValues { $0.value }
		let additionsDictionary: [String: Any] = binaryEntitlementsDict

		
		// replaces wildcards in base entitlements with new application id
		// aggressive approach though, lets just hope this works :)
		if let ourBundleIdentifer {
			func replaceWildcards(in value: Any, with newAppID: String) -> Any {
				if let stringValue = value as? String {
					return stringValue.replacingOccurrences(of: "*", with: newAppID)
				} else if let arrayValue = value as? [Any] {
					return arrayValue.map { replaceWildcards(in: $0, with: newAppID) }
				} else if let dictValue = value as? [String: Any] {
					return dictValue.mapValues { replaceWildcards(in: $0, with: newAppID) }
				} else if let anyCodable = value as? AnyCodable {
					let substituted = replaceWildcards(in: anyCodable.value, with: newAppID)
					return AnyCodable(substituted)
				}
				return value
			}
			
			baseDictionary = baseDictionary.reduce(into: [:]) { result, entry in
				let (key, value) = entry

				if 
					key == "com.apple.developer.associated-domains" ||
					key == "application.identifier"
				{
					result[key] = value
					return
				}

				result[key] = replaceWildcards(
					in: value,
					with: ourBundleIdentifer
				)
			}
		}
		
		// this will not consider app extensions, zsign doesnt have functionality be more specific
		// with provisioning profiles, this works fine for impactors "Only register main bundle" though.
		if let keychainGroups = additionsDictionary["keychain-access-groups"] as? [Any] {
			baseDictionary["keychain-access-groups"] = keychainGroups
		}
		
		let regex = try NSRegularExpression(pattern: "^[A-Z0-9]{10}\\.")
		
		if let groups = baseDictionary["keychain-access-groups"] as? [String] {
			// remove anything that does not match XXXXXXXXXX. (for example, com.apple.token)
			// only XXXXXXXXXX.* is allowed on keychain-access-groups
			let validGroups = groups.filter { group in
				let range = NSRange(location: 0, length: group.utf16.count)
				return regex.firstMatch(in: group, options: [], range: range) != nil
			}
			
			let updatedGroups = validGroups.map { group -> String in
				let range = NSRange(location: 0, length: group.utf16.count)
				if regex.firstMatch(in: group, options: [], range: range) != nil && group.count >= 11 {
					let suffix = group.suffix(from: group.index(group.startIndex, offsetBy: 11))
					return "\(ourTeamIdentifier).\(suffix)"
				}
				return group
			}
			
			baseDictionary["keychain-access-groups"] = updatedGroups
		}
		
		let plistData = try PropertyListSerialization.data(
			fromPropertyList: baseDictionary,
			format: .xml,
			options: 0
		)

		let tempEntitlementsURL = _uniqueWorkDir
			.appendingPathComponent(UUID().uuidString)
			.appendingPathExtension("plist")
		
		try plistData.write(to: tempEntitlementsURL, options: .atomic)
		
		_options.appEntitlementsFile = tempEntitlementsURL
	}
	
	/// Records entitlements the profile doesn't grant, and (when the toggle is on) injects
	/// AssignCompat.dylib into the main app and any iOS extension that lost one of the
	/// capabilities the helper knows how to soften.
	private func _applyFreeAccountCompatibility(originalBundleID: String, app: URL) {
		guard _options.signingOption == .default else {
			AssignCompat.latest = nil
			return
		}
		let profile: (teamID: String, entitlements: [String: Any])?
		if let cert = appCertificate,
		   let url = Storage.shared.getFile(.provision, from: cert),
		   let data = try? Data(contentsOf: url) {
			profile = ResignEntitlements.readProvision(data)
		} else {
			profile = nil
		}
		// 2.13.31: a certificate that drops the app's App Groups gets the helper even when the toggle
		// is off, the same way a free Apple ID does by default. Without the group container, apps such
		// as old Beeper 2.4.2 stop at startup.
		AssignCompat.apply(
			app: app,
			helperEnabled: _options.freeAccountCompatibility,
			helperWhenAppGroupsDropped: true,
			originalBundleID: originalBundleID,
			signedBundleID: _options.appIdentifier ?? originalBundleID,
			mainEntitlementsURL: _options.appEntitlementsFile,
			profile: profile,
			cachedEntitlements: _entitlementsByExecutable,
			extensionProfiles: NormalSignPlan.shared.extensionProfiles
		)
	}

	private func _enumerateFiles(at base: URL, where predicate: (String) -> Bool) -> [URL] {
		guard let fileEnum = _fileManager.enumerator(atPath: base.path) else {
			return []
		}
		
		var results: [URL] = []
		
		while let file = fileEnum.nextObject() as? String {
			if predicate(file) {
				results.append(base.appendingPathComponent(file))
			}
		}
		
		return results
	}
}

enum SigningFileHandlerError: Error, LocalizedError {
	case appNotFound
	case infoPlistNotFound
	case missingCertifcate
	case disinjectFailed
	case signFailed
	case missingProvisioningProfile
	
	var errorDescription: String? {
		switch self {
		case .appNotFound: "Unable to locate bundle path."
		case .infoPlistNotFound: "Unable to locate info.plist path."
		case .missingCertifcate: "No certificate was specified."
		case .disinjectFailed: "Removing mach-O load paths failed."
		case .signFailed: "Signing failed."
		case .missingProvisioningProfile: "Signing finished without embedding the provisioning profile (embedded.mobileprovision), so iOS would reject the app (0xe8008015). Re-sign the app."
		}
	}
}
