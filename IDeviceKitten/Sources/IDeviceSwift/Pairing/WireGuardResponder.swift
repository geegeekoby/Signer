//
//  WireGuardResponder.swift
//  IDeviceKit extension for Assign.
//
//  Swift face of native/assign-wg (GPL-3.0-or-later), which is linked into the IDevice static
//  library. It answers the official WireGuard app on 127.0.0.1:51820 and reflects packets for
//  10.7.0.1 back into this iPhone, so WireGuard works as the loopback VPN.
//

import Foundation
import IDevice

public struct WireGuardResponderStats: Equatable {
	public var running: Bool
	public var handshakes: UInt64
	public var lastHandshake: Date?
	public var lastPacket: Date?
	public var reflected: UInt64
	public var dropped: UInt64
	public var lastError: Int32

	public init(running: Bool = false, handshakes: UInt64 = 0, lastHandshake: Date? = nil, lastPacket: Date? = nil, reflected: UInt64 = 0, dropped: UInt64 = 0, lastError: Int32 = 0) {
		self.running = running
		self.handshakes = handshakes
		self.lastHandshake = lastHandshake
		self.lastPacket = lastPacket
		self.reflected = reflected
		self.dropped = dropped
		self.lastError = lastError
	}

	/// WireGuard has talked to Assign in the last 3 minutes (it rekeys every 2).
	public var tunnelTalking: Bool {
		guard let last = lastPacket ?? lastHandshake else { return false }
		return Date().timeIntervalSince(last) < 180
	}
}

public enum WireGuardResponder {
	public static let port: UInt16 = 51820

	/// Starts the responder, or leaves it running if it already is with the same keys.
	/// Returns 0 or a negative errno.
	@discardableResult
	public static func start(privateKey: Data, peerPublicKey: Data) -> Int32 {
		guard privateKey.count == 32, peerPublicKey.count == 32 else { return -22 }
		return privateKey.withUnsafeBytes { k in
			peerPublicKey.withUnsafeBytes { p in
				assign_wg_start(port, k.bindMemory(to: UInt8.self).baseAddress, p.bindMemory(to: UInt8.self).baseAddress)
			}
		}
	}

	public static func stop() {
		assign_wg_stop()
	}

	public static func stats() -> WireGuardResponderStats {
		var s = AssignWgStats()
		assign_wg_stats(&s)
		func date(_ t: Int64) -> Date? { t > 0 ? Date(timeIntervalSince1970: TimeInterval(t)) : nil }
		return WireGuardResponderStats(
			running: s.running != 0,
			handshakes: s.handshakes,
			lastHandshake: date(s.last_handshake_unix),
			lastPacket: date(s.last_packet_unix),
			reflected: s.packets_reflected,
			dropped: s.packets_dropped,
			lastError: s.last_error
		)
	}
}
