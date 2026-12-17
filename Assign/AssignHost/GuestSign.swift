//
//  GuestSign.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Decides how an app that runs inside Assign is signed, and whether Assign can
//  reinstall itself. No UIKit, so the self-test can compile this file alone.
//
//  iOS only maps a Mach-O into a process when that Mach-O is signed by a certificate
//  listed in the process's own provisioning profile, with that profile's team ID.
//  Assign's signer (zsign) writes those entitlements only onto MH_EXECUTE binaries.
//  A guest is turned into an MH_DYLIB before it is signed, so without
//  ASSIGN_SIGN_DYLIB_ENTITLEMENTS the signature carries an empty entitlement blob
//  and dlopen fails with "code signature invalid". The certificate also has to be
//  the one in the running Assign, not a newer development certificate the phone
//  made for the same team.
//

import Foundation

enum SerialHex {
	/// Upper-case hex without leading zeros, so Apple's serial strings and certificate serial bytes compare equal.
	static func normalize(_ hex: String) -> String {
		let up = hex.uppercased().filter { $0.isHexDigit }
		let trimmed = String(up.drop(while: { $0 == "0" }))
		return trimmed.isEmpty ? "0" : trimmed
	}
}

/// What to do with one guest before it is dlopen'd.
enum GuestSignDecision: Equatable {
	/// Sign with the private key whose certificate is in the running Assign's profile,
	/// and with that profile's entitlements.
	case signWithHost
	/// The phone's key is a different certificate. Do not sign the guest with it.
	/// Assign has to be re-signed and reinstalled first.
	case needsHostResign
	/// A profile is present but nobody is signed in, so there is no key to match it.
	case needsAppleID
	/// No embedded profile (the jailbreak build). Ad-hoc is the only signature available.
	case adhoc
	case encrypted
}

enum GuestSignPlan {
	static func decide(encrypted: Bool, signedIn: Bool, keySerial: String?, hostSerials: [String]) -> GuestSignDecision {
		if encrypted { return .encrypted }
		let host = hostSerials.map(SerialHex.normalize)
		if host.isEmpty {
			// Nothing to match against. A signed-in key still isn't the host's identity.
			return (signedIn && keySerial != nil) ? .needsHostResign : .adhoc
		}
		guard signedIn, let keySerial else { return .needsAppleID }
		if host.contains(SerialHex.normalize(keySerial)) { return .signWithHost }
		return .needsHostResign
	}
}

enum HostCertPolicy {
	/// Development certificates Assign may revoke to free a slot on a free account.
	/// The certificate inside the running Assign is left alone, except when Re-sign Assign
	/// is about to install a replacement signed with the new certificate (`replacingHost`).
	/// The Windows installer names its certificate machine "AssignInstaller", which starts
	/// with "Assign", so a name prefix alone would revoke the copy that is open.
	static func revocableSerials(
		certs: [(serial: String, machineName: String?)],
		hostSerials: [String],
		replacingHost: Bool
	) -> [String] {
		let protected = Set(hostSerials.map(SerialHex.normalize))
		var out: [String] = []
		for cert in certs {
			let name = cert.machineName ?? ""
			guard name.hasPrefix("Assign") || name.hasPrefix("Signer") else { continue }
			let serial = SerialHex.normalize(cert.serial)
			if !replacingHost && protected.contains(serial) { continue }
			out.append(serial)
		}
		return out
	}
}

enum ReinstallBlocker: Equatable {
	case notPaired
	case vpnOff
}

enum ReinstallGate {
	/// Live checks. `setupComplete` is not enough: it stays true after the VPN is turned off,
	/// and an install started then never reaches this iPhone and never reports an error.
	static func blocker(paired: Bool, vpnReady: Bool) -> ReinstallBlocker? {
		if !paired { return .notPaired }
		if !vpnReady { return .vpnOff }
		return nil
	}

	static func message(_ blocker: ReinstallBlocker) -> String {
		switch blocker {
		case .notPaired:
			return "Assign has no pairing file for this iPhone, so it can't reinstall itself. Open On-device install and finish the Pair step, then try again."
		case .vpnOff:
			return "The loopback VPN isn't connected, so Assign can sign itself but can't install the new copy. Turn on the WireGuard tunnel \"Assign\" (or your loopback VPN), keep Assign open, and try again."
		}
	}
}

enum SelfInstallExit {
	/// Suspending or exiting before installd accepts the package freezes the process that is
	/// reading installd's reply. The install never finishes and the screen shows no error.
	static func suspendBeforeInstall(replacingSelf: Bool) -> Bool { _ = replacingSelf; return false }

	/// Once installd has taken the package, Assign has to quit so iOS can replace the running copy.
	static func exitAfterSuccess(replacingSelf: Bool) -> Bool { replacingSelf }

	/// installd often waits until the app leaves before it reports Complete. Quit once the
	/// upload is done and installd has started, not before.
	static func exitWhenProgress(replacingSelf: Bool, percent: UInt64) -> Bool {
		replacingSelf && percent >= 90
	}
}

