//
//  AppleIDCrypto.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Protocol logic ported to Swift from Impactor's plume_core / omnisette
//  (https://github.com/claration/impactor, MPL-2.0, (c) Samara M and contributors).
//  This file is also made available under the Mozilla Public License 2.0;
//  see docs/licences/MPL-2.0.txt.
//

import Foundation
import CryptoKit
import CommonCrypto

enum AppleIDCryptoError: Error, LocalizedError {
	case pbkdf2Failed
	case aesFailed(Int32)
	case badToken

	var errorDescription: String? {
		switch self {
		case .pbkdf2Failed: return "Password key derivation failed."
		case .aesFailed(let s): return "Decryption failed (\(s))."
		case .badToken: return "Apple returned a token in an unknown format."
		}
	}
}

enum AppleIDCrypto {
	static func sha256(_ data: [UInt8]) -> [UInt8] {
		Array(SHA256.hash(data: Data(data)))
	}

	static func hmacSHA256(key: [UInt8], _ parts: [UInt8]...) -> [UInt8] {
		var h = HMAC<SHA256>(key: SymmetricKey(data: Data(key)))
		for p in parts { h.update(data: Data(p)) }
		return Array(h.finalize())
	}

	static func pbkdf2SHA256(password: [UInt8], salt: [UInt8], iterations: Int, length: Int = 32) throws -> [UInt8] {
		var out = [UInt8](repeating: 0, count: length)
		let status = password.withUnsafeBufferPointer { pw -> Int32 in
			salt.withUnsafeBufferPointer { s -> Int32 in
				pw.baseAddress!.withMemoryRebound(to: Int8.self, capacity: password.count) { pwp in
					CCKeyDerivationPBKDF(
						CCPBKDFAlgorithm(kCCPBKDF2),
						pwp, password.count,
						s.baseAddress, salt.count,
						CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
						UInt32(iterations),
						&out, length
					)
				}
			}
		}
		guard status == Int32(kCCSuccess) else { throw AppleIDCryptoError.pbkdf2Failed }
		return out
	}

	static func aes256CBCDecrypt(key: [UInt8], iv: [UInt8], data: [UInt8]) throws -> [UInt8] {
		var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
		var moved = 0
		let status = CCCrypt(
			CCOperation(kCCDecrypt),
			CCAlgorithm(kCCAlgorithmAES),
			CCOptions(kCCOptionPKCS7Padding),
			key, key.count,
			iv,
			data, data.count,
			&out, out.count,
			&moved
		)
		guard status == Int32(kCCSuccess) else { throw AppleIDCryptoError.aesFailed(status) }
		return Array(out.prefix(moved))
	}

	/// Decrypts Apple's "XYZ" app-token envelope: "XYZ" | iv(16) | ciphertext | tag(16), AES-256-GCM with "XYZ" as AAD.
	static func decryptAppToken(_ et: [UInt8], sessionKey: [UInt8]) throws -> [UInt8] {
		guard et.count >= 3 + 16 + 16, Array(et[0..<3]) == Array("XYZ".utf8), sessionKey.count == 32 else {
			throw AppleIDCryptoError.badToken
		}
		let iv = Array(et[3..<19])
		let body = Array(et[19...])
		let ciphertext = Array(body.prefix(body.count - 16))
		let tag = Array(body.suffix(16))
		let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: Data(iv)), ciphertext: Data(ciphertext), tag: Data(tag))
		let plain = try AES.GCM.open(box, using: SymmetricKey(data: Data(sessionKey)), authenticating: Data("XYZ".utf8))
		return Array(plain)
	}

	static func randomBytes(_ n: Int) -> [UInt8] {
		var b = [UInt8](repeating: 0, count: n)
		_ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
		return b
	}

	static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
}
