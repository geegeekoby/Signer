//
//  WireGuardLoopback.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Lets the official WireGuard app act as the loopback VPN: Assign keeps two X25519 key pairs in the
//  Keychain, writes a tunnel config ("Assign") for WireGuard to import, and runs the in-app
//  responder (native/assign-wg) on 127.0.0.1:51820 while Assign is open.
//

import Foundation
import SwiftUI
import UIKit
import CryptoKit
import Security
import CoreImage
import CoreImage.CIFilterBuiltins
import IDeviceSwift

enum LoopbackVPNKind: String, CaseIterable, Identifiable {
	case wireguard
	case localdevvpn
	var id: String { rawValue }
}

@MainActor
final class WireGuardLoopback: ObservableObject {
	static let shared = WireGuardLoopback()
	static let kindKey = "Assign.direct.vpnKind"
	static let tunnelName = "Assign"
	static let interfaceAddress = "10.7.0.10/32"
	static let appStoreURL = URL(string: "https://apps.apple.com/nz/app/wireguard/id1441195209")!

	@Published private(set) var stats = WireGuardResponderStats()
	@Published private(set) var startError: Int32 = 0

	private let _service = "com.geegeekoby.assign.wireguard"

	private init() {}

	var kind: LoopbackVPNKind {
		LoopbackVPNKind(rawValue: UserDefaults.standard.string(forKey: Self.kindKey) ?? "") ?? .wireguard
	}

	// MARK: Keys
	private var _responderPrivate: Data { _key("responder") }
	private var _clientPrivate: Data { _key("client") }

	private func _public(_ privateKey: Data) -> Data {
		(try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey).publicKey.rawRepresentation) ?? Data()
	}

	private func _key(_ account: String) -> Data {
		if let data = _keychainRead(account), data.count == 32 { return data }
		// Fallback copy so a Keychain hiccup never silently changes the keys WireGuard was given.
		let fallbackKey = "Assign.wireguard.fallback." + account
		if let data = UserDefaults.standard.data(forKey: fallbackKey), data.count == 32 {
			_keychainWrite(account, data)
			return data
		}
		let fresh = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
		if !_keychainWrite(account, fresh) {
			UserDefaults.standard.set(fresh, forKey: fallbackKey)
		}
		return fresh
	}

	private func _keychainRead(_ account: String) -> Data? {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: _service,
			kSecAttrAccount as String: account,
			kSecReturnData as String: true,
			kSecMatchLimit as String: kSecMatchLimitOne,
		]
		var out: CFTypeRef?
		guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
		return out as? Data
	}

	@discardableResult
	private func _keychainWrite(_ account: String, _ data: Data) -> Bool {
		_keychainDelete(account)
		let item: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: _service,
			kSecAttrAccount as String: account,
			kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
			kSecValueData as String: data,
		]
		return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
	}

	private func _keychainDelete(_ account: String) {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: _service,
			kSecAttrAccount as String: account,
		]
		SecItemDelete(query as CFDictionary)
	}

	/// Makes new keys. The tunnel has to be added to WireGuard again afterwards.
	func resetKeys() {
		for account in ["responder", "client"] {
			_keychainDelete(account)
			UserDefaults.standard.removeObject(forKey: "Assign.wireguard.fallback." + account)
		}
		WireGuardResponder.stop()
		ensureRunning()
	}

	// MARK: Config
	var config: String {
		"""
		[Interface]
		PrivateKey = \(_clientPrivate.base64EncodedString())
		Address = \(Self.interfaceAddress)

		[Peer]
		PublicKey = \(_public(_responderPrivate).base64EncodedString())
		AllowedIPs = 10.7.0.1/32
		Endpoint = 127.0.0.1:\(WireGuardResponder.port)
		PersistentKeepalive = 25

		"""
	}

	/// Writes Assign.conf (WireGuard names the tunnel after the file) for the share sheet.
	func configFile() throws -> URL {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WireGuardExport", isDirectory: true)
		try? FileManager.default.removeItem(at: dir)
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		let url = dir.appendingPathComponent(Self.tunnelName + ".conf")
		try config.write(to: url, atomically: true, encoding: .utf8)
		return url
	}

	func qrImage() -> UIImage? {
		let filter = CIFilter.qrCodeGenerator()
		filter.message = Data(config.utf8)
		filter.correctionLevel = "M"
		guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
			  let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
		return UIImage(cgImage: cg)
	}

	// MARK: Responder
	/// Starts the responder when WireGuard is the chosen loopback VPN. Cheap to call often.
	func ensureRunning() {
		guard kind == .wireguard else { return }
		startError = WireGuardResponder.start(privateKey: _responderPrivate, peerPublicKey: _public(_clientPrivate))
		refreshStats()
	}

	func stop() {
		WireGuardResponder.stop()
		refreshStats()
	}

	func refreshStats() {
		let fresh = WireGuardResponder.stats()
		if fresh != stats { stats = fresh }
	}
}
