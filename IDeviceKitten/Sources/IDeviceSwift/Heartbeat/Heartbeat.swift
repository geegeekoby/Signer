//
//  Heartbeat.swift
//  Feather
//
//  Created by samara on 23.04.2025.
//

import Foundation
import UIKit.UIApplication
import Combine
import IDevice

// MARK: - Class
// ـ♡ﮩ٨ـ heartbeat ♪₊˚
public class HeartbeatManager {
	static public let shared = HeartbeatManager()
	
	typealias IdevicePairingFile = OpaquePointer
	typealias RpPairingFileHandle = OpaquePointer
	typealias TcpProviderHandle = OpaquePointer
	typealias AdapterHandle = OpaquePointer
	typealias RemoteServerHandle = OpaquePointer
	typealias RsdHandshakeHandle = OpaquePointer
	typealias HeartbeatClientHandle = OpaquePointer
	
	public var fileManager = FileManager.default
	var provider: TcpProviderHandle?
	public var heartbeatThread: Thread?
	
	public var sessionId: UInt32? = nil
	public let ipAddress: String = "10.7.0.1"
	public let port: UInt16 = UInt16(LOCKDOWN_PORT)
	public let port_rsd: UInt16 = UInt16(49152)
	
	public let restartLock = NSLock()
	public var isRestartInProgress = false
	public var restartBackoffTime: TimeInterval = 1.0
	public var restartWorkItem: DispatchWorkItem?
	public var firstRun = false
	
	public var cancellable: AnyCancellable? // Combine
	
	// One important note is that if a user gets `InvalidHostID -9` from heartbeat
	// we need to ask them to reimport a fresh pairingfile,
	public init() {
		#if DEBUG
		idevice_init_logger(IdeviceLogLevel.init(3), Disabled, nil)
		#endif
		
		do {
			// On first start, just be a normal run, on second and onwards
			// we force restart it with a different sessionid
			cancellable = NotificationCenter.default
				.publisher(for: UIApplication.willEnterForegroundNotification)
				.receive(on: DispatchQueue.main)
				.sink { notification in
					let forceRestart = self.firstRun
					self.firstRun = true
					self.start(forceRestart)
				}
		}
	}
	
	/// Uses the RemotePairing (RSD) tunnel when Assign holds a remote-pairing record
	/// (made by on-device self-pairing on iOS 27, or an imported RP pairing file).
	/// Otherwise it talks to lockdownd over the loopback VPN with a classic pairing file,
	/// which also works on iOS 17.4 and later for AFC and installation_proxy.
	public var isRsd: Bool {
		FileManager.default.fileExists(atPath: Self.rpPairingFile())
	}

	/// True when either kind of pairing record is stored.
	public var hasAnyPairing: Bool {
		FileManager.default.fileExists(atPath: Self.rpPairingFile()) ||
		FileManager.default.fileExists(atPath: Self.pairingFile())
	}

	/// Extra RemotePairing tunnel ports to try after 49152 (filled in by the app from Bonjour).
	public var extraRsdPorts: [UInt16] = []
	
	/// Returns (idevice) pairing file path
	/// - Returns: `Documents/Feather/pairingFile.plist`
	static public func pairingFile() -> String {
		FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!.appendingPathComponent("pairingFile.plist").relativePath
	}

	/// Returns the RemotePairing record path
	/// - Returns: `Documents/rpPairingFile.plist`
	static public func rpPairingFile() -> String {
		FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!.appendingPathComponent("rpPairingFile.plist").relativePath
	}
}
