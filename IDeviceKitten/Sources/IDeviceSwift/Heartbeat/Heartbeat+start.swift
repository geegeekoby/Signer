//
//  Heartbeat+start.swift
//  Feather
//

import Foundation
import UIKit
import OSLog
import IDevice

// MARK: - Class extension: start
extension HeartbeatManager {
	// MARK: - RSD State

	private static var _adapter: AdapterHandle?
	private static var _handshake: RsdHandshakeHandle?
	private static var _heartbeatConnected = false
	private static var _lastHeartbeatError: String?

	/// True while the lockdown heartbeat is connected and answering.
	public var heartbeatConnected: Bool {
		get { Self._heartbeatConnected }
		set { Self._heartbeatConnected = newValue }
	}

	/// The last heartbeat failure, for diagnostics.
	public var lastHeartbeatError: String? {
		get { Self._lastHeartbeatError }
		set { Self._lastHeartbeatError = newValue }
	}

	var adapter: AdapterHandle? {
		get { Self._adapter }
		set { Self._adapter = newValue }
	}

	var handshake: RsdHandshakeHandle? {
		get { Self._handshake }
		set { Self._handshake = newValue }
	}

	// MARK: - Start

	public func start(_ forceRestart: Bool = false) {
		guard !isRsd else {
			return
		}
		
		restartLock.lock()
		defer { restartLock.unlock() }

		restartWorkItem?.cancel()
		restartWorkItem = nil

		if isRestartInProgress && !forceRestart {
			Logger.heartbeat.debug("Restart already in progress, ignoring call")
			return
		}

		let existingThreadIsActive = heartbeatThread?.isExecuting ?? false

		if forceRestart {
			sessionId = arc4random()
			Logger.heartbeat.info("Forcing heartbeat restart with new session ID")

			adapter = nil
			handshake = nil
		} else if existingThreadIsActive {
			Logger.heartbeat.info("Heartbeat thread already running")
			return
		}

		if heartbeatThread != nil && !existingThreadIsActive {
			heartbeatThread = nil
		}

		isRestartInProgress = true

		heartbeatThread = Thread { [weak self] in
			guard let self = self else { return }

			self._establishHeartbeat { [weak self] error in
				guard let self = self else { return }

				self.restartLock.lock()
				defer { self.restartLock.unlock() }

				if let error = error {
					Logger.heartbeat.error("Heartbeat error: \(error.message.pointee)")
					self._scheduleRestart()
				} else {
					self.restartBackoffTime = 1.0
					self.isRestartInProgress = false
				}
			}
		}

		if let thread = heartbeatThread {
			thread.name = "idevice-heartbeat"
			thread.qualityOfService = .background
			thread.start()
			Logger.heartbeat.info("Started new heartbeat thread")
		}
	}

	// MARK: - Restart

	private func _scheduleRestart() {
		let workItem = DispatchWorkItem { [weak self] in
			guard let self = self else { return }

			self.restartLock.lock()
			self.isRestartInProgress = false
			self.restartWorkItem = nil
			self.restartLock.unlock()

			self.start()
		}

		restartWorkItem = workItem
		restartBackoffTime = min(restartBackoffTime * 1.5, 30.0)

		Logger.heartbeat.info("Scheduling restart in \(self.restartBackoffTime) seconds")

		DispatchQueue.main.asyncAfter(
			deadline: .now() + restartBackoffTime,
			execute: workItem
		)
	}

	// MARK: - Establish

	func _establishHeartbeat(
		completion: @escaping (IdeviceFfiError?) -> Void
	) {
		guard let pairingFile = getPairing() else {
			completion(nil)
			return
		}

		sessionId = arc4random()

		if !isRsd {
			guard checkSocketConnection().isConnected else {
				Logger.heartbeat.error("Socket connection failed")
				completion(nil)
				return
			}
		}

		_startHeartbeat(
			pairingFile: pairingFile,
			provider: &provider,
			sessionId: sessionId,
			completion: completion
		)
	}

	// MARK: - RSD Tunnel

	internal func ensureRSDTunnel() -> Bool {
		(try? ensureRSDTunnelOrThrow()) != nil
	}

