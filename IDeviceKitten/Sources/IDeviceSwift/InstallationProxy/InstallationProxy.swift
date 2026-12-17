//
//  InstallationProxy.swift
//  IDeviceKit (MIT) — originally by samara (khcrysalis), 23.04.2025.
//  Extended for Assign: transport selection (RemotePairing tunnel or lockdown over the
//  loopback VPN), streamed AFC upload to PublicStaging, PackageType Developer, and
//  installd error codes surfaced to the user.
//

import Foundation
import SwiftUI
import IDevice
import UIKit.UIApplication

public class InstallationProxy: Identifiable, ObservableObject {
	private let _heartbeat = HeartbeatManager.shared
	private let _uuid = UUID().uuidString
	
	typealias AfcClientHandle = OpaquePointer
	typealias AfcFileHandle = OpaquePointer
	typealias InstallationProxyClientHandle = OpaquePointer
	
	@ObservedObject
	public var viewModel: InstallerStatusViewModel
	
	public init(viewModel: InstallerStatusViewModel) {
		self.viewModel = viewModel
	}
	
	public func install(at url: URL, suspend: Bool = false) async throws {
		setReplacing(suspend)
		try await Task.detached(priority: .utility) { [self] in
			try await withThrowingTaskGroup(of: Void.self) { group in
				group.addTask {
					try await self._install(at: url, suspend: suspend)
				}
				group.addTask {
					try await Task.sleep(nanoseconds: 180_000_000_000)
					throw DirectInstallError.message("The install timed out before it finished, so Assign was not reinstalled. Turn on the loopback VPN and try again.")
				}
				_ = try await group.next()
				group.cancelAll()
			}
		}.value
	}
	
