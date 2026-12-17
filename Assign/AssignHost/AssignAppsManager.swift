//
//  AssignAppsManager.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Keeps apps that run inside Assign's own process ("Assign Apps"), so only Assign itself
//  counts toward a free Apple ID's 3 active apps / 10 App IDs per week.
//

import Foundation
import NimbleExtensions
import Zsign

struct AssignHostedApp: Codable, Identifiable, Hashable {
	var id: String
	var name: String
	var bundleIdentifier: String
	var version: String?
	/// Relative to Documents.
	var bundlePath: String
	var dataPath: String
	/// Notification method for this app: "off" | "local" | "cloud".
	var notify: String? = nil
	/// Serial of the certificate this copy was signed with. Nil for a copy signed by an older Assign.
	var signerSerial: String? = nil
	/// How this copy was signed (GuestSigning.scheme). Copies from an older Assign are re-signed before they run.
	var signScheme: Int? = nil
}

@MainActor
final class AssignAppsManager: ObservableObject {
	static let shared = AssignAppsManager()

	@Published private(set) var apps: [AssignHostedApp] = []
	@Published var status: String?
	/// Shown on the Assign Apps screen without waiting for a relaunch.
	@Published var launchError: String?

	private let fm = FileManager.default
	private var docs: URL { URL.documentsDirectory }
	private var root: URL { docs.appendingPathComponent("Assign Apps", isDirectory: true) }
	private var indexURL: URL { root.appendingPathComponent("apps.plist") }

	var lastLaunchError: String? { launchError ?? UserDefaults.standard.string(forKey: "AssignHost.lastError") }
	func clearLastError() {
		UserDefaults.standard.removeObject(forKey: "AssignHost.lastError")
		UserDefaults.standard.removeObject(forKey: Self.errorSerialsKey)
		launchError = nil
	}

	private func recordLaunchError(_ message: String) {
		UserDefaults.standard.set(message, forKey: "AssignHost.lastError")
		launchError = message
		if AssignIssue(raw: message).fix == .resignAssign { noteCertificateError() }
	}

	private static let errorSerialsKey = "AssignHost.lastErrorHostSerials"
	/// Remembers which certificates Assign's own profile had when a certificate error was shown.
	func noteCertificateError() {
		UserDefaults.standard.set(AppleIDManager.hostProfileCertificateSerials(), forKey: Self.errorSerialsKey)
	}
	/// True once Assign has been re-signed since a certificate error (its profile's certificates changed),
	/// so the old "Last launch failed" card can go instead of looking like Re-sign did nothing.
	var certificateErrorIsStale: Bool {
		guard let then = UserDefaults.standard.stringArray(forKey: Self.errorSerialsKey) else { return false }
		return Set(then) != Set(AppleIDManager.hostProfileCertificateSerials())
	}

	private init() {
		load()
		launchError = UserDefaults.standard.string(forKey: "AssignHost.lastError")
	}

	private func load() {
		guard let data = try? Data(contentsOf: indexURL),
			  let list = try? PropertyListDecoder().decode([AssignHostedApp].self, from: data)
		else { return }
		apps = list
	}

	private func save() {
		try? fm.createDirectory(at: root, withIntermediateDirectories: true)
		if let data = try? PropertyListEncoder().encode(apps) { try? data.write(to: indexURL) }
	}

	enum HostError: Error, LocalizedError {
		case missingApp, patchFailed(Int32), signFailed, noBundleID, encrypted, hostCertificateMismatch, needsAppleID
		var errorDescription: String? {
			switch self {
			case .missingApp: return "The imported app's files could not be found."
			case .patchFailed(let c): return "This app's executable can't be prepared for running inside Assign (\(c))."
			case .signFailed: return "Signing the app for Assign failed."
			case .noBundleID: return "Assign has no bundle identifier."
			case .encrypted: return "This IPA is encrypted (App Store copy). Apps that run inside Assign need a decrypted IPA."
			case .hostCertificateMismatch: return "Assign itself is still signed with a different certificate than the one this iPhone holds, so iOS won't load apps inside it (assign-host-certificate)."
			case .needsAppleID: return "Sign in with the Apple ID that installed Assign before running an app inside it (assign-needs-apple-id)."
			}
		}
	}

