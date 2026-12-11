//
//  CSRBuilder.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  RSA-2048 key generation and a hand-rolled PKCS#10 certificate signing request.
//

import Foundation
import Security

enum CSRBuilder {
	struct KeyPair {
		let privateKey: SecKey
		/// PKCS#1 RSAPrivateKey DER
		let privateKeyDER: Data
	}

	static func generateKey() throws -> KeyPair {
		var error: Unmanaged<CFError>?
		let attrs: [String: Any] = [
			kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
			kSecAttrKeySizeInBits as String: 2048
		]
		guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else {
			throw error!.takeRetainedValue() as Error
		}
		guard let der = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
			throw error!.takeRetainedValue() as Error
		}
		return KeyPair(privateKey: key, privateKeyDER: der)
	}

	static func privateKey(fromDER der: Data) -> SecKey? {
		let attrs: [String: Any] = [
			kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
			kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
			kSecAttrKeySizeInBits as String: 2048
		]
		return SecKeyCreateWithData(der as CFData, attrs as CFDictionary, nil)
	}

	static func pem(_ der: Data, label: String) -> String {
		let b64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
		return "-----BEGIN \(label)-----\n\(b64)\n-----END \(label)-----\n"
	}

	// MARK: DER helpers
	private static func length(_ n: Int) -> [UInt8] {
		if n < 0x80 { return [UInt8(n)] }
		var bytes: [UInt8] = []
		var v = n
		while v > 0 { bytes.insert(UInt8(v & 0xff), at: 0); v >>= 8 }
		return [0x80 | UInt8(bytes.count)] + bytes
	}
	private static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] { [tag] + length(content.count) + content }
	private static func seq(_ parts: [UInt8]...) -> [UInt8] { tlv(0x30, parts.flatMap { $0 }) }
	private static func derSet(_ parts: [UInt8]...) -> [UInt8] { tlv(0x31, parts.flatMap { $0 }) }
	private static let oidRSA: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]
	private static let oidSHA256RSA: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B]
	private static let null: [UInt8] = [0x05, 0x00]

	private static func rdn(_ oid: [UInt8], _ value: String, tag: UInt8) -> [UInt8] {
		derSet(seq(oid, tlv(tag, Array(value.utf8))))
	}

	/// PEM-encoded PKCS#10 CSR for the key.
	static func makeCSR(for key: SecKey, commonName: String) throws -> String {
		guard let pub = SecKeyCopyPublicKey(key) else { throw AppleIDError.parse("public key") }
		var error: Unmanaged<CFError>?
		guard let pkcs1 = SecKeyCopyExternalRepresentation(pub, &error) as Data? else {
			throw error!.takeRetainedValue() as Error
		}
		let spki = seq(seq(oidRSA, null), tlv(0x03, [0x00] + Array(pkcs1)))
		let name = seq(
			rdn([0x06, 0x03, 0x55, 0x04, 0x06], "US", tag: 0x13),
			rdn([0x06, 0x03, 0x55, 0x04, 0x03], commonName, tag: 0x0C)
		)
		let info = seq([0x02, 0x01, 0x00], name, spki, [0xA0, 0x00])
		guard let sig = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(info) as CFData, &error) as Data? else {
			throw error!.takeRetainedValue() as Error
		}
		let csr = seq(info, seq(oidSHA256RSA, null), tlv(0x03, [0x00] + Array(sig)))
		return pem(Data(csr), label: "CERTIFICATE REQUEST")
	}
}