enum InstallFailureText {
	static func display(localized: String?, fallback: String) -> String {
		let primary = (localized ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
		if !primary.isEmpty { return primary }
		let secondary = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
		if !secondary.isEmpty { return secondary }
		return "The install failed, and Assign didn't receive an error from iOS."
	}
}

enum GuestSigning {
	/// Read by the patched zsign. When it is "1", MH_DYLIB files get the real entitlements
	/// instead of an empty blob. Unset for ordinary installs, so frameworks keep the
	/// signature zsign already gave them.
	static let embedDylibEntitlementsEnv = "ASSIGN_SIGN_DYLIB_ENTITLEMENTS"
}

enum ProvisionPlist {
	/// The embedded profile is a CMS blob with an XML plist inside it.
	static func dictionary(from data: Data) -> [String: Any]? {
		guard let start = data.range(of: Data("<?xml".utf8)),
			  let end = data.range(of: Data("</plist>".utf8), options: .backwards),
			  start.lowerBound < end.upperBound,
			  let dict = try? PropertyListSerialization.propertyList(from: Data(data[start.lowerBound..<end.upperBound]), options: [], format: nil) as? [String: Any]
		else { return nil }
		return dict
	}

	static func teamID(_ dict: [String: Any]) -> String? {
		if let ids = dict["TeamIdentifier"] as? [String], let first = ids.first, !first.isEmpty { return first }
		if let ent = dict["Entitlements"] as? [String: Any],
		   let team = ent["com.apple.developer.team-identifier"] as? String, !team.isEmpty { return team }
		return nil
	}

	static func entitlements(_ dict: [String: Any]) -> [String: Any]? {
		dict["Entitlements"] as? [String: Any]
	}
}

/// FairPlay (`cryptid`) and the code-directory team ID, from the on-disk Mach-O.
/// Reads only the header and the start of the code signature, not the whole binary.
enum MachOGuestInspect {
	private static let mhMagic64 = Data([0xCF, 0xFA, 0xED, 0xFE])
	private static let fatMagic = Data([0xCA, 0xFE, 0xBA, 0xBE])
	private static let fatCigam = Data([0xBE, 0xBA, 0xFE, 0xCA])
	private static let lcEncryptionInfo: UInt32 = 0x21
	private static let lcEncryptionInfo64: UInt32 = 0x2C
	private static let lcCodeSignature: UInt32 = 0x1D
	private static let cpuArm64: UInt32 = 0x0100000C
	private static let csMagicEmbedded: UInt32 = 0xFADE0CC0
	private static let csMagicCodeDirectory: UInt32 = 0xFADE0C02

	static func isEncrypted(at url: URL) -> Bool { preflight(at: url).encrypted }
	static func teamID(at url: URL) -> String? { preflight(at: url).teamID }

	static func isEncrypted(_ data: Data) -> Bool { preflight(data).encrypted }
	static func teamID(_ data: Data) -> String? { preflight(data).teamID }

	static func preflight(at url: URL) -> (encrypted: Bool, teamID: String?) {
		guard let fh = try? FileHandle(forReadingFrom: url) else { return (false, nil) }
		defer { try? fh.close() }
		let size = (try? fh.seekToEnd()) ?? 0
		try? fh.seek(toOffset: 0)
		let headerCount = Int(min(size, 256 * 1024))
		guard headerCount >= 32, let header = try? fh.read(upToCount: headerCount), header.count >= 32 else {
			return (false, nil)
		}
		return preflight(header, file: fh, fileSize: size)
	}

	static func preflight(_ data: Data) -> (encrypted: Bool, teamID: String?) {
		preflight(data, file: nil, fileSize: UInt64(data.count))
	}

	private static func preflight(_ window: Data, file: FileHandle?, fileSize: UInt64) -> (encrypted: Bool, teamID: String?) {
		let magic = window.prefix(4)
		if magic == fatMagic || magic == fatCigam {
			let swap = magic == fatCigam
			guard window.count >= 8 else { return (false, nil) }
			let n = u32(window, 4, big: !swap)
			var encrypted = false
			var team: String?
			let archSize = 20
			for i in 0..<min(n, 8) {
				let at = 8 + Int(i) * archSize
				guard at + archSize <= window.count else { break }
				let cpu = u32(window, at, big: !swap)
				let off = UInt64(u32(window, at + 8, big: !swap))
				let sliceSize = UInt64(u32(window, at + 12, big: !swap))
				guard off < fileSize, sliceSize >= 32, off + sliceSize <= fileSize else { continue }
				if n > 1 && cpu != cpuArm64 { continue }
				let slice = bytes(file: file, window: window, windowOffset: 0, offset: off, count: min(sliceSize, 256 * 1024))
				let result = inspectSlice(slice, sliceFileOffset: off, file: file, fileWindow: window, fileSize: fileSize)
				if result.encrypted { encrypted = true }
				if team == nil { team = result.teamID }
			}
			return (encrypted, team)
		}
		let result = inspectSlice(window, sliceFileOffset: 0, file: file, fileWindow: window, fileSize: fileSize)
		return (result.encrypted, result.teamID)
	}

