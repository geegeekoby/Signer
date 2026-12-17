//
//  DirectInstallManager.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  "Install on this iPhone": pairing, loopback VPN check, AFC + installation_proxy install
//  through idevice, and the 7-day refresh list for apps signed with a free Apple ID.
//

import Foundation
import SwiftUI
import CoreData
import UIKit
import UserNotifications
import IDeviceSwift
import Zip
import NimbleExtensions

private final class _BackgroundTaskBox { var id: UIBackgroundTaskIdentifier = .invalid }

struct DirectRefreshRecord: Codable, Identifiable, Equatable {
	var id: String { bundleIdentifier }
	/// Bundle ID as installed (with the team suffix on free accounts).
	var bundleIdentifier: String
	/// Bundle ID of the original IPA in the Library.
	var originalIdentifier: String
	var name: String
	var sourceUUID: String?
	var installedAt: Date
	var isAssign: Bool = false

	var expiresAt: Date { installedAt.addingTimeInterval(7 * 24 * 3600) }
}

@MainActor
final class DirectInstallManager: ObservableObject {
	static let shared = DirectInstallManager()

	@AppStorage("Assign.direct.developerModeConfirmed") var developerModeConfirmed = false
	/// Set once an install has gone through (or every step was seen done). While true, setup screens are skipped.
	/// Cleared only when the pairing is rejected, Developer Mode is off, or the user taps "Redo install setup".
	@AppStorage("Assign.direct.setupComplete") var setupComplete = false
	@Published private(set) var vpn = LoopbackVPNStatus(tunnelInterfaceUp: false, lockdownReachable: false, interfaceName: nil)
	@Published private(set) var pairedDeviceName: String?
	@Published private(set) var records: [DirectRefreshRecord] = []
	@Published var pairingCode: String?
	@Published var pairingStatus: String?
	@Published var isPairing = false
	@Published var refreshStatus: String?

	private var _host: SelfPairingHost?
	private let _recordsKey = "Assign.direct.refreshRecords"

	private init() {
		if let data = UserDefaults.standard.data(forKey: _recordsKey),
		   let list = try? JSONDecoder().decode([DirectRefreshRecord].self, from: data) {
			records = list
		}
		pairedDeviceName = UserDefaults.standard.string(forKey: "Assign.direct.pairedName")
	}

	// MARK: State
	@Published private(set) var hasPairing: Bool = HeartbeatManager.shared.hasAnyPairing
	func updatePairingState() { hasPairing = HeartbeatManager.shared.hasAnyPairing }
	var pairingKind: String {
		if HeartbeatManager.shared.isRsd { return .localized("Remote pairing (paired on this iPhone)") }
		if FileManager.default.fileExists(atPath: HeartbeatManager.pairingFile()) { return .localized("Imported pairing file") }
		return .localized("Not paired")
	}
	var isReady: Bool { hasPairing && (setupComplete || vpn.isReady) }

	/// Called after a successful install or when every setup step is seen done.
	func markSetupComplete() {
		developerModeConfirmed = true
		if !setupComplete { setupComplete = true; objectWillChange.send() }
	}

	/// Called when an install fails in a way setup would fix. Re-opens only what actually went wrong.
	func noteInstallFailure(_ raw: String) {
		let e = raw.lowercased()
		let pairing = e.contains("invalidhost") || e.contains("pairing") || e.contains("pair record") || e.contains("could not open afc") || ((e.contains("brokenpipe") || e.contains("broken pipe")) && e.contains("secure session"))
		// "Developer Mode is still enabled" is a checklist line on a connection error, not a detection that it is off.
		let devMode = e.contains("developermodenotenabled") || e.contains("developer mode is off")
		let tunnel = e.contains("brokenpipe") || e.contains("broken pipe") || e.contains("afc") || e.contains("timed out") || e.contains("operation timeout") || e.contains("couldn't open a connection") || e.contains("could not connect")
		if devMode { developerModeConfirmed = false }
		if pairing || devMode || tunnel { setupComplete = false; objectWillChange.send() }
	}

