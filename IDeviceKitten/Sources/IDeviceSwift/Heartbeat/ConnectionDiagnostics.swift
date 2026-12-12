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
			return "The iPhone closed the connection straight away. This usually means the pairing file doesn't allow network connections (Wi-Fi debugging is off for it). Run the latest Assign Installer on your computer again with the iPhone plugged in; it now switches that on and drops in a fresh pairing file."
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

	/// Runs every step in order and stops at the first failure. Blocking: call off the main thread.
	public static func run() -> [ConnectionStepResult] {
		let hb = HeartbeatManager.shared
		var out: [ConnectionStepResult] = []

		if hb.isRsd {
			do {
				try hb.ensureRSDTunnelOrThrow()
				out.append(.init(title: "RemotePairing tunnel", ok: true, detail: "Connected"))
			} catch {
				out.append(.init(title: "RemotePairing tunnel", ok: false, detail: String(describing: error)))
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

		// 4. StartSession with the pairing record (TLS)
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