	/// Copies an imported app into Assign Apps, prepares and signs its binary with Assign's own identity.
	func add(_ app: AppInfoPresentable) async throws -> AssignHostedApp {
		guard let source = Storage.shared.getAppDirectory(for: app) else { throw HostError.missingApp }
		let id = app.uuid ?? UUID().uuidString
		let relBundle = "Assign Apps/Apps/\(id)/\(source.lastPathComponent)"
		let relData = "Assign Apps/Data/\(id)"
		let dest = docs.appendingPathComponent(relBundle)

		status = .localized("Copying app…")
		try? fm.removeItem(at: dest.deletingLastPathComponent())
		try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
		try fm.copyItem(at: source, to: dest)
		// App extensions can't run inside the host, and they'd need their own App IDs.
		for sub in ["PlugIns", "Extensions", "Watch", "_CodeSignature"] {
			try? fm.removeItem(at: dest.appendingPathComponent(sub))
		}
		try fm.createDirectory(at: docs.appendingPathComponent(relData), withIntermediateDirectories: true)

		status = .localized("Preparing executable…")
		guard let bundle = Bundle(url: dest), let exec = bundle.executableURL else { throw HostError.missingApp }
		if MachOGuestInspect.isEncrypted(at: exec) { throw HostError.encrypted }
		let rc = AssignHostPatchExecutable(exec.path)
		guard rc != -20 else { throw HostError.encrypted }
		guard rc == 0 else { throw HostError.patchFailed(rc) }

		let serial = try await sign(bundleAt: dest)

		var hosted = AssignHostedApp(
			id: id,
			name: app.name ?? source.deletingPathExtension().lastPathComponent,
			bundleIdentifier: app.identifier ?? "",
			version: app.version,
			bundlePath: relBundle,
			dataPath: relData
		)
		hosted.signerSerial = serial
		hosted.signScheme = GuestSigning.scheme
		apps.removeAll { $0.id == id }
		apps.append(hosted)
		save()
		status = nil
		return hosted
	}

	/// Signs the guest with the certificate inside the running Assign, and with that profile's
	/// entitlements. A different development certificate from the same Apple ID is not enough:
	/// iOS rejects it at dlopen. This does not create or revoke a certificate.
	/// - Returns: the certificate serial that was used, or nil for an ad-hoc signature.
	@discardableResult
	private func sign(bundleAt url: URL) async throws -> String? {
		if let exec = Bundle(url: url)?.executableURL, MachOGuestInspect.isEncrypted(at: exec) {
			throw HostError.encrypted
		}
		let hostSerials = AppleIDManager.hostProfileCertificateSerials()
		let signedIn = AppleIDManager.shared.signedInAppleID != nil
		let key = AppleIDManager.shared.savedDevelopmentKey()
		switch GuestSignPlan.decide(encrypted: false, signedIn: signedIn, keySerial: key?.serial, hostSerials: hostSerials) {
		case .encrypted:
			throw HostError.encrypted
		case .needsHostResign:
			throw HostError.hostCertificateMismatch
		case .needsAppleID:
			throw HostError.needsAppleID
		case .adhoc:
			status = .localized("Signing…")
			try await zsign(bundleAt: url, provisionPath: "", keyPath: "", entitlementsPath: "", adhoc: true)
			refreshMachOFiles(in: url)
			return nil
		case .signWithHost:
			guard let key else { throw HostError.hostCertificateMismatch }
			guard let profileURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
				  let profile = try? Data(contentsOf: profileURL),
				  let dict = ProvisionPlist.dictionary(from: profile),
				  let entitlements = ProvisionPlist.entitlements(dict),
				  let entData = try? PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
			else { throw HostError.hostCertificateMismatch }
			let tmp = fm.temporaryDirectory.appendingPathComponent("AssignGuestSign_\(UUID().uuidString)", isDirectory: true)
			try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
			defer { try? fm.removeItem(at: tmp) }
			let pemURL = tmp.appendingPathComponent("key.pem")
			let entURL = tmp.appendingPathComponent("entitlements.plist")
			try Data(key.pem.utf8).write(to: pemURL, options: .completeFileProtection)
			try entData.write(to: entURL)
			status = .localized("Signing with Assign's certificate…")
			try await zsign(bundleAt: url, provisionPath: profileURL.path, keyPath: pemURL.path, entitlementsPath: entURL.path, adhoc: false)
			refreshMachOFiles(in: url)
			return key.serial
		}
	}

