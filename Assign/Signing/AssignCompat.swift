//
//  AssignCompat.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Injects the compatibility dylib the same way tweaks are injected (a load command
//  added with zsign) and writes AssignCompat.plist so the dylib knows what was removed.
//

import Foundation
import OSLog
import NimbleExtensions
import Zsign

enum AssignCompat {
	static let dylibName = "AssignCompat.dylib"
	static let plistName = "AssignCompat.plist"

	struct Report: Equatable {
		var names: [String]
		var shimmed: [String]
		var helper: Bool
		var message: String
	}

	/// Filled in at the end of a sign, for the install sheet and the export screen.
	static var latest: Report?

	private struct BundlePlan {
		var stripped: [String]
		var shim: [String]
		var groups: [String]
		var keychainGroup: String?
		var signedEntitlements: [String: Any]
		var bundle: URL
		var executable: URL
		var isMain: Bool
	}

	/// Compares each binary with the entitlements it will actually be signed with.
	/// Always records what was removed. Injects the helper only when `helperEnabled`
	/// and a removed entitlement is one the helper knows how to soften.
	static func apply(
		app: URL,
		helperEnabled: Bool,
		/// 2.13.31: add the helper when the signed app lost its App Groups, even if the toggle is off.
		helperWhenAppGroupsDropped: Bool = false,
		originalBundleID: String,
		signedBundleID: String,
		mainEntitlementsURL: URL?,
		profile: (teamID: String, entitlements: [String: Any])?,
		cachedEntitlements: [String: [String: Any]],
		extensionProfiles: [String: Data]
	) {
		latest = nil
		guard let mainSigned = dictionary(at: mainEntitlementsURL) ?? profile?.entitlements else { return }

		let signingTeamID = profile?.teamID ?? (mainSigned["com.apple.developer.team-identifier"] as? String) ?? ""
		var plans: [BundlePlan] = []
		if let exec = Bundle(url: app)?.executableURL, isPhoneBundle(app) {
			let original = cachedEntitlements[exec.path] ?? BundleEntitlements.read(executable: exec)
			let needKeychain = ResignEntitlements.needsAutomaticKeychainShim(bundleID: originalBundleID)
				|| (!signingTeamID.isEmpty && ResignEntitlements.foreignTeam(original, teamID: signingTeamID))
				|| originalBundleID != signedBundleID
			plans.append(makePlan(bundle: app, executable: exec, isMain: true, original: original, signed: mainSigned, needsKeychain: needKeychain))
		}

		let mainNeedsKeychain = plans.first?.shim.contains("keychain") ?? false
		let fm = FileManager.default
		for folder in ["PlugIns", "Extensions"] {
			let folderURL = app.appendingPathComponent(folder)
			guard let names = try? fm.contentsOfDirectory(atPath: folderURL.path) else { continue }
			for name in names.sorted() where (name as NSString).pathExtension == "appex" {
				let bundle = folderURL.appendingPathComponent(name)
				guard isPhoneBundle(bundle), let exec = Bundle(url: bundle)?.executableURL else { continue }
				let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any]
				let signedID = (info?["CFBundleIdentifier"] as? String) ?? ""
				let originalID = mappedOriginalID(signedID, originalBundleID: originalBundleID, signedBundleID: signedBundleID)
				let original = cachedEntitlements[exec.path] ?? BundleEntitlements.read(executable: exec)
				let signed: [String: Any]
				let extTeamID: String
				if let data = extensionProfiles[signedID], let parsed = ResignEntitlements.readProvision(data) {
					extTeamID = parsed.teamID
					signed = finalEntitlements(
						original: original,
						originalBundleID: originalID,
						signedBundleID: signedID,
						teamID: parsed.teamID,
						profileEntitlements: parsed.entitlements
					)
				} else {
					extTeamID = signingTeamID
					signed = mainSigned
				}
				let needKeychain = mainNeedsKeychain
					|| ResignEntitlements.needsAutomaticKeychainShim(bundleID: originalID)
					|| (!extTeamID.isEmpty && ResignEntitlements.foreignTeam(original, teamID: extTeamID))
					|| originalID != signedID
				plans.append(makePlan(bundle: bundle, executable: exec, isMain: false, original: original, signed: signed, needsKeychain: needKeychain))
			}
		}