	/// Settings › Redo install setup.
	func redoSetup() {
		setupComplete = false
		developerModeConfirmed = false
		objectWillChange.send()
		refreshVPN()
	}


	func refreshVPN() {
		WireGuardLoopback.shared.ensureRunning()
		Task.detached {
			let status = LoopbackVPN.check()
			await MainActor.run {
				self.vpn = status
				if self.hasPairing && status.isReady && self.developerModeConfirmed { self.markSetupComplete() }
			}
		}
	}

	/// Checks the loopback VPN now and returns the result.
	func checkVPNNow() async -> LoopbackVPNStatus {
		WireGuardLoopback.shared.ensureRunning()
		let status = await Task.detached { LoopbackVPN.check() }.value
		vpn = status
		if hasPairing && status.isReady && developerModeConfirmed { markSetupComplete() }
		WireGuardLoopback.shared.refreshStats()
		return status
	}

	// MARK: Pairing (iOS 27 self-pairing)
	func startSelfPairing() {
		guard !isPairing else { return }
		isPairing = true
		pairingCode = nil
		pairingStatus = .localized("Getting ready…")
		let host = SelfPairingHost()
		host.onPin = { [weak self] pin in self?.pairingCode = pin }
		host.onStatus = { [weak self] s in
			DispatchQueue.main.async {
				switch s {
				case "Waiting for iPhone": self?.pairingStatus = .localized("Waiting. Open Settings › Privacy & Security › Developer Mode and tap Pair with… then choose Assign.")
				case "iPhone connected": self?.pairingStatus = .localized("iPhone found. Type the code below when Settings asks.")
				default: self?.pairingStatus = s
				}
			}
		}
		_host = host
		let path = HeartbeatManager.rpPairingFile()
		let name = "Assign on " + UIDevice.current.name
		Task {
			do {
				let result = try await host.run(hostName: name, savingTo: path)
				self.pairedDeviceName = result.deviceName.isEmpty ? UIDevice.current.name : result.deviceName
				UserDefaults.standard.set(self.pairedDeviceName, forKey: "Assign.direct.pairedName")
				if !result.udid.isEmpty, DeviceUDID.isPlausible(result.udid), DeviceUDID.manual == nil {
					UserDefaults.standard.set(result.udid, forKey: "Assign.direct.pairedUDID")
				}
				self.pairingStatus = .localized("Paired with %@.", arguments: self.pairedDeviceName ?? "")
			} catch is CancellationError {
				self.pairingStatus = nil
			} catch {
				self.pairingStatus = .localized("Pairing didn't finish: %@", arguments: error.localizedDescription)
			}
			self.pairingCode = nil
			self.isPairing = false
			self._host = nil
			self.updatePairingState()
		}
	}

	func cancelSelfPairing() {
		_host?.cancel()
	}

