//
//  DeviceUDID.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Works out this device's UDID for device registration.
//  Order: device.json written by the computer installer > pairing file (already used for IDevice installs;
//  the installer stamps its UDID key) > UDID learned from on-device pairing > AssignUDID stamped in Info.plist >
//  the only device in Assign's own signing profile > manual entry (only when the
//  installer didn't provide one) > MobileGestalt (jailbroken/entitled builds only).
//

import Foundation
import UIKit

enum DeviceUDID {
	static let manualKey = "Assign.appleID.manualUDID"

	static var manual: String? {
		get {
			let v = UserDefaults.standard.string(forKey: manualKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			return v.isEmpty ? nil : v
		}
		set { UserDefaults.standard.set(newValue, forKey: manualKey) }
	}

	/// UDID the computer installer saved in Documents/device.json.
	static func fromInstallerFile() -> String? {
		let url = URL.documentsDirectory.appendingPathComponent("device.json")
		guard
			let data = try? Data(contentsOf: url),
			let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			let u = dict["udid"] as? String
		else { return nil }
		let t = u.trimmingCharacters(in: .whitespacesAndNewlines)
		return isPlausible(t) ? t.uppercased() : nil
	}

	/// Device name the installer saved, if any.
	static var installerDeviceName: String? {
		let url = URL.documentsDirectory.appendingPathComponent("device.json")
		guard
			let data = try? Data(contentsOf: url),
			let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			let n = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
			!n.isEmpty
		else { return nil }
		return n
	}

	/// The UDID the computer installer left on this iPhone (device.json, or the UDID key in the pairing file).
	static func fromInstaller() -> (udid: String, source: String)? {
		if let d = fromInstallerFile() { return (d, "Saved by the installer") }
		if let p = fromPairingFile() {
			let t = p.trimmingCharacters(in: .whitespacesAndNewlines)
			if isPlausible(t) { return (t.uppercased(), "Pairing file") }
		}
		return nil
	}

	/// True when the installer provided this device's UDID, so sign-in and registration never ask for it.
	static var hasInstallerUDID: Bool { fromInstaller() != nil }

	static func fromPairingFile() -> String? {
		let url = URL.documentsDirectory.appendingPathComponent("pairingFile.plist")
		guard
			let data = try? Data(contentsOf: url),
			let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
		else { return nil }
		return (dict["UDID"] as? String) ?? (dict["UniqueDeviceID"] as? String)
	}

	static func fromMobileGestalt() -> String? {
		guard let handle = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY) else { return nil }
		defer { dlclose(handle) }
		guard let sym = dlsym(handle, "MGCopyAnswer") else { return nil }
		typealias MGCopyAnswer = @convention(c) (CFString) -> Unmanaged<CFTypeRef>?
		let fn = unsafeBitCast(sym, to: MGCopyAnswer.self)
		return fn("UniqueDeviceID" as CFString)?.takeRetainedValue() as? String
	}

	/// UDID stamped into Assign's Info.plist by the signer (AssignUDID), if any.
	static func fromInfoPlist() -> String? {
		guard let s = Bundle.main.object(forInfoDictionaryKey: "AssignUDID") as? String else { return nil }
		let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
		guard isPlausible(t) else { return nil }
		return t.uppercased()
	}

	/// Devices listed in this copy of Assign's own embedded provisioning profile. A free Apple ID or
	/// single-device profile lists only this iPhone; ad-hoc profiles can list several.
	static func fromOwnProfile() -> [String] {
		guard
			let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
			let data = try? Data(contentsOf: url),
			let start = data.range(of: Data("<?xml".utf8)),
			let end = data.range(of: Data("</plist>".utf8), options: .backwards),
			start.lowerBound < end.upperBound,
			let dict = try? PropertyListSerialization.propertyList(from: Data(data[start.lowerBound..<end.upperBound]), options: [], format: nil) as? [String: Any],
			let devices = dict["ProvisionedDevices"] as? [String]
		else { return [] }
		var seen = Set<String>()
		var out: [String] = []
		for d in devices {
			let t = d.trimmingCharacters(in: .whitespacesAndNewlines)
			guard isPlausible(t) else { continue }
			let u = t.uppercased()
			if seen.insert(u).inserted { out.append(u) }
		}
		return out
	}

	/// UDIDs to offer as tappable choices when the signing profile lists more than one device.
	static func profileCandidates() -> [String] {
		let all = fromOwnProfile()
		return all.count > 1 ? all : []
	}

	static func resolve() -> (udid: String, source: String)? {
		if let i = fromInstaller() { return i }
		if let s = UserDefaults.standard.string(forKey: "Assign.direct.pairedUDID"), !s.isEmpty { return (s, "Paired on this iPhone") }
		if let p = fromInfoPlist() { return (p, "Assign's Info.plist") }
		let own = fromOwnProfile()
		if own.count == 1 { return (own[0], "Assign's signing profile") }
		if let m = manual {
			let t = m.trimmingCharacters(in: .whitespacesAndNewlines)
			return (isPlausible(t) ? t.uppercased() : m, "Entered manually")
		}
		if let g = fromMobileGestalt() { return (g, "MobileGestalt") }
		return nil
	}

	/// Strict check for a UDID typed in by hand: 00008120-000C08382EB8201E (8 hex, dash, 16 hex) or the older 40 hex digits.
	/// Returns the upper-cased UDID, or nil when it doesn't match.
	static func normalised(_ s: String) -> String? {
		let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
		let pattern = "^([0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40})$"
		guard t.range(of: pattern, options: .regularExpression) != nil else { return nil }
		return t.uppercased()
	}

	static func isPlausible(_ s: String) -> Bool {
		let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
		let hex = CharacterSet(charactersIn: "0123456789abcdefABCDEF-")
		return (t.count == 25 || t.count == 40) && t.unicodeScalars.allSatisfy { hex.contains($0) }
	}
}
