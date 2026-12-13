//
//  SelfPairingHost.swift
//  IDeviceKit extension for Assign (MIT).
//
//  Device-initiated ("self") pairing for iOS 27 and later. Assign acts as a pairable host:
//  it listens on a TCP port, publishes _remotepairing-pairable-host._tcp over Bonjour, and
//  when the user picks Assign in Settings › Privacy & Security › Developer Mode › Pair with…,
//  iOS connects here and shows nothing until the user types the 6-digit code Assign displays.
//  idevice (jkcoxson, MIT) runs the SRP pair-setup on the accepted socket
//  (pairable_host_prepare / pairable_host_accept_fd); the result is a RemotePairing record
//  that Assign later uses to open the RSD tunnel over the loopback VPN.
//

import Foundation
import IDevice

public struct SelfPairingResult {
	public let deviceName: String
	public let deviceModel: String
	public let udid: String
}

public final class SelfPairingHost: NSObject, NetServiceDelegate {
	public static let serviceType = "_remotepairing-pairable-host._tcp."

	public var onPin: ((String) -> Void)?
	public var onStatus: ((String) -> Void)?

	private var _listenFD: Int32 = -1
	private var _service: NetService?
	private var _handle: OpaquePointer?
	private var _cancelled = false
	private let _lock = NSLock()

	public override init() { super.init() }

	/// Advertises Assign and waits for one pairing. Blocks the calling task until done or cancelled.
	public func run(hostName: String, savingTo path: String) async throws -> SelfPairingResult {
		// 1. Identity + TXT records from idevice
		var handle: OpaquePointer?
		var serviceIdC: UnsafeMutablePointer<CChar>?
		var txtData: UnsafeMutablePointer<UInt8>?
		var txtLen: UInt = 0
		var altIRK = [UInt8](repeating: 0, count: 16)
		let prepErr = altIRK.withUnsafeMutableBufferPointer { irk in
			pairable_host_prepare(hostName, "Mac17,7", false, &handle, &serviceIdC, &txtData, &txtLen, irk.baseAddress)
		}
		if let prepErr { throw IDeviceSwiftError(prepErr) }
		guard let handle, let serviceIdC else { throw IDeviceSwiftError(message: "Couldn't create a pairing identity") }
		_handle = handle
		defer {
			pairable_host_free(handle)
			_handle = nil
		}
		let serviceId = String(cString: serviceIdC)
		idevice_string_free(serviceIdC)

		var txt: [String: Data] = [:]
		if let txtData, txtLen > 0 {
			let data = Data(bytes: txtData, count: Int(txtLen))
			idevice_data_free(txtData, UInt(txtLen))
			if let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
				for (k, v) in dict { txt[k] = Data(String(describing: v).utf8) }
			}
		}

		// 2. TCP listener on any interface
		let fd = socket(AF_INET, SOCK_STREAM, 0)
		guard fd >= 0 else { throw IDeviceSwiftError(message: "Couldn't open a socket") }
		var yes: Int32 = 1
		setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
		var addr = sockaddr_in()
		addr.sin_family = sa_family_t(AF_INET)
		addr.sin_addr.s_addr = 0
		addr.sin_port = 0
		let bound = withUnsafePointer(to: &addr) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
		}
		guard bound == 0, listen(fd, 4) == 0 else {
			close(fd)
			throw IDeviceSwiftError(message: "Couldn't listen for the pairing connection")
		}
		var actual = sockaddr_in()
		var len = socklen_t(MemoryLayout<sockaddr_in>.size)
		_ = withUnsafeMutablePointer(to: &actual) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
		}
		let port = Int32(UInt16(bigEndian: actual.sin_port))
		_lock.lock(); _listenFD = fd; _lock.unlock()
		defer { _closeListener() }

		// 3. Bonjour
		await MainActor.run {
			let service = NetService(domain: "local.", type: Self.serviceType, name: serviceId, port: port)
			service.setTXTRecord(NetService.data(fromTXTRecord: txt))
			service.delegate = self
			service.publish()
			self._service = service
		}
		defer {
			DispatchQueue.main.async { [service = _service] in service?.stop() }
		}
		onStatus?("Waiting for iPhone")

		// 4. Accept + pair (blocking, off the main thread)
		return try await withCheckedThrowingContinuation { cont in
			Thread.detachNewThread {
				let client = accept(fd, nil, nil)
				if client < 0 {
					cont.resume(throwing: self._cancelled ? CancellationError() : IDeviceSwiftError(message: "Pairing listener stopped"))
					return
				}
				defer { close(client) }
				self.onStatus?("iPhone connected")

				var peer: UnsafeMutablePointer<RpPairingPeerDeviceC>?
				var rpFile: OpaquePointer?
				let ctx = Unmanaged.passUnretained(self).toOpaque()
				let err = pairable_host_accept_fd(handle, client, Self._pinCallback, ctx, &peer, &rpFile)
				if let err {
					cont.resume(throwing: IDeviceSwiftError(err))
					idevice_error_free(err)
					return
				}
				guard let rpFile else {
					cont.resume(throwing: IDeviceSwiftError(message: "Pairing finished without a record"))
					return
				}
				defer { rp_pairing_file_free(rpFile) }
				if let wErr = rp_pairing_file_write(rpFile, path) {
					cont.resume(throwing: IDeviceSwiftError(wErr))
					idevice_error_free(wErr)
					return
				}
				var result = SelfPairingResult(deviceName: "", deviceModel: "", udid: "")
				if let p = peer {
					result = SelfPairingResult(
						deviceName: p.pointee.name.map { String(cString: $0) } ?? "",
						deviceModel: p.pointee.model.map { String(cString: $0) } ?? "",
						udid: p.pointee.udid.map { String(cString: $0) } ?? ""
					)
					rppairing_peer_device_free(p)
				}
				cont.resume(returning: result)
			}
		}
	}

	/// Stops advertising and aborts a pairing that hasn't started.
	public func cancel() {
		_cancelled = true
		_closeListener()
		DispatchQueue.main.async { [service = _service] in service?.stop() }
	}

	private func _closeListener() {
		_lock.lock()
		let fd = _listenFD
		_listenFD = -1
		_lock.unlock()
		if fd >= 0 {
			shutdown(fd, SHUT_RDWR)
			close(fd)
		}
	}

	public func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
		// -72000 is what NetService reports when iOS's local-network policy denies the advertisement
		// (Local Network permission off for Assign, or the service type not allowed).
		let code = errorDict[NetService.errorCode]?.intValue ?? 0
		if code == -72000 {
			onStatus?("iOS blocked Assign from advertising for pairing (error -72000). Check Settings › Privacy & Security › Local Network › Assign is on, then try again. If it still fails, run the latest Assign Installer on a computer instead; it adds a RemotePairing record over USB, so this step isn't needed.")
		} else {
			onStatus?("Bonjour advertising failed: \(errorDict)")
		}
	}

	private static let _pinCallback: @convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void = { pin, ctx in
		guard let pin, let ctx else { return }
		let host = Unmanaged<SelfPairingHost>.fromOpaque(ctx).takeUnretainedValue()
		let code = String(cString: pin)
		DispatchQueue.main.async { host.onPin?(code) }
	}
}