	/// Opens the RemotePairing tunnel to this device over the loopback VPN.
	/// Tries 49152 first, then any ports the app found for `_remotepairing._tcp`.
	internal func ensureRSDTunnelOrThrow() throws {
		restartLock.lock()
		defer { restartLock.unlock() }

		var ports: [UInt16] = [port_rsd]
		for p in extraRsdPorts where !ports.contains(p) { ports.append(p) }

		var lastError: Error = IDeviceSwiftError(message: "No RemotePairing port answered on 10.7.0.1. Check the loopback VPN is on.")

		for rsdPort in ports {
			guard let pairingFile = getPairingRsd() else {
				throw IDeviceSwiftError(message: "The pairing record couldn't be read. Pair again in Assign.")
			}
			defer { rp_pairing_file_free(pairingFile) }

			var addr = sockaddr_in()
			memset(&addr, 0, MemoryLayout.size(ofValue: addr))
			addr.sin_family = sa_family_t(AF_INET)
			addr.sin_port = CFSwapInt16HostToBig(rsdPort)
			guard inet_pton(AF_INET, ipAddress, &addr.sin_addr) == 1 else {
				throw IDeviceSwiftError(message: "Invalid IP address")
			}

			var newAdapter: AdapterHandle?
			var newHandshake: RsdHandshakeHandle?

			let result = withUnsafePointer(to: &addr) {
				$0.withMemoryRebound(to: idevice_sockaddr.self, capacity: 1) { ptr in
					tunnel_create_rppairing(
						ptr,
						socklen_t(MemoryLayout<sockaddr_in>.size),
						"Assign",
						pairingFile,
						nil,
						nil,
						&newAdapter,
						&newHandshake
					)
				}
			}

			if let err = result {
				lastError = IDeviceSwiftError(err)
				Logger.heartbeat.error("RSD tunnel on port \(rsdPort) failed: \(err.pointee.code)")
				idevice_error_free(err)
				continue
			}

			if let oldHandshake = handshake { rsd_handshake_free(oldHandshake) }
			if let oldAdapter = adapter { adapter_free(oldAdapter) }
			adapter = newAdapter
			handshake = newHandshake
			return
		}

		throw lastError
	}

	// MARK: - Start Heartbeat

	private func _startHeartbeat(
		pairingFile: IdevicePairingFile,
		provider: inout TcpProviderHandle?,
		sessionId: UInt32?,
		completion: @escaping (IdeviceFfiError?) -> Void
	) {
		let currentSession = sessionId

		var addr = sockaddr_in()
		memset(&addr, 0, MemoryLayout.size(ofValue: addr))
		addr.sin_family = sa_family_t(AF_INET)
		addr.sin_port = CFSwapInt16HostToBig(port)
		
		guard inet_pton(AF_INET, ipAddress, &addr.sin_addr) == 1 else {
			Logger.heartbeat.error("Invalid IP address")
			completion(nil)
			return
		}
		
		let result = withUnsafePointer(to: &addr) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
				idevice_tcp_provider_new(sockaddrPtr, pairingFile, "SS-Provider", &provider)
			}
		}
		
		if result != nil {
			Logger.heartbeat.error("Failed to create TCP provider")
			completion(result?.pointee)
			return
		}
		
		var heartbeatClient: HeartbeatClientHandle?
		let hbConnectResult = heartbeat_connect(provider, &heartbeatClient)
		
		if let hbConnectResult {
			// Previously this was swallowed: the provider existed but the heartbeat never connected,
			// so installs went ahead without a live heartbeat. Record it and retry with backoff.
			let message = hbConnectResult.pointee.message.map { String(cString: $0) } ?? ""
			lastHeartbeatError = "[\(hbConnectResult.pointee.code)] \(message)"
			heartbeatConnected = false
			Logger.heartbeat.error("Failed to start heartbeat client: \(message)")
			completion(hbConnectResult.pointee)
			idevice_error_free(hbConnectResult)
			return
		}
		
		heartbeatConnected = true
		lastHeartbeatError = nil
		completion(nil)
		
		_runHeartbeatLoop(
			heartbeatClient: heartbeatClient!,
			currentSession: currentSession,
			sessionId: sessionId
		)
	}

	// MARK: - Loop

	private func _runHeartbeatLoop(
		heartbeatClient: HeartbeatClientHandle,
		currentSession: UInt32?,
		sessionId: UInt32?
	) {
		var currentInterval: UInt64 = 15

		while true {
			if sessionId != currentSession {
				break
			}

			var nextInterval: UInt64 = 0

			let marcoResult = heartbeat_get_marco(
				heartbeatClient,
				currentInterval,
				&nextInterval
			)

			if marcoResult != nil {
				heartbeatConnected = false
				lastHeartbeatError = "heartbeat_get_marco failed"
				Logger.heartbeat.error("heartbeat_get_marco failed")
				heartbeat_client_free(heartbeatClient)
				return
			}

			DispatchQueue.main.async {
				NotificationCenter.default.post(name: .heartbeat, object: nil)
			}

			currentInterval = nextInterval + 5

			let poloResult = heartbeat_send_polo(heartbeatClient)

			if poloResult != nil {
				heartbeatConnected = false
				lastHeartbeatError = "heartbeat_send_polo failed"
				Logger.heartbeat.error("heartbeat_send_polo failed")
				heartbeat_client_free(heartbeatClient)
				return
			}
		}

		heartbeat_client_free(heartbeatClient)
	}
}