	private func zsign(bundleAt url: URL, provisionPath: String, keyPath: String, entitlementsPath: String, adhoc: Bool) async throws {
		let path = url.path
		let ok: Bool = await withCheckedContinuation { cont in
			DispatchQueue.global(qos: .userInitiated).async {
				// The guest is an MH_DYLIB. Sign it like any framework: no entitlements and no
				// main-binary flag. iOS 26+ AMFI rejects a loaded library that claims the host's
				// entitlements and CS_EXECSEG_MAIN_BINARY, which is what this variable turned on.
				unsetenv(GuestSigning.embedDylibEntitlementsEnv)
				var success = false
				let returned = Zsign.sign(
					appPath: path,
					provisionPath: provisionPath,
					p12Path: keyPath,
					p12Password: "",
					entitlementsPath: entitlementsPath,
					adhoc: adhoc,
					removeProvision: true,
					completion: { success = $0 }
				)
				cont.resume(returning: returned || success)
			}
		}
		guard ok else { throw HostError.signFailed }
	}

	/// Replaces every Mach-O in the bundle with a new file (a new inode) holding the same signed bytes.
	/// The kernel keeps the code signature it saw for a file attached to that file until it is
	/// deleted or the phone restarts. zsign rewrites the signature in place, so a copy that iOS had
	/// already seen (and rejected) kept failing with "code signature invalid" however often it was
	/// re-signed. A fresh file has no cached signature, so iOS checks the new one.
	private func refreshMachOFiles(in bundle: URL) {
		guard let walker = fm.enumerator(at: bundle, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return }
		var files: [URL] = []
		for case let file as URL in walker {
			let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
			guard values?.isRegularFile == true, values?.isSymbolicLink != true, Self.isMachO(file) else { continue }
			files.append(file)
		}
		for file in files {
			let fresh = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).assign-\(UUID().uuidString)")
			do {
				try fm.copyItem(at: file, to: fresh)
				if rename(fresh.path, file.path) != 0 { try? fm.removeItem(at: fresh) }
			} catch {
				try? fm.removeItem(at: fresh)
			}
		}
	}

	private static func isMachO(_ url: URL) -> Bool {
		guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
		defer { try? fh.close() }
		guard let head = try? fh.read(upToCount: 4), head.count == 4 else { return false }
		let magic = [UInt8](head)
		return magic == [0xCF, 0xFA, 0xED, 0xFE] || magic == [0xCA, 0xFE, 0xBA, 0xBE] || magic == [0xBE, 0xBA, 0xFE, 0xCA]
	}

	/// The app named in the last "code signature invalid" launch error, if it is still in the list.
	private func appInLastSignatureError() -> AssignHostedApp? {
		guard let error = lastLaunchError, error.lowercased().contains("code signature") else { return nil }
		return apps.first { error.contains("/\($0.id)/") }
	}

	/// Re-sign button on the "Last launch failed" card: signs a fresh copy of that app and runs it.
	func retryLastFailed() {
		guard let app = appInLastSignatureError() else {
			clearLastError()
			return
		}
		clearLastError()
		launch(app, forceResign: true)
	}

	func remove(_ app: AssignHostedApp) {
		try? fm.removeItem(at: docs.appendingPathComponent(app.bundlePath).deletingLastPathComponent())
		try? fm.removeItem(at: docs.appendingPathComponent(app.dataPath))
		apps.removeAll { $0.id == app.id }
		save()
	}

	/// Re-signs the guest with the running Assign's certificate when the copy on disk was signed
	/// with another one, then restarts Assign into it. An encrypted guest or a certificate Assign
	/// doesn't hold is reported here, instead of failing inside dlopen after the restart.
	func launch(_ app: AssignHostedApp, forceResign: Bool = false) {
		Task { await _launch(app, forceResign: forceResign) }
	}

	private func _launch(_ app: AssignHostedApp, forceResign: Bool) async {
		let bundleURL = docs.appendingPathComponent(app.bundlePath)
		guard let exec = Bundle(url: bundleURL)?.executableURL else {
			recordLaunchError(HostError.missingApp.localizedDescription)
			return
		}
		if MachOGuestInspect.isEncrypted(at: exec) {
			recordLaunchError(HostError.encrypted.localizedDescription)
			return
		}
		var current = app
		let hostSerials = AppleIDManager.hostProfileCertificateSerials()
		let hostTeam = hostTeamID()
		let guestTeam = MachOGuestInspect.teamID(at: exec)
		let serialOK = current.signerSerial.map { hostSerials.contains(SerialHex.normalize($0)) } ?? false
		let teamOK = hostTeam == nil || guestTeam == hostTeam
		let schemeOK = current.signScheme == GuestSigning.scheme
		let failedLastTime = appInLastSignatureError()?.id == current.id
		if forceResign || failedLastTime || !serialOK || !teamOK || !schemeOK {
			do {
				status = .localized("Signing with Assign's certificate…")
				let serial = try await sign(bundleAt: bundleURL)
				if let i = apps.firstIndex(where: { $0.id == current.id }) {
					apps[i].signerSerial = serial
					apps[i].signScheme = GuestSigning.scheme
					save()
					current = apps[i]
				}
				status = nil
			} catch {
				status = nil
				recordLaunchError(error.localizedDescription)
				return
			}
		}
		var dict: [String: Any] = ["bundle": current.bundlePath, "data": current.dataPath]
		let method = current.notify ?? "off"
		if method == "cloud" || method == "local", let token = NotificationsManager.shared.token {
			dict["notifyBase"] = NotificationsManager.shared.base
			dict["notifyToken"] = token
			dict["notifyBundleId"] = current.bundleIdentifier
			dict["notifyMethod"] = method
		}
		UserDefaults.standard.set(dict, forKey: "AssignHost.pendingLaunch")
		UserDefaults.standard.synchronize()
		AssignHostRelaunch()
	}

	private func hostTeamID() -> String? {
		guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
			  let data = try? Data(contentsOf: url),
			  let dict = ProvisionPlist.dictionary(from: data)
		else { return nil }
		return ProvisionPlist.teamID(dict)
	}

	/// Launch a hosted app by id (used by the assign://run?id= deep link).
	func launch(id: String) {
		guard let app = apps.first(where: { $0.id == id }) else { return }
		launch(app)
	}

	/// Set an app's notification method, persist it, and register it with Assign Web.
	func setNotify(_ app: AssignHostedApp, method: String) {
		guard let i = apps.firstIndex(where: { $0.id == app.id }) else { return }
		apps[i].notify = method
		save()
		let a = apps[i]
		Task { await NotificationsManager.shared.register(id: a.id, bundleId: a.bundleIdentifier, name: a.name, method: method, click: "assign://run?id=\(a.id)") }
	}
}