	private func _install(at url: URL, suspend: Bool) async throws {
		let heartbeat = _heartbeat
		var afcClient: AfcClientHandle?
		var installproxy: InstallationProxyClientHandle?
		defer {
			if let afcClient { afc_client_free(afcClient) }
			if let installproxy { installation_proxy_client_free(installproxy) }
		}
		
		guard heartbeat.hasAnyPairing else {
			throw DirectInstallError.notPaired
		}
		
		// 1. Transport
		if heartbeat.isRsd {
			do {
				try heartbeat.ensureRSDTunnelOrThrow()
			} catch {
				throw DirectInstallError.tunnelFailed(String(describing: error))
			}
		} else {
			let probe = heartbeat.checkSocketConnection()
			guard probe.isConnected else {
				throw DirectInstallError.vpnOff(probe.error ?? "")
			}
			if heartbeat.provider == nil {
				heartbeat.start(true)
				for _ in 0..<40 where heartbeat.provider == nil {
					try await Task.sleep(nanoseconds: 100_000_000)
				}
			}
		}
		
		// 2. AFC → PublicStaging
		if heartbeat.isRsd {
			guard let adapter = heartbeat.adapter, let handshake = heartbeat.handshake else {
				throw DirectInstallError.tunnelFailed("No RemotePairing tunnel")
			}
			if let err = afc_client_connect_rsd(adapter, handshake, &afcClient) {
				throw DirectInstallError.ffi("Couldn't open AFC", err)
			}
		} else {
			guard let provider = heartbeat.provider else {
				throw DirectInstallError.tunnelFailed("Couldn't talk to lockdownd at 10.7.0.1:62078. The pairing file may be for a different iPhone, or it has been reset.")
			}
			if let err = afc_client_connect(provider, &afcClient) {
				let first = DirectInstallError.ffi("Couldn't open AFC", err)
				// Name the exact failing step (lockdown connect, StartSession, StartService AFC, AFC connect).
				if let step = ConnectionDiagnostics.firstFailure() {
					throw DirectInstallError.message(first.description + "\n\n" + step)
				}
				throw first
			}
		}
		
		let stagingDir = "PublicStaging"
		if let err = afc_make_directory(afcClient, stagingDir) {
			// Already existing is fine on some versions; only fail if we can't open the file below.
			idevice_error_free(err)
		}
		
		let remotePath = "/\(stagingDir)/\(_uuid).ipa"
		var fileHandle: AfcFileHandle?
		if let err = afc_file_open(afcClient, remotePath, AfcWrOnly, &fileHandle) {
			throw DirectInstallError.ffi("Couldn't create the upload in PublicStaging", err)
		}
		guard let fileHandle else {
			throw DirectInstallError.message("Couldn't create the upload in PublicStaging")
		}
		
		await _set(.sendingPayload)
		
		let reader = try FileHandle(forReadingFrom: url)
		defer { try? reader.close() }
		let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
		let totalSize = max(1, (attrs[.size] as? NSNumber)?.intValue ?? 1)
		var written = 0
		let chunkSize = 4 * 1024 * 1024
		
		while true {
			let chunk = try reader.read(upToCount: chunkSize) ?? Data()
			if chunk.isEmpty { break }
			let err: UnsafeMutablePointer<IdeviceFfiError>? = chunk.withUnsafeBytes { raw in
				afc_file_write(fileHandle, raw.bindMemory(to: UInt8.self).baseAddress, chunk.count)
			}
			if let err {
				_ = afc_file_close(fileHandle)
				throw DirectInstallError.ffi("Upload to the iPhone failed", err)
			}
			written += chunk.count
			let progress = min(1.0, Double(written) / Double(totalSize))
			await MainActor.run { self.viewModel.uploadProgress = progress }
		}
		
		if let err = afc_file_close(fileHandle) {
			throw DirectInstallError.ffi("Upload to the iPhone failed", err)
		}
		
		await _set(.installing)
		
		// 3. installation_proxy
		if heartbeat.isRsd {
			guard let adapter = heartbeat.adapter, let handshake = heartbeat.handshake else {
				throw DirectInstallError.tunnelFailed("No RemotePairing tunnel")
			}
			if let err = installation_proxy_connect_rsd(adapter, handshake, &installproxy) {
				throw DirectInstallError.ffi("Couldn't reach installd", err)
			}
		} else {
			guard let provider = heartbeat.provider else {
				throw DirectInstallError.tunnelFailed("Lost the lockdown connection")
			}
			if let err = installation_proxy_connect(provider, &installproxy) {
				throw DirectInstallError.ffi("Couldn't reach installd", err)
			}
		}
		
		let options = plist_new_dict()
		plist_dict_set_item(options, "PackageType", plist_new_string("Developer"))
		defer { plist_free(options) }

		// `suspend` means this install replaces the running Assign. Do not background the app yet:
		// that freezes the thread waiting on installd, so the install never finishes and no error is shown.
		// Quit only after installd has accepted the package (see the progress callback and the success path).
		_ = SelfInstallExit.suspendBeforeInstall(replacingSelf: suspend)

		let context = Unmanaged.passUnretained(self).toOpaque()
		let installError = remotePath.withCString { cString in
			installation_proxy_install_with_callback(
				installproxy,
				cString,
				options,
				Self._installationProgressCallback,
				context
			)
		}
		
		if let installError {
			throw DirectInstallError.ffi("installd refused the app", installError)
		}
		
		try await Task.sleep(nanoseconds: 350_000_000)
		await _set(.completed(.success(())))
		if SelfInstallExit.exitAfterSuccess(replacingSelf: suspend) {
			await MainActor.run { exit(0) }
		}
	}
	
	private func _set(_ status: InstallerStatusViewModel.InstallerStatus) async {
		await MainActor.run {
			self.viewModel.status = status
		}
	}
	
	nonisolated static private let _installationProgressCallback: @convention(c) (
		UInt64,
		UnsafeMutableRawPointer?
	) -> Void = { progress, context in
		guard let context = context else { return }
		let installer = Unmanaged<InstallationProxy>.fromOpaque(context).takeUnretainedValue()
		Task { @MainActor in
			installer.viewModel.installProgress = Double(progress) / 100.0
			// installd will not finish replacing the open app until this process leaves.
			// 90 means the package is already on the phone; quitting here lets the install complete.
			if SelfInstallExit.exitWhenProgress(replacingSelf: installer.isReplacing(), percent: progress) {
				exit(0)
			}
		}
	}

	/// Whether this install replaces the running Assign. Written before the upload and read from installd's callback.
	private let _replaceLock = NSLock()
	private var _replacingSelf = false
	private func setReplacing(_ value: Bool) {
		_replaceLock.lock()
		_replacingSelf = value
		_replaceLock.unlock()
	}
	private func isReplacing() -> Bool {
		_replaceLock.lock()
		defer { _replaceLock.unlock() }
		return _replacingSelf
	}
}
