//
//  SignerAppsManager.swift
//  Signer
//
//  Part of Signer (GPL-3.0-or-later).
//  Keeps apps that run inside Signer's own process ("Signer Apps"), so only Signer itself
//  counts toward a free Apple ID's 3 active apps / 10 App IDs per week.
//

import Foundation
import NimbleExtensions
import Zsign

struct SignerHostedApp: Codable, Identifiable, Hashable {
	var id: String
	var name: String
	var bundleIdentifier: String
	var version: String?
	/// Relative to Documents.
	var bundlePath: String
	var dataPath: String
}

@MainActor
final class SignerAppsManager: ObservableObject {
	static let shared = SignerAppsManager()

	@Published private(set) var apps: [SignerHostedApp] = []
	@Published var status: String?

	private let fm = FileManager.default
	private var docs: URL { URL.documentsDirectory }
	private var root: URL { docs.appendingPathComponent("Signer Apps", isDirectory: true) }
	private var indexURL: URL { root.appendingPathComponent("apps.plist") }

	var lastLaunchError: String? { UserDefaults.standard.string(forKey: "SignerHost.lastError") }
	func clearLastError() { UserDefaults.standard.removeObject(forKey: "SignerHost.lastError") }

	private init() { load() }

	private func load() {
		guard let data = try? Data(contentsOf: indexURL),
			  let list = try? PropertyListDecoder().decode([SignerHostedApp].self, from: data)
		else { return }
		apps = list
	}

	private func save() {
		try? fm.createDirectory(at: root, withIntermediateDirectories: true)
		if let data = try? PropertyListEncoder().encode(apps) { try? data.write(to: indexURL) }
	}

	enum HostError: Error, LocalizedError {
		case missingApp, patchFailed(Int32), signFailed, noBundleID
		var errorDescription: String? {
			switch self {
			case .missingApp: return "The imported app's files could not be found."
			case .patchFailed(let c): return "This app's executable can't be prepared for running inside Signer (\(c))."
			case .signFailed: return "Signing the app for Signer failed."
			case .noBundleID: return "Signer has no bundle identifier."
			}
		}
	}

	/// Copies an imported app into Signer Apps, prepares and signs its binary with Signer's own identity.
	func add(_ app: AppInfoPresentable) async throws -> SignerHostedApp {
		guard let source = Storage.shared.getAppDirectory(for: app) else { throw HostError.missingApp }
		let id = app.uuid ?? UUID().uuidString
		let relBundle = "Signer Apps/Apps/\(id)/\(source.lastPathComponent)"
		let relData = "Signer Apps/Data/\(id)"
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
		let rc = SignerHostPatchExecutable(exec.path)
		guard rc == 0 else { throw HostError.patchFailed(rc) }

		try await sign(bundleAt: dest)

		let hosted = SignerHostedApp(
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

	/// Signs with a profile for Signer's own App ID (same team as the running Signer) when an Apple ID is
	/// signed in; otherwise ad-hoc (only useful where the jailbreak relaxes code signing).
	private func sign(bundleAt url: URL) async throws {
		var keyPath = "", provisionPath = "", password = ""
		var adhoc = true
		if AppleIDManager.shared.signedInAppleID != nil {
			guard let hostID = Bundle.main.bundleIdentifier else { throw HostError.noBundleID }
			status = .localized("Getting Signer's signing identity…")
			let identity = try await AppleIDManager.shared.prepareIdentity(originalBundleID: hostID, appName: "Signer", exactIdentifier: true)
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

	func remove(_ app: SignerHostedApp) {
		try? fm.removeItem(at: docs.appendingPathComponent(app.bundlePath).deletingLastPathComponent())
		try? fm.removeItem(at: docs.appendingPathComponent(app.dataPath))
		apps.removeAll { $0.id == app.id }
		save()
	}

	/// Queues the app for Signer's next launch and restarts Signer into it.
	func launch(_ app: SignerHostedApp) {
		UserDefaults.standard.set(["bundle": app.bundlePath, "data": app.dataPath], forKey: "SignerHost.pendingLaunch")
		UserDefaults.standard.synchronize()
		SignerHostRelaunch()
	}
}
