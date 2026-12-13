//
//  ConnectionDiagnostics.swift
//  IDeviceKit extension for Assign (MIT).
//  Step-by-step connection test for on-device installs: pairing file, TCP to lockdownd,
//  lockdown connect, StartSession (pairing record), device info, StartService AFC, AFC connect,
//  and the heartbeat. Each step reports a plain result and the raw idevice error.
//

import Foundation
import IDevice

public struct ConnectionStepResult: Identifiable, Sendable {
	public let id = UUID()
	public let title: String
	public let ok: Bool
	public let detail: String
}

public enum ConnectionDiagnostics {
	/// Plain advice for common raw errors.
	public static func advice(for message: String, code: Int32) -> String? {
		let m = message.lowercased()
		if m.contains("broken pipe") || m.contains("connection reset") || m.contains("unexpectedeof") || m.contains("unexpected eof") {
			return "The iPhone closed the connection straight away. iOS 26.4 and later refuse the classic (lockdown) pairing file over a VPN, so Assign needs a RemotePairing record instead. Run the latest Assign Installer (1.1 or later) on your computer with the iPhone plugged in and unlocked; it adds that record and Assign switches to it automatically."
		}
		if code == -9 || m.contains("invalidhostid") {
			return "This iPhone no longer recognises the pairing file (InvalidHostID). Run the Assign Installer again to make a new one."
		}
		if m.contains("passwordprotected") {
			return "Unlock the iPhone and try again."
		}
		if m.contains("timed out") || m.contains("timeout") {
			return "The iPhone didn't answer in time. Check the WireGuard tunnel \"Assign\" is on and Assign is open."
		}
		return nil
	}

	static func describe(_ err: UnsafeMutablePointer<IdeviceFfiError>) -> (String, Int32) {
		let message = err.pointee.message.map { String(cString: $0) } ?? ""
		let code = err.pointee.code
		idevice_error_free(err)
		return (message, code)
	}

	static func fail(_ title: String, _ err: UnsafeMutablePointer<IdeviceFfiError>) -> ConnectionStepResult {
		let (message, code) = describe(err)
		var detail = ""
		if let a = advice(for: message, code: code) { detail = a + "\n\n" }
		detail += "Raw: [\(code)] \(message)"
		return ConnectionStepResult(title: title, ok: false, detail: detail)
	}

	static func plistString(_ node: plist_t?) -> String? {
		guard let node else { return nil }
		var xml: UnsafeMutablePointer<CChar>?
		var length: UInt32 = 0
		plist_to_xml(node, &xml, &length)
		defer { plist_free(node) }
		guard let xml else { return nil }
		let data = Data(bytes: xml, count: Int(length))
		free(xml)
		return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? String
	}

	static let lockdownKeys = ["HostID", "SystemBUID", "HostCertificate", "HostPrivateKey", "RootCertificate", "RootPrivateKey", "DeviceCertificate", "WiFiMACAddress", "UDID"]

