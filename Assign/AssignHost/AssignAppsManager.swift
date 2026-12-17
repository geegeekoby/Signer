//
//  AssignAppsManager.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Keeps apps that run inside Assign's own process ("Assign Apps"), so only Assign itself
//  counts toward a free Apple ID's 3 active apps / 10 App IDs per week.
//

import Foundation
import Security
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
		case hostCertificateIs(host: String, key: String)
		case selfCheckFailed(String)
		var errorDescription: String? {
			switch self {
			case .missingApp: return "The imported app's files could not be found."
			case .patchFailed(let c): return "This app's executable can't be prepared for running inside Assign (\(c))."
			case .signFailed: return "Signing the app for Assign failed."
			case .noBundleID: return "Assign has no bundle identifier."
			case .encrypted: return "This IPA is encrypted (App Store copy). Apps that run inside Assign need a decrypted IPA."
			case .hostCertificateMismatch: return "Assign itself is still signed with a different certificate than the one this iPhone holds, so iOS won't load apps inside it (assign-host-certificate)."
			case .needsAppleID: return "Sign in with the Apple ID that installed Assign before running an app inside it (assign-needs-apple-id)."
			case .hostCertificateIs(let host, let key): return "Assign is running under certificate \(host), but the key on this iPhone belongs to certificate \(key). iOS only loads apps signed with the exact certificate Assign runs under, so Re-sign Assign first (assign-host-certificate)."
			case .selfCheckFailed(let detail): return "Assign signed the app, but the signature it wrote is wrong, so iOS would refuse it (assign-guest-selfcheck). \(detail)"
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
		let hostSerials = Self.hostSigningSerials()
		let signedIn = AppleIDManager.shared.signedInAppleID != nil
		let key = AppleIDManager.shared.savedDevelopmentKey()
		if let hostLeaf = Self.hostFacts().leafSerial, let key, SerialHex.normalize(key.serial) != hostLeaf, signedIn {
			Self.saveDiagnostics(guest: nil, keySerial: key.serial)
			throw HostError.hostCertificateIs(host: hostLeaf, key: SerialHex.normalize(key.serial))
		}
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
			// zsign's signature is refused by iOS 27 at dlopen (errno 1). Re-sign every Mach-O with
			// Apple's own signer from Security.framework, as LiveContainer does. zsign's result stays
			// only if Apple's signer is unavailable, and the Details text then says why.
			status = .localized("Signing with Apple's signer…")
			let note = await appleSign(bundleAt: url, keyPEM: Data(key.pem.utf8), profile: profile)
			UserDefaults.standard.set(note, forKey: Self.signerNoteKey)
			try selfCheck(bundleAt: url, keySerial: key.serial)
			return key.serial
		}
	}

	nonisolated static let signerNoteKey = "AssignHost.signerNote"

	/// Signs every Mach-O in the bundle (deepest first) with Security.framework's SecCodeSigner,
	/// using the certificate from Assign's own profile that matches the key on this iPhone.
	/// - Returns: a line for the Details text saying which signer produced the final signature.
	private func appleSign(bundleAt url: URL, keyPEM: Data, profile: Data) async -> String {
		guard let cert = AssignMatchingCertificateDER(keyPEM, profile) else {
			return "zsign (Apple signer skipped: no certificate in Assign's profile matches the key)"
		}
		let files = machOFiles(in: url)
			.sorted { $0.pathComponents.count == $1.pathComponents.count ? $0.path < $1.path : $0.pathComponents.count > $1.pathComponents.count }
			.map { $0.path }
		let identifier = Bundle.main.bundleIdentifier ?? ""
		let failure: String? = await withCheckedContinuation { cont in
			DispatchQueue.global(qos: .userInitiated).async {
				cont.resume(returning: AssignSecSignFiles(files, keyPEM, cert, identifier))
			}
		}
		if let failure { return "zsign (Apple signer failed: \(failure))" }
		return "Apple signer (Security.framework), \(files.count) file(s)"
	}

	/// The certificate that actually signed the running Assign binary (from its own CMS blob),
	/// falling back to every certificate in its profile when that can't be read.
	nonisolated static func hostSigningSerials() -> [String] {
		if let leaf = hostFacts().leafSerial { return [leaf] }
		return AppleIDManager.hostProfileCertificateSerials()
	}

	nonisolated static func hostFacts() -> SignatureFacts {
		guard let exec = Bundle.main.executableURL else { return SignatureFacts() }
		return SignatureInspector.inspect(exec)
	}

	nonisolated static let diagnosticsKey = "AssignHost.signDiag"

	/// Written into UserDefaults so AssignHost.m can append it to a dlopen failure.
	nonisolated static func saveDiagnostics(guest: SignatureFacts?, keySerial: String?) {
		let host = hostFacts()
		var lines = ["Signature check (Assign \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")):"]
		lines.append("Assign: " + host.summary)
		if let guest { lines.append("App: " + guest.summary) }
		lines.append("Key on iPhone: \(keySerial.map(SerialHex.normalize) ?? "none")")
		lines.append("Profile certs: \(AppleIDManager.hostProfileCertificateSerials().joined(separator: ", "))")
		if let note = UserDefaults.standard.string(forKey: signerNoteKey) { lines.append("Signer: " + note) }
		UserDefaults.standard.set(lines.joined(separator: "\n"), forKey: diagnosticsKey)
	}

	/// Reads back what zsign wrote and checks it against the running Assign before anything is dlopen'd.
	private func selfCheck(bundleAt url: URL, keySerial: String) throws {
		guard let exec = Bundle(url: url)?.executableURL else { throw HostError.missingApp }
		let guest = SignatureInspector.inspect(exec)
		let host = Self.hostFacts()
		Self.saveDiagnostics(guest: guest, keySerial: keySerial)
		var problems: [String] = []
		if guest.cmsBytes == 0 || guest.leafSerial == nil { problems.append("no CMS signature/certificate") }
		if let leaf = guest.leafSerial, leaf != SerialHex.normalize(keySerial) { problems.append("signed by \(leaf), expected \(SerialHex.normalize(keySerial))") }
		if let hostLeaf = host.leafSerial, let leaf = guest.leafSerial, leaf != hostLeaf { problems.append("certificate \(leaf) differs from Assign's \(hostLeaf)") }
		if let hostTeam = host.cdTeam, guest.cdTeam != hostTeam { problems.append("team \(guest.cdTeam ?? "none") differs from Assign's \(hostTeam)") }
		if guest.fileType != 0x6 { problems.append("binary is \(guest.fileTypeName), not a dylib") }
		if let flags = guest.cdFlags, flags & 0x2 != 0 { problems.append("ad-hoc flag set") }
		if !guest.hashTypes.contains(2) { problems.append("no SHA-256 code directory") }
		if !problems.isEmpty {
			throw HostError.selfCheckFailed(problems.joined(separator: "; ") + "\n\n" + (UserDefaults.standard.string(forKey: Self.diagnosticsKey) ?? ""))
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
				// Apple's arm64 page size (16 KiB) in the code directory; the patched zsign reads this.
				if adhoc { unsetenv(GuestSigning.pageSize16Env) } else { setenv(GuestSigning.pageSize16Env, "1", 1) }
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
				unsetenv(GuestSigning.pageSize16Env)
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
	private func machOFiles(in bundle: URL) -> [URL] {
		guard let walker = fm.enumerator(at: bundle, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return [] }
		var files: [URL] = []
		for case let file as URL in walker {
			let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
			guard values?.isRegularFile == true, values?.isSymbolicLink != true, Self.isMachO(file) else { continue }
			files.append(file)
		}
		return files
	}

	private func refreshMachOFiles(in bundle: URL) {
		let files = machOFiles(in: bundle)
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
		let hostSerials = Self.hostSigningSerials()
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
		var dict: [String: Any] = ["id": current.id, "bundle": current.bundlePath, "data": current.dataPath]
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


// MARK: - Signature self-check

/// What the code signature on a Mach-O actually says. Used to sign guests with the exact
/// certificate that signed the running Assign, and to put specifics into the error card.
struct SignatureFacts {
	var fileType: UInt32?
	var cpuSubtype: UInt32?
	var fat = false
	var cdTeam: String?
	var identifier: String?
	var cdFlags: UInt32?
	var execSegFlags: UInt64?
	var hashTypes: [UInt8] = []
	var pageShift: UInt8?
	var cmsBytes = 0
	var entitlementBytes = 0
	var leafSerial: String?
	var leafSubject: String?
	var certCount = 0

	var fileTypeName: String {
		guard let t = fileType else { return "?" }
		switch t {
		case 0x2: return "executable"
		case 0x6: return "dylib"
		default: return String(format: "0x%x", t)
		}
	}

	var hashNames: String {
		if hashTypes.isEmpty { return "none" }
		return hashTypes.map { $0 == 1 ? "sha1" : $0 == 2 ? "sha256" : "type\($0)" }.joined(separator: "+")
	}

	var summary: String {
		let arch: String = {
			guard let s = cpuSubtype else { return "?" }
			return (s & 0xFF) == 2 ? "arm64e" : "arm64"
		}()
		var parts: [String] = []
		parts.append("cert \(leafSerial ?? "none") (\(leafSubject ?? "no CMS certificate"))")
		parts.append("team \(cdTeam ?? "none")")
		parts.append("id \(identifier ?? "?")")
		parts.append("\(fileTypeName) \(arch)\(fat ? " fat" : " thin")")
		parts.append("CDs \(hashNames)")
		let pages = pageShift.map { String((1 << Int($0)) / 1024) + "K" } ?? "?"
		parts.append("pages " + pages)
		parts.append("CMS \(cmsBytes) B, \(certCount) certs")
		parts.append(String(format: "flags 0x%x execSeg 0x%llx", cdFlags ?? 0, execSegFlags ?? 0))
		parts.append("entitlements \(entitlementBytes) B")
		return parts.joined(separator: ", ")
	}
}

enum SignatureInspector {
	static func inspect(_ url: URL) -> SignatureFacts {
		var facts = SignatureFacts()
		guard let fh = try? FileHandle(forReadingFrom: url) else { return facts }
		defer { try? fh.close() }
		let size = (try? fh.seekToEnd()) ?? 0
		func read(_ off: UInt64, _ count: Int) -> Data {
			guard off < size, count > 0 else { return Data() }
			try? fh.seek(toOffset: off)
			return (try? fh.read(upToCount: count)) ?? Data()
		}
		let head = read(0, 4096)
		guard head.count >= 32 else { return facts }
		var sliceOff: UInt64 = 0
		let magicBE = be32(head, 0)
		if magicBE == 0xCAFEBABE {
			facts.fat = true
			let n = be32(head, 4)
			var chosen: UInt64?
			for i in 0..<Int(min(n, 16)) {
				let at = 8 + i * 20
				guard at + 20 <= head.count else { break }
				if be32(head, at) == 0x0100000C {
					let off = UInt64(be32(head, at + 8))
					// Prefer plain arm64 over arm64e.
					if chosen == nil || (be32(head, at + 4) & 0xFF) != 2 { chosen = off }
				}
			}
			guard let c = chosen else { return facts }
			sliceOff = c
		}
		let hdr = read(sliceOff, 64 * 1024)
		guard hdr.count >= 32, le32(hdr, 0) == 0xFEEDFACF else { return facts }
		facts.cpuSubtype = le32(hdr, 8)
		facts.fileType = le32(hdr, 12)
		let ncmds = Int(le32(hdr, 16))
		var off = 32
		var csOff: UInt64 = 0, csSize: UInt64 = 0
		for _ in 0..<ncmds {
			guard off + 8 <= hdr.count else { break }
			let cmd = le32(hdr, off), cmdsize = Int(le32(hdr, off + 4))
			if cmdsize < 8 { break }
			if cmd == 0x1D, off + 16 <= hdr.count {
				csOff = UInt64(le32(hdr, off + 8))
				csSize = UInt64(le32(hdr, off + 12))
			}
			off += cmdsize
		}
		guard csSize >= 12 else { return facts }
		let blob = read(sliceOff + csOff, Int(min(csSize, 4 * 1024 * 1024)))
		guard blob.count >= 12, be32(blob, 0) == 0xFADE0CC0 else { return facts }
		let count = Int(be32(blob, 8))
		for i in 0..<min(count, 64) {
			let at = 12 + i * 8
			guard at + 8 <= blob.count else { break }
			let type = be32(blob, at)
			let start = Int(be32(blob, at + 4))
			guard start + 8 <= blob.count else { continue }
			let length = Int(be32(blob, start + 4))
			if type == 0 || (type >= 0x1000 && type < 0x1005) {
				guard start + 44 <= blob.count, be32(blob, start) == 0xFADE0C02 else { continue }
				facts.hashTypes.append(blob[blob.startIndex + start + 37])
				if type == 0 {
					let version = be32(blob, start + 8)
					facts.cdFlags = be32(blob, start + 12)
					facts.pageShift = blob[blob.startIndex + start + 39]
					facts.identifier = cString(blob, start + Int(be32(blob, start + 20)))
					if version >= 0x20200, start + 52 <= blob.count {
						let t = Int(be32(blob, start + 48))
						if t > 0 { facts.cdTeam = cString(blob, start + t) }
					}
					if version >= 0x20400, start + 88 <= blob.count {
						facts.execSegFlags = (UInt64(be32(blob, start + 80)) << 32) | UInt64(be32(blob, start + 84))
					}
				}
			} else if type == 5 {
				// An empty <dict/> plist is ~200 bytes, so only count real content.
				facts.entitlementBytes = max(0, length - 8)
			} else if type == 0x10000 {
				facts.cmsBytes = max(0, length - 8)
				let end = min(blob.count, start + length)
				if end > start + 8 { readCerts(Data(blob[(blob.startIndex + start + 8)..<(blob.startIndex + end)]), into: &facts) }
			}
		}
		return facts
	}

	private static func readCerts(_ der: Data, into facts: inout SignatureFacts) {
		let bytes = [UInt8](der)
		var seen = Set<String>()
		var i = 0
		while i + 4 < bytes.count {
			if bytes[i] == 0x30 && bytes[i + 1] == 0x82 {
				let len = 4 + (Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]))
				if len > 300, i + len <= bytes.count,
				   let cert = SecCertificateCreateWithData(nil, Data(bytes[i..<(i + len)]) as CFData) {
					let serialData = SecCertificateCopySerialNumberData(cert, nil) as Data?
					let serial = SerialHex.normalize(serialData.map { $0.map { String(format: "%02X", $0) }.joined() } ?? "")
					if !seen.contains(serial) {
						seen.insert(serial)
						facts.certCount += 1
						let subject = (SecCertificateCopySubjectSummary(cert) as String?) ?? ""
						let isCA = subject.contains("Certification Authority") || subject.contains("Apple Root") || subject.contains("Worldwide")
						if !isCA && facts.leafSerial == nil {
							facts.leafSerial = serial
							facts.leafSubject = subject
						}
					}
					i += len
					continue
				}
			}
			i += 1
		}
	}

	private static func cString(_ d: Data, _ at: Int) -> String? {
		guard at > 0, at < d.count else { return nil }
		var out: [UInt8] = []
		var i = at
		while i < d.count && out.count < 256 {
			let b = d[d.startIndex + i]
			if b == 0 { break }
			out.append(b)
			i += 1
		}
		return out.isEmpty ? nil : String(bytes: out, encoding: .utf8)
	}

	private static func be32(_ d: Data, _ o: Int) -> UInt32 {
		guard o >= 0, o + 4 <= d.count else { return 0 }
		let i = d.startIndex + o
		return UInt32(d[i]) << 24 | UInt32(d[i + 1]) << 16 | UInt32(d[i + 2]) << 8 | UInt32(d[i + 3])
	}

	private static func le32(_ d: Data, _ o: Int) -> UInt32 {
		guard o >= 0, o + 4 <= d.count else { return 0 }
		let i = d.startIndex + o
		return UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24
	}
}