		let sharedKeychainGroup = ResignEntitlements.preferredSharedKeychainGroup(
			mainSigned: mainSigned,
			extensionSigned: plans.filter { !$0.isMain }.map(\.signedEntitlements)
		)
		for idx in plans.indices where plans[idx].shim.contains("keychain") {
			plans[idx].keychainGroup = sharedKeychainGroup
		}

		let removedKeys = plans.flatMap(\.stripped)
		let names = displayNames(removedKeys)
		let wantsKeychain = plans.contains { $0.shim.contains("keychain") }
		guard !names.isEmpty || wantsKeychain else { return }

		let droppedGroups = plans.contains { $0.stripped.contains("com.apple.security.application-groups") && $0.shim.contains("app-groups") }
		let wantsHelper = wantsKeychain || (helperEnabled && plans.contains { !$0.shim.isEmpty }) || (helperWhenAppGroupsDropped && droppedGroups)
		let dylibReady = wantsHelper && installDylib(into: app)
		if wantsHelper && !dylibReady {
			Logger.signing.error("Free account compatibility dylib is missing from this build of Assign, so the helper was not added.")
		}

		var installed: [String: [String]] = [:]
		if dylibReady {
			for plan in plans where !plan.shim.isEmpty {
				let path = loadPath(executable: plan.executable, appRoot: app)
				if Zsign.injectDyLib(appExecutable: plan.executable.path, with: path) {
					installed[plan.bundle.path] = plan.shim
					Logger.signing.info("Injected AssignCompat.dylib into \(plan.bundle.lastPathComponent, privacy: .public) for \(plan.shim.joined(separator: ", "), privacy: .public)")
				} else {
					Logger.signing.error("Couldn't inject AssignCompat.dylib into \(plan.executable.lastPathComponent, privacy: .public)")
				}
			}
		}

		let hooked = ["siri", "app-groups", "push", "icloud", "keychain"].filter { id in
			installed.values.contains { $0.contains(id) }
		}
		let helper = !hooked.isEmpty
		for plan in plans {
			let shim = installed[plan.bundle.path] ?? []
			if plan.isMain || !shim.isEmpty {
				writePlist(plan, installedShim: shim, names: names, allShim: hooked, helper: helper)
			}
		}