	private static func inspectSlice(_ slice: Data, sliceFileOffset: UInt64, file: FileHandle?, fileWindow: Data, fileSize: UInt64) -> (encrypted: Bool, teamID: String?) {
		guard slice.count >= 32, slice.prefix(4) == mhMagic64 else { return (false, nil) }
		let ncmds = u32(slice, 16, big: false)
		let sizeofcmds = u32(slice, 20, big: false)
		guard sizeofcmds < 8_000_000 else { return (false, nil) }
		var off = 32
		let end = min(slice.count, 32 + Int(sizeofcmds))
		var encrypted = false
		var csOff: UInt64 = 0
		var csSize: UInt64 = 0
		var seen = 0
		while off + 8 <= end && seen < Int(ncmds) {
			let cmd = u32(slice, off, big: false)
			let cmdsize = u32(slice, off + 4, big: false)
			if cmdsize < 8 || off + Int(cmdsize) > end { break }
			if cmd == lcEncryptionInfo64 && cmdsize >= 24 {
				if u32(slice, off + 16, big: false) != 0 { encrypted = true }
			} else if cmd == lcEncryptionInfo && cmdsize >= 20 {
				if u32(slice, off + 16, big: false) != 0 { encrypted = true }
			} else if cmd == lcCodeSignature && cmdsize >= 16 {
				csOff = UInt64(u32(slice, off + 8, big: false))
				csSize = UInt64(u32(slice, off + 12, big: false))
			}
			off += Int(cmdsize)
			seen += 1
		}
		let absolute = sliceFileOffset + csOff
		guard csSize >= 20, absolute < fileSize, absolute + 20 <= fileSize else { return (encrypted, nil) }
		let blob = bytes(file: file, window: fileWindow, windowOffset: 0, offset: absolute, count: min(csSize, 8192))
		return (encrypted, teamID(inCodeSignature: blob))
	}

	static func teamID(inCodeSignature blob: Data) -> String? {
		guard blob.count >= 12, u32be(blob, 0) == csMagicEmbedded else { return nil }
		let count = u32be(blob, 8)
		guard count < 64, blob.count >= 12 + Int(count) * 8 else { return nil }
		for i in 0..<Int(count) {
			let at = 12 + i * 8
			let type = u32be(blob, at)
			let slot = u32be(blob, at + 4)
			// CSSLOT_CODEDIRECTORY is 0. Alternate directories start at 0x1000; the first one is enough.
			guard type == 0 || type == 0x1000 else { continue }
			guard let team = teamID(inCodeDirectory: blob, at: Int(slot)) else { continue }
			if !team.isEmpty { return team }
		}
		return nil
	}

	private static func teamID(inCodeDirectory blob: Data, at start: Int) -> String? {
		guard start >= 0, start + 52 <= blob.count, u32be(blob, start) == csMagicCodeDirectory else { return nil }
		let version = u32be(blob, start + 8)
		guard version >= 0x20200 else { return nil }
		let teamOffset = u32be(blob, start + 48)
		guard teamOffset >= 52 else { return nil }
		let at = start + Int(teamOffset)
		guard at < blob.count else { return nil }
		var bytes: [UInt8] = []
		var i = at
		while i < blob.count && i < at + 32 {
			let b = blob[blob.startIndex + i]
			if b == 0 { break }
			bytes.append(b)
			i += 1
		}
		guard !bytes.isEmpty, let s = String(bytes: bytes, encoding: .utf8), s.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
		return s
	}

	/// `window` is the bytes of the file that start at `windowOffset` (the header cache starts at 0).
	private static func bytes(file: FileHandle?, window: Data, windowOffset: UInt64, offset: UInt64, count: UInt64) -> Data {
		let end = offset + count
		let windowEnd = windowOffset + UInt64(window.count)
		if offset >= windowOffset && end <= windowEnd {
			let start = Int(offset - windowOffset)
			return window.subdata(in: start..<(start + Int(count)))
		}
		guard let file else { return Data() }
		do {
			try file.seek(toOffset: offset)
			return try file.read(upToCount: Int(count)) ?? Data()
		} catch {
			return Data()
		}
	}

	private static func u32be(_ data: Data, _ offset: Int) -> UInt32 { u32(data, offset, big: true) }

	private static func u32(_ data: Data, _ offset: Int, big: Bool) -> UInt32 {
		guard offset >= 0, offset + 4 <= data.count else { return 0 }
		let i = data.startIndex + offset
		let a = UInt32(data[i])
		let b = UInt32(data[i + 1])
		let c = UInt32(data[i + 2])
		let d = UInt32(data[i + 3])
		if big { return (a << 24) | (b << 16) | (c << 8) | d }
		return a | (b << 8) | (c << 16) | (d << 24)
	}
}
