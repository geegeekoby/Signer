//
//  DeviceUDID.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Works out this device's UDID for device registration.
//  Order: device.json written by the computer installer > pairing file (already used for IDevice installs;
//  the installer stamps its UDID key) > UDID learned from on-device pairing > manual entry (only when the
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

	static func resolve() -> (udid: String, source: String)? {
		if let i = fromInstaller() { return i }
		if let s = UserDefaults.standard.string(forKey: "Assign.direct.pairedUDID"), !s.isEmpty { return (s, "Paired on this iPhone") }
		if let m = manual { return (m, "Entered manually") }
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