		if !names.isEmpty {
			let report = Report(names: names, shimmed: hooked, helper: helper, message: message(helper: helper, shimmed: hooked))
			latest = report
			Logger.signing.info("Removed entitlements: \(names.joined(separator: ", "), privacy: .public)")
		}
	}

	static func savedReport(for app: AppInfoPresentable) -> Report? {
		guard let dir = Storage.shared.getAppDirectory(for: app) else { return nil }
		guard let dict = NSDictionary(contentsOf: dir.appendingPathComponent(plistName)) as? [String: Any] else { return nil }
		let names = dict["allStrippedNames"] as? [String] ?? []
		guard !names.isEmpty else { return nil }
		let shimmed = dict["allShim"] as? [String] ?? []
		let helper = (dict["helper"] as? Bool) ?? !shimmed.isEmpty
		return Report(names: names, shimmed: shimmed, helper: helper, message: message(helper: helper, shimmed: shimmed))
	}

	static func capabilityTitle(_ id: String) -> String {
		switch id {
		case "siri": return String.localized("Siri")
		case "app-groups": return String.localized("App Groups")
		case "push": return String.localized("Push")
		case "icloud": return String.localized("iCloud")
		case "keychain": return String.localized("Keychain")
		default: return id
		}
	}

	static func message(helper: Bool, shimmed: [String]) -> String {
		if helper && !shimmed.isEmpty {
			let help = shimmed.map(capabilityTitle).joined(separator: ", ")
			return String.localized("Assign added a helper for %@ so the app doesn't crash when those features are missing.", arguments: help)
		}
		return String.localized("A free or limited account can't grant these, so the signed app doesn't have them.")
	}

	// MARK: - Private

	private static func makePlan(bundle: URL, executable: URL, isMain: Bool, original: [String: Any], signed: [String: Any], needsKeychain: Bool) -> BundlePlan {
		let stripped = ResignEntitlements.strippedEntitlements(original: original, signed: signed)
		var shims = ResignEntitlements.compatibilityShims(for: stripped)
		if needsKeychain && !shims.contains("keychain") {
			shims.append("keychain")
		}
		return BundlePlan(
			stripped: stripped,
			shim: shims,
			groups: ResignEntitlements.strings(original["com.apple.security.application-groups"]),
			keychainGroup: nil,
			signedEntitlements: signed,
			bundle: bundle,
			executable: executable,
			isMain: isMain
		)
	}

	private static func finalEntitlements(
		original: [String: Any],
		originalBundleID: String,
		signedBundleID: String,
		teamID: String,
		profileEntitlements: [String: Any]
	) -> [String: Any] {
		if ResignEntitlements.needsResign(
			originalBundleID: originalBundleID,
			signedBundleID: signedBundleID,
			originalEntitlements: original,
			teamID: teamID
		) {
			return ResignEntitlements.resign(
				originalBundleID: originalBundleID,
				signedBundleID: signedBundleID,
				originalEntitlements: original,
				profileEntitlements: profileEntitlements,
				teamID: teamID
			)
		}
		return profileEntitlements
	}

	private static func mappedOriginalID(_ signedID: String, originalBundleID: String, signedBundleID: String) -> String {
		guard originalBundleID != signedBundleID, signedID.contains(signedBundleID) else { return signedID }
		return signedID.replacingOccurrences(of: signedBundleID, with: originalBundleID)
	}

	private static func displayNames(_ keys: [String]) -> [String] {
		var seen = Set<String>()
		var out: [String] = []
		for key in keys {
			let name = ResignEntitlements.displayName(forEntitlement: key)
			if seen.insert(name).inserted { out.append(name) }
		}
		return out.sorted()
	}

	private static func dictionary(at url: URL?) -> [String: Any]? {
		guard let url, let data = try? Data(contentsOf: url) else { return nil }
		return try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
	}

	private static func isPhoneBundle(_ bundle: URL) -> Bool {
		guard let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any] else { return true }
		if let platforms = info["CFBundleSupportedPlatforms"] as? [String], !platforms.isEmpty {
			return platforms.contains("iPhoneOS")
		}
		if let name = info["DTPlatformName"] as? String, !name.isEmpty {
			return name == "iphoneos"
		}
		return true
	}

	private static func loadPath(executable: URL, appRoot: URL) -> String {
		let execDir = executable.deletingLastPathComponent().resolvingSymlinksInPath()
		let root = appRoot.resolvingSymlinksInPath()
		if execDir.path == root.path {
			return "@executable_path/Frameworks/\(dylibName)"
		}
		return "@executable_path/../../Frameworks/\(dylibName)"
	}

	private static func stagedDylib() -> URL? {
		guard
			let u = Bundle.main.url(forResource: "AssignCompat.dylib", withExtension: "b64"),
			let text = try? String(contentsOf: u, encoding: .utf8),
			let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
			!data.isEmpty
		else { return nil }
		let dest = FileManager.default.temporaryDirectory.appendingPathComponent(dylibName)
		do {
			try data.write(to: dest, options: .atomic)
			return dest
		} catch {
			return nil
		}
	}

	private static func installDylib(into app: URL) -> Bool {
		guard let src = stagedDylib() else { return false }
		let frameworks = app.appendingPathComponent("Frameworks", isDirectory: true)
		let dest = frameworks.appendingPathComponent(dylibName)
		do {
			try FileManager.default.createDirectory(at: frameworks, withIntermediateDirectories: true)
			if FileManager.default.fileExists(atPath: dest.path) {
				try FileManager.default.removeItem(at: dest)
			}
			try FileManager.default.copyItem(at: src, to: dest)
			return true
		} catch {
			Logger.signing.error("Couldn't copy AssignCompat.dylib: \(error.localizedDescription, privacy: .public)")
			return false
		}
	}

	private static func writePlist(_ plan: BundlePlan, installedShim: [String], names: [String], allShim: [String], helper: Bool) {
		var dict: [String: Any] = [
			"version": 1,
			"stripped": plan.stripped,
			"shim": installedShim,
			"groups": plan.groups
		]
		if installedShim.contains("keychain") {
			if let kc = plan.keychainGroup, !kc.isEmpty {
				dict["keychainGroup"] = kc
			}
			dict["keychainRelaxAccess"] = true
		}
		if plan.isMain {
			dict["allStrippedNames"] = names
			dict["allShim"] = allShim
			dict["helper"] = helper
		}
		guard let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) else { return }
		do {
			try data.write(to: plan.bundle.appendingPathComponent(plistName), options: .atomic)
		} catch {
			Logger.signing.error("Couldn't write AssignCompat.plist: \(error.localizedDescription, privacy: .public)")
		}
	}
}