	/// Imports a pairing file. RemotePairing records go to rpPairingFile.plist; classic lockdown
	/// pairing files (jitterbugpair, idevice_pair, iloader) go to pairingFile.plist.
	func importPairingFile(_ url: URL) throws {
		let access = url.startAccessingSecurityScopedResource()
		defer { if access { url.stopAccessingSecurityScopedResource() } }
		let data = try Data(contentsOf: url)
		guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
			throw DirectInstallError.message(.localized("That file isn't a pairing file."))
		}
		let isLockdown = dict["HostCertificate"] != nil || dict["DeviceCertificate"] != nil || dict["HostPrivateKey"] != nil
		let fm = FileManager.default
		if isLockdown {
			try? fm.removeItem(atPath: HeartbeatManager.pairingFile())
			try data.write(to: URL(fileURLWithPath: HeartbeatManager.pairingFile()))
			// Prefer the imported file over an old remote-pairing record.
			try? fm.removeItem(atPath: HeartbeatManager.rpPairingFile())
			HeartbeatManager.shared.start(true)
		} else {
			try? fm.removeItem(atPath: HeartbeatManager.rpPairingFile())
			try data.write(to: URL(fileURLWithPath: HeartbeatManager.rpPairingFile()))
		}
		updatePairingState()
	}

	func forgetPairing() {
		try? FileManager.default.removeItem(atPath: HeartbeatManager.rpPairingFile())
		try? FileManager.default.removeItem(atPath: HeartbeatManager.pairingFile())
		UserDefaults.standard.removeObject(forKey: "Assign.direct.pairedName")
		pairedDeviceName = nil
		updatePairingState()
	}

	// MARK: Install
	/// Archives a signed app and installs it with installation_proxy. Throws DirectInstallError with installd details.
	func install(_ app: AppInfoPresentable, viewModel: InstallerStatusViewModel) async throws {
		let vpn = await checkVPNNow()
		updatePairingState()
		if let blocker = ReinstallGate.blocker(paired: hasPairing, vpnReady: vpn.isReady) {
			throw DirectInstallError.message(ReinstallGate.message(blocker))
		}
		// Keep the WireGuard responder (and the upload) alive if the user leaves Assign mid-install.
		WireGuardLoopback.shared.ensureRunning()
		let bg = _BackgroundTaskBox()
		bg.id = UIApplication.shared.beginBackgroundTask(withName: "AssignInstall") {
			UIApplication.shared.endBackgroundTask(bg.id)
			bg.id = .invalid
		}
		defer { if bg.id != .invalid { UIApplication.shared.endBackgroundTask(bg.id) } }
		if HeartbeatManager.shared.isRsd {
			HeartbeatManager.shared.extraRsdPorts = await RemotePairingPortFinder.find()
		}
		let handler = ArchiveHandler(app: app, viewModel: viewModel)
		try await handler.move()
		let packageURL = try await handler.archive()
		let proxy = InstallationProxy(viewModel: viewModel)
		try await proxy.install(at: packageURL, suspend: app.identifier == Bundle.main.bundleIdentifier)
		markSetupComplete()
	}

	// MARK: Refresh list
	func remember(_ record: DirectRefreshRecord) {
		records.removeAll { $0.bundleIdentifier == record.bundleIdentifier }
		records.append(record)
		_save()
		_scheduleReminder(for: record)
	}

	func forget(_ record: DirectRefreshRecord) {
		records.removeAll { $0 == record }
		_save()
		UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["Assign.refresh." + record.bundleIdentifier])
	}

	var dueSoon: [DirectRefreshRecord] {
		records.filter { $0.expiresAt.timeIntervalSinceNow < 2 * 24 * 3600 }
	}

	private func _save() {
		if let data = try? JSONEncoder().encode(records) {
			UserDefaults.standard.set(data, forKey: _recordsKey)
		}
	}

	private func _scheduleReminder(for record: DirectRefreshRecord) {
		let center = UNUserNotificationCenter.current()
		center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
			guard granted else { return }
			let fire = record.expiresAt.addingTimeInterval(-24 * 3600)
			guard fire > Date() else { return }
			let content = UNMutableNotificationContent()
			content.title = String.localized("Refresh %@", arguments: record.name)
			content.body = String.localized("It stops opening in about a day. Turn on the WireGuard tunnel “Assign” (or your loopback VPN) and open Assign to refresh.")
			let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
			let request = UNNotificationRequest(
				identifier: "Assign.refresh." + record.bundleIdentifier,
				content: content,
				trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
			)
			center.add(request)
		}
	}

	// MARK: Sign with Apple ID + install
	/// Signs a Library app with the signed-in Apple ID and installs it on this iPhone.
	func signWithAppleIDAndInstall(_ app: AppInfoPresentable, isAssign: Bool = false, viewModel: InstallerStatusViewModel, notifyMethod: String = "off", freeAccountCompatibility: Bool? = nil) async throws {
		guard var original = app.identifier else { throw AppleIDError.parse("bundle identifier") }
		// Updating or refreshing Assign must replace the copy that's installed, so sign it with exactly the
		// running bundle ID (which may carry the team suffix), not the published IPA's plain ID.
		if isAssign, let running = Bundle.main.bundleIdentifier, !running.isEmpty { original = running }
		let appleID = AppleIDManager.shared
		let kept = isAssign ? nil : NormalSignPlan.shared.normalKept(bundleId: original)
		let companions = isAssign ? [:] : BundleEntitlements.companions(app: app, kept: kept)
		let identity = try await appleID.prepareIdentity(
			originalBundleID: original,
			appName: app.name ?? "App",
			exactIdentifier: isAssign,
			replacingHost: isAssign,
			companions: companions
		)
		var options = OptionsManager.shared.options
		options.appIdentifier = identity.bundleIdentifier
		options.signingOption = .default
		// Embed Apple's profile. Signing rewrites keychain groups, and any app groups or iCloud
		// containers the profile actually lists, so they match this team and bundle ID.
		options.removeProvisioning = false
		options.mergeEntitlements = false
		options.appEntitlementsFile = nil
		options.freeAccountCompatibility = isAssign ? false : (freeAccountCompatibility ?? identity.isFreeTeam)
		options.post_installAppAfterSigned = false
		let normal = appleID.applyExtensionChoice(bundleId: original, app: app, isFreeTeam: identity.isFreeTeam, options: &options)
		if normal, !isAssign, let kept = NormalSignPlan.shared.normalKept(bundleId: original) {
			try await appleID.prepareExtensionProfiles(originalBundleID: original, signedBundleID: identity.bundleIdentifier, kept: kept, companions: companions)
		}
		NotificationsManager.shared.prepareSign(method: isAssign ? "off" : notifyMethod, bundleId: original, name: app.name)
		appleID.status = .localized("Signing…")
		try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
			FR.signPackageFile(app, using: options, icon: nil, certificate: identity.certificate) { error in
				if let error { cont.resume(throwing: error) } else { cont.resume() }
			}
		}
		appleID.status = nil
		guard let signed = _newestSigned(identifier: identity.bundleIdentifier) else {
			throw DirectInstallError.message(.localized("Signing finished but Assign couldn't find the signed copy."))
		}
		let previous = records.first(where: { $0.bundleIdentifier == identity.bundleIdentifier })
		let fresh = DirectRefreshRecord(
			bundleIdentifier: identity.bundleIdentifier,
			originalIdentifier: original,
			name: app.name ?? identity.bundleIdentifier,
			sourceUUID: app.isSigned ? nil : app.uuid,
			installedAt: Date(),
			isAssign: isAssign
		)
		// Assign can be closed by iOS part-way through replacing itself, so record it first and undo on failure.
		remember(fresh)
		do {
			try await install(signed, viewModel: viewModel)
		} catch {
			if let previous { remember(previous) } else { forget(fresh) }
			throw error
		}
		if !isAssign { NotificationsManager.rememberChoice(bundleId: original, method: notifyMethod) }
		if !isAssign, notifyMethod != "off" {
			NotificationsManager.shared.recordSigned(bundleId: original, name: app.name ?? original, method: notifyMethod)
		}
	}

	/// Re-signs and reinstalls one remembered app.
	func refresh(_ record: DirectRefreshRecord, viewModel: InstallerStatusViewModel) async throws {
		if record.isAssign {
			try await refreshAssign(viewModel: viewModel)
			return
		}
		guard let source = _imported(uuid: record.sourceUUID, identifier: record.originalIdentifier) else {
			throw DirectInstallError.message(.localized("The original IPA for %@ isn't in your Library any more. Import it again, then use Sign & install on this iPhone.", arguments: record.name))
		}
		try await signWithAppleIDAndInstall(source, viewModel: viewModel)
	}

	/// Packs the running copy of Assign into an IPA, re-signs it with a fresh 7-day profile and reinstalls it.
	/// iOS closes Assign while it replaces itself; open it again afterwards.
	func refreshAssign(viewModel: InstallerStatusViewModel) async throws {
		try await _reinstallAssign(from: nil, viewModel: viewModel)
	}

	/// Downloads the published Assign.ipa, then signs it with the signed-in Apple ID (same bundle ID and
	/// entitlements as the running copy, so data survives) and installs it over the current copy.
	/// iOS closes Assign when the install finishes; open it again afterwards.
	func updateAssign(_ release: AssignRelease, viewModel: InstallerStatusViewModel) async throws {
		guard let url = URL(string: release.ipa), url.scheme == "https" else {
			throw DirectInstallError.message(.localized("The update address isn't valid."))
		}
		try await _reinstallAssign(from: url, viewModel: viewModel)
	}

	private func _reinstallAssign(from remote: URL?, viewModel: InstallerStatusViewModel) async throws {
		refreshStatus = .localized("Checking the connection to this iPhone…")
		defer { refreshStatus = nil }
		// Sign only after the phone can actually be installed to. Otherwise Assign signs, the
		// install never starts, and the screen stays where it was with no error.
		let vpn = await checkVPNNow()
		updatePairingState()
		if let blocker = ReinstallGate.blocker(paired: hasPairing, vpnReady: vpn.isReady) {
			throw DirectInstallError.message(ReinstallGate.message(blocker))
		}
		refreshStatus = remote == nil ? .localized("Packing Assign…") : .localized("Downloading the update…")
		let fm = FileManager.default
		let work = fm.temporaryDirectory.appendingPathComponent("AssignSelf_\(UUID().uuidString)", isDirectory: true)
		try fm.createDirectory(at: work, withIntermediateDirectories: true)
		let ipa = work.appendingPathComponent("Assign.ipa")
		if let remote {
			var req = URLRequest(url: remote)
			req.cachePolicy = .reloadIgnoringLocalCacheData
			let (tmp, resp) = try await URLSession.shared.download(for: req)
			guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
				throw DirectInstallError.message(.localized("Couldn't download the update (the server answered %lld). Try again in a minute.", arguments: (resp as? HTTPURLResponse)?.statusCode ?? 0))
			}
			let size = (try? fm.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0
			guard size > 1_000_000 else {
				throw DirectInstallError.message(.localized("The downloaded update looks incomplete. Try again."))
			}
			try fm.moveItem(at: tmp, to: ipa)
		} else {
			let payload = work.appendingPathComponent("Payload", isDirectory: true)
			try fm.createDirectory(at: payload, withIntermediateDirectories: true)
			try fm.copyItem(at: Bundle.main.bundleURL, to: payload.appendingPathComponent("Assign.app"))
			try Zip.zipFiles(paths: [payload], zipFilePath: ipa, password: nil, progress: nil)
		}
		// The copy on this iPhone can have a different bundle ID from the published IPA: the Windows
		// installer signs Assign as com.geegeekoby.assign.<TEAMID>. Remember what was in the Library
		// before importing so the new copy can be found by its own record, whatever its identifier.
		let known = Set(_allImported().compactMap { $0.uuid })
		let started = Date()
		let ipaIdentifier = Self._ipaBundleIdentifier(ipa)
		let importError: Error? = await withCheckedContinuation { (cont: CheckedContinuation<Error?, Never>) in
			FR.handlePackageFile(ipa) { error in cont.resume(returning: error) }
		}
		try? fm.removeItem(at: work)
		if let importError { throw importError }
		guard let imported = await _awaitImportedAssignCopy(notIn: known, since: started, ipaIdentifier: ipaIdentifier) else {
			throw DirectInstallError.message(.localized("Couldn't add Assign's own copy to the Library."))
		}
		do {
			try await signWithAppleIDAndInstall(imported, isAssign: true, viewModel: viewModel)
		} catch {
			_removeImportedAssignCopies(Self._assignIdentifiers(ipaIdentifier: ipaIdentifier), keeping: nil)
			throw error
		}
		// Keep the Library tidy: drop this copy and any earlier Assign copies left by updates or refreshes.
		_removeImportedAssignCopies(Self._assignIdentifiers(ipaIdentifier: ipaIdentifier), keeping: nil)
	}

	/// Waits (up to ~5 s) for the Imported record the self-update import just created.
	private func _awaitImportedAssignCopy(notIn known: Set<String>, since started: Date, ipaIdentifier: String?) async -> Imported? {
		let ids = Self._assignIdentifiers(ipaIdentifier: ipaIdentifier)
		for attempt in 0..<20 {
			Storage.shared.container.viewContext.processPendingChanges()
			let fresh = _allImported().filter { app in
				guard let uuid = app.uuid else { return false }
				return !known.contains(uuid)
			}
			// Prefer a new record whose identifier is Assign's (running ID, published ID, or either with a team suffix).
			if let match = fresh.first(where: { app in
				guard let id = app.identifier else { return false }
				return ids.contains(id) || ids.contains(where: { id.hasPrefix($0 + ".") })
			}) { return match }
			// Otherwise the newest record created by this import.
			if let newest = fresh.first(where: { ($0.date ?? .distantPast) >= started.addingTimeInterval(-5) }) ?? fresh.first {
				return newest
			}
			if attempt < 19 { try? await Task.sleep(nanoseconds: 250_000_000) }
		}
		return nil
	}

	/// Bundle IDs that identify Assign: the running copy's and the published IPA's.
	private static func _assignIdentifiers(ipaIdentifier: String?) -> Set<String> {
		var ids: Set<String> = ["com.geegeekoby.assign"]
		if let running = Bundle.main.bundleIdentifier, !running.isEmpty { ids.insert(running) }
		if let ipaIdentifier, !ipaIdentifier.isEmpty { ids.insert(ipaIdentifier) }
		return ids
	}

	/// Reads CFBundleIdentifier from Payload/*.app/Info.plist inside an IPA.
	private static func _ipaBundleIdentifier(_ ipa: URL) -> String? {
		let fm = FileManager.default
		let dir = fm.temporaryDirectory.appendingPathComponent("AssignID_" + UUID().uuidString, isDirectory: true)
		defer { try? fm.removeItem(at: dir) }
		guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
			  (try? Zip.unzipFile(ipa, destination: dir, overwrite: true, password: nil, progress: nil)) != nil,
			  let payload = try? fm.contentsOfDirectory(at: dir.appendingPathComponent("Payload"), includingPropertiesForKeys: nil),
			  let app = payload.first(where: { $0.pathExtension == "app" }),
			  let info = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")) as? [String: Any]
		else { return nil }
		return info["CFBundleIdentifier"] as? String
	}

	private func _allImported() -> [Imported] {
		let request = NSFetchRequest<Imported>(entityName: "Imported")
		request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
		return (try? Storage.shared.container.viewContext.fetch(request)) ?? []
	}

	/// Deletes imported Assign copies (and their files) from the Library, except the one kept.
	private func _removeImportedAssignCopies(_ ids: Set<String>, keeping: String?) {
		for app in _allImported() {
			guard let id = app.identifier, app.uuid != keeping else { continue }
			if ids.contains(id) || ids.contains(where: { id.hasPrefix($0 + ".") }) {
				Storage.shared.deleteApp(for: app)
			}
		}
	}

	// MARK: Storage lookups
	private func _newestSigned(identifier: String) -> Signed? {
		let request = NSFetchRequest<Signed>(entityName: "Signed")
		request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
		let all = (try? Storage.shared.container.viewContext.fetch(request)) ?? []
		return all.first { $0.identifier == identifier } ?? all.first
	}

	private func _imported(uuid: String?, identifier: String) -> Imported? {
		let request = NSFetchRequest<Imported>(entityName: "Imported")
		request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
		let all = (try? Storage.shared.container.viewContext.fetch(request)) ?? []
		if let uuid, let match = all.first(where: { $0.uuid == uuid }) { return match }
		return all.first { $0.identifier == identifier }
	}
}