	/// What the next test needs to pinpoint a failure: iOS version, which pairing records Assign holds,
	/// which keys the classic record has, and which connection method will be used.
	static func context() -> ConnectionStepResult {
		let fm = FileManager.default
		let hb = HeartbeatManager.shared
		var lines: [String] = []
		let os = ProcessInfo.processInfo.operatingSystemVersion
		lines.append("iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) (\(ProcessInfo.processInfo.operatingSystemVersionString))")
		let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
		let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
		lines.append("Assign \(app) (\(build))")
		let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
		if let data = try? Data(contentsOf: docs.appendingPathComponent("device.json")),
		   let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
			let installer = info["installer"] as? String ?? "1.0 or older"
			let pairing = info["pairing"] as? String ?? "lockdown only"
			lines.append("Installer \(installer), pairing made: \(pairing)")
		}
		let hasRp = fm.fileExists(atPath: HeartbeatManager.rpPairingFile())
		let hasLd = fm.fileExists(atPath: HeartbeatManager.pairingFile())
		lines.append("RemotePairing record: \(hasRp ? "yes" : "no") · Lockdown record: \(hasLd ? "yes" : "no")")
		if hasLd, let data = fm.contents(atPath: HeartbeatManager.pairingFile()),
		   let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
			let present = lockdownKeys.filter { dict[$0] != nil }
			let missing = lockdownKeys.filter { dict[$0] == nil }
			lines.append("Lockdown keys: \(present.joined(separator: ", "))" + (missing.isEmpty ? "" : " · missing: \(missing.joined(separator: ", "))"))
		}
		lines.append("Method: " + (hb.isRsd ? "RemotePairing (RSD tunnel)" : "Lockdown over VPN (\(hb.ipAddress):\(hb.port))"))
		let modernIOS = os.majorVersion > 26 || (os.majorVersion == 26 && os.minorVersion >= 4)
		if modernIOS && !hb.isRsd {
			lines.append("Heads up: iOS 26.4+ blocks lockdown over a VPN. Run the latest Assign Installer to add a RemotePairing record.")
		}
		return .init(title: "This iPhone and pairing", ok: true, detail: lines.joined(separator: "\n"))
	}

	/// Runs every step in order and stops at the first failure. Blocking: call off the main thread.
	public static func run() -> [ConnectionStepResult] {
		let hb = HeartbeatManager.shared
		var out: [ConnectionStepResult] = []
		out.append(context())

		if hb.isRsd {
			do {
				try hb.ensureRSDTunnelOrThrow()
				out.append(.init(title: "RemotePairing tunnel", ok: true, detail: "Connected (TLS-PSK tunnel up, RSD handshake done)"))
			} catch {
				let ports = ([hb.port_rsd] + hb.extraRsdPorts).map(String.init).joined(separator: ", ")
				out.append(.init(title: "RemotePairing tunnel", ok: false, detail: "Couldn't open the RemotePairing tunnel to \(hb.ipAddress) (ports tried: \(ports)). Check the WireGuard tunnel is on with Assign open. If it says the pairing isn't recognised, run the Assign Installer again.\n\nRaw: \(String(describing: error))"))
				return out
			}
			guard let adapter = hb.adapter, let handshake = hb.handshake else { return out }
			var afc: OpaquePointer?
			if let err = afc_client_connect_rsd(adapter, handshake, &afc) {
				out.append(fail("Open AFC (file transfer)", err))
			} else {
				out.append(.init(title: "Open AFC (file transfer)", ok: true, detail: "Ready to upload apps"))
				if let afc { afc_client_free(afc) }
			}
			return out
		}

		// 1. Pairing file
		guard FileManager.default.fileExists(atPath: HeartbeatManager.pairingFile()) else {
			out.append(.init(title: "Pairing file", ok: false, detail: "There's no pairing file in Assign. Run the Assign Installer on your computer, or import one."))
			return out
		}
		var pfForProvider: OpaquePointer?
		if let err = idevice_pairing_file_read(HeartbeatManager.pairingFile(), &pfForProvider) {
			out.append(fail("Pairing file", err)); return out
		}
		var pfForSession: OpaquePointer?
		if let err = idevice_pairing_file_read(HeartbeatManager.pairingFile(), &pfForSession) {
			out.append(fail("Pairing file", err)); return out
		}
		defer { if let pfForSession { idevice_pairing_file_free(pfForSession) } }
		out.append(.init(title: "Pairing file", ok: true, detail: "Read OK"))

		// 2. TCP to lockdownd through the loopback VPN
		let probe = hb.checkSocketConnection()
		guard probe.isConnected else {
			out.append(.init(title: "Reach 10.7.0.1:62078", ok: false, detail: "Couldn't reach the iPhone through the VPN. Turn on the WireGuard tunnel \"Assign\" with Assign open.\n\nRaw: \(probe.error ?? "")"))
			return out
		}
		out.append(.init(title: "Reach 10.7.0.1:62078", ok: true, detail: "The VPN tunnel answers"))

		// 3. Provider + lockdown connect
		var addr = sockaddr_in()
		memset(&addr, 0, MemoryLayout.size(ofValue: addr))
		addr.sin_family = sa_family_t(AF_INET)
		addr.sin_port = CFSwapInt16HostToBig(hb.port)
		_ = inet_pton(AF_INET, hb.ipAddress, &addr.sin_addr)
		var provider: OpaquePointer?
		let provResult = withUnsafePointer(to: &addr) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
				idevice_tcp_provider_new(ptr, pfForProvider, "Assign-Test", &provider)
			}
		}
		if let provResult { out.append(fail("Set up connection", provResult)); return out }
		defer { if let provider { idevice_provider_free(provider) } }

		var lockdown: OpaquePointer?
		if let err = lockdownd_connect(provider, &lockdown) {
			out.append(fail("Connect to lockdown", err)); return out
		}
		defer { if let lockdown { lockdownd_client_free(lockdown) } }
		out.append(.init(title: "Connect to lockdown", ok: true, detail: "Connected"))

		// 4. StartSession with the pairing record (TLS). On iOS 26.4+ lockdownd drops connections that
		// come in over a utun (VPN) interface from outside the Wi-Fi subnet, which shows up here as
		// "Broken pipe" right after a successful TCP connect.
		if let err = lockdownd_start_session(lockdown, pfForSession) {
			out.append(fail("Start secure session (pairing record)", err)); return out
		}
		out.append(.init(title: "Start secure session (pairing record)", ok: true, detail: "The iPhone accepted the pairing file"))

		// 5. Device info
		var nameNode: plist_t?
		var versionNode: plist_t?
		let nameErr = lockdownd_get_value(lockdown, "DeviceName", nil, &nameNode)
		let versionErr = lockdownd_get_value(lockdown, "ProductVersion", nil, &versionNode)
		if let nameErr { idevice_error_free(nameErr) }
		if let versionErr { idevice_error_free(versionErr) }
		let name = nameErr == nil ? plistString(nameNode) : nil
		let version = versionErr == nil ? plistString(versionNode) : nil
		out.append(.init(title: "Read device info", ok: name != nil || version != nil, detail: [name, version.map { "iOS " + $0 }].compactMap { $0 }.joined(separator: " · ").ifEmpty("Couldn't read the device name or iOS version")))

		// 6. StartService AFC
		var afcPort: UInt16 = 0
		var afcSSL = false
		if let err = lockdownd_start_service(lockdown, "com.apple.afc", &afcPort, &afcSSL) {
			out.append(fail("Start AFC service", err)); return out
		}
		out.append(.init(title: "Start AFC service", ok: true, detail: "Port \(afcPort)\(afcSSL ? " (TLS)" : "")"))

		// 7. AFC connect (what the installer actually does)
		var afc: OpaquePointer?
		if let err = afc_client_connect(provider, &afc) {
			out.append(fail("Open AFC (file transfer)", err)); return out
		}
		if let afc { afc_client_free(afc) }
		out.append(.init(title: "Open AFC (file transfer)", ok: true, detail: "Ready to upload apps"))

		// 8. Heartbeat
		out.append(.init(title: "Heartbeat", ok: hb.heartbeatConnected, detail: hb.heartbeatConnected ? "Running" : (hb.lastHeartbeatError.map { "Not running. Raw: " + $0 } ?? "Not running yet")))
		return out
	}

	/// The first failing step, as a short line for install errors.
	public static func firstFailure() -> String? {
		guard let f = run().first(where: { !$0.ok }) else { return nil }
		return "Failed step: \(f.title)\n\(f.detail)"
	}
}

private extension String {
	func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
