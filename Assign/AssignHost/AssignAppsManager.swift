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
}

@MainActor
final class AssignAppsManager: ObservableObject {
	static let shared = AssignAppsManager()

	@Published private(set) var apps: [AssignHostedApp] = []
	@Published var status: String?

	private let fm = FileManager.default
	private var docs: URL { URL.documentsDirectory }
	private var root: URL { docs.appendingPathComponent("Assign Apps", isDirectory: true) }
	private var indexURL: URL { root.appendingPathComponent("apps.plist") }

	var lastLaunchError: String? { UserDefaults.standard.string(forKey: "AssignHost.lastError") }
	func clearLastError() { UserDefaults.standard.removeObject(forKey: "AssignHost.lastError"); UserDefaults.standard.removeObject(forKey: Self.errorSerialsKey) }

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

	private init() { load() }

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
		case missingApp, patchFailed(Int32), signFailed, noBundleID, encrypted, hostCertificateMismatch
		var errorDescription: String? {
			switch self {
			case .missingApp: return "The imported app's files could not be found."
			case .patchFailed(let c): return "This app's executable can't be prepared for running inside Assign (\(c))."
			case .signFailed: return "Signing the app for Assign failed."
			case .noBundleID: return "Assign has no bundle identifier."
			case .encrypted: return "This IPA is encrypted (App Store copy). Apps that run inside Assign need a decrypted IPA."
			case .hostCertificateMismatch: return "Assign itself is still signed with the computer installer's certificate, not the one this iPhone signs apps with, so iOS won't load apps inside it (assign-host-certificate)."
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
		let rc = AssignHostPatchExecutable(exec.path)
		guard rc != -20 else { throw HostError.encrypted }
		guard rc == 0 else { throw HostError.patchFailed(rc) }

		try await sign(bundleAt: dest)

		let hosted = AssignHostedApp(
			id: id,
			name: app.name ?? source.deletingPathExtension().lastPathComponent,
			bundleIdentifier: app.identifier ?? "",
			version: app.version,
			bundlePath: relBundle,
			dataPath: relData
		)
		apps.removeAll { $0.id == id }
		apps.append(hosted)
		save()
		status = nil
		return hosted
	}

	/// Signs with a profile for Assign's own App ID (same team as the running Assign) when an Apple ID is
	/// signed in; otherwise ad-hoc (only useful where the jailbreak relaxes code signing).
	private func sign(bundleAt url: URL) async throws {
		var keyPath = "", provisionPath = "", password = ""
		var adhoc = true
		if AppleIDManager.shared.signedInAppleID != nil {
			guard let hostID = Bundle.main.bundleIdentifier else { throw HostError.noBundleID }
			status = .localized("Getting Assign's signing identity…")
			let identity = try await AppleIDManager.shared.prepareIdentity(originalBundleID: hostID, appName: "Assign", exactIdentifier: true)
			// iOS only lets a process load code signed with a certificate listed in its own profile. Assign
			// installed by the computer installer carries that computer's certificate, not this iPhone's.
			let hostSerials = AppleIDManager.hostProfileCertificateSerials()
			if let serial = identity.certificateSerial, !hostSerials.isEmpty, !hostSerials.contains(serial) {
				throw HostError.hostCertificateMismatch
			}
			keyPath = Storage.shared.getFile(.certificate, from: identity.certificate)?.path ?? ""
			provisionPath = Storage.shared.getFile(.provision, from: identity.certificate)?.path ?? ""
			password = identity.certificate.password ?? ""
			adhoc = false
		}
		status = .localized("Signing…")
		let path = url.path
		let ok: Bool = await withCheckedContinuation { cont in
			DispatchQueue.global(qos: .userInitiated).async {
				var success = false
				_ = Zsign.sign(
					appPath: path,
					provisionPath: provisionPath,
					p12Path: keyPath,
					p12Password: password,
					adhoc: adhoc,
					removeProvision: true,
					completion: { success = $0 }
				)
				cont.resume(returning: success)
			}
		}
		guard ok else { throw HostError.signFailed }
	}

	func remove(_ app: AssignHostedApp) {
		try? fm.removeItem(at: docs.appendingPathComponent(app.bundlePath).deletingLastPathComponent())
		try? fm.removeItem(at: docs.appendingPathComponent(app.dataPath))
		apps.removeAll { $0.id == app.id }
		save()
	}

	/// Queues the app for Assign's next launch and restarts Assign into it.
	func launch(_ app: AssignHostedApp) {
		var dict: [String: Any] = ["bundle": app.bundlePath, "data": app.dataPath]
		let method = app.notify ?? "off"
		if method == "cloud" || method == "local", let token = NotificationsManager.shared.token {
			dict["notifyBase"] = NotificationsManager.shared.base
			dict["notifyToken"] = token
			dict["notifyBundleId"] = app.bundleIdentifier
			dict["notifyMethod"] = method
		}
		UserDefaults.standard.set(dict, forKey: "AssignHost.pendingLaunch")
		UserDefaults.standard.synchronize()
		AssignHostRelaunch()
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
