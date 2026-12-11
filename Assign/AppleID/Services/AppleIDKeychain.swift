//
//  AppleIDKeychain.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Every Apple ID secret (password, tokens, anisette identity, signing keys) lives only in the Keychain.
//

import Foundation
import Security

enum AppleIDKeychain {
	private static let service = "com.geegeekoby.assign.appleid"

	static func set(_ data: Data, for account: String) {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: account
		]
		SecItemDelete(query as CFDictionary)
		var add = query
		add[kSecValueData as String] = data
		add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
		SecItemAdd(add as CFDictionary, nil)
	}

	static func get(_ account: String) -> Data? {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: account,
			kSecReturnData as String: true,
			kSecMatchLimit as String: kSecMatchLimitOne
		]
		var out: CFTypeRef?
		guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
		return out as? Data
	}

	static func remove(_ account: String) {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: account
		]
		SecItemDelete(query as CFDictionary)
	}

	static func removeAll() {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service
		]
		SecItemDelete(query as CFDictionary)
	}

	static func setCodable<T: Encodable>(_ value: T, for account: String) {
		if let data = try? JSONEncoder().encode(value) { set(data, for: account) }
	}

	static func getCodable<T: Decodable>(_ type: T.Type, _ account: String) -> T? {
		guard let data = get(account) else { return nil }
		return try? JSONDecoder().decode(type, from: data)
	}
}
