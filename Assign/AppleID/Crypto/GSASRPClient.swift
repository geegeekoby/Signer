//
//  GSASRPClient.swift
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Protocol logic ported to Swift from Impactor's plume_core / omnisette
//  (https://github.com/claration/impactor, MPL-2.0, (c) Samara M and contributors).
//  This file is also made available under the Mozilla Public License 2.0;
//  see docs/licences/MPL-2.0.txt.
//  SRP-6a (RFC 5054 2048-bit group, SHA-256) in the variant Apple's GrandSlam (GSA) uses.
//

import Foundation

/// SRP-6a client in the shape Apple's GSA endpoint expects:
/// x = H(s | H(":" | P)) where P = PBKDF2-SHA256(SHA256(password), s, i) (no username in x),
/// k = H(N | PAD(g)), u = H(PAD(A) | PAD(B)), K = H(S), M1 = H(H(N) xor H(PAD(g)) | H(I) | s | A | B | K), M2 = H(A | M1 | K).
struct GSASRPClient {
	static let N = BigUInt(hex: """
	AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310D\
	CD7F48A9DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B855F97993EC975EEAA80D740ADBF4FF7473\
	59D041D5C33EA71D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748544523B524B0D57D5EA7\
	7A2775D2ECFA032CFBDBF52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB694B5C8\
	03D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73
	""")!
	static let g = BigUInt(2)

	let a: BigUInt
	let A: [UInt8]

	/// - Parameter privateKey: optional fixed 32-byte secret (tests only).
	init(privateKey: [UInt8]? = nil) {
		var aBytes = privateKey ?? AppleIDCrypto.randomBytes(32)
		var a = BigUInt(bytes: aBytes)
		var A = GSASRPClient.g.power(a, modulus: GSASRPClient.N).bytes()
		// Keep A a full 256 bytes so padded and unpadded encodings agree.
		while privateKey == nil && A.count != 256 {
			aBytes = AppleIDCrypto.randomBytes(32)
			a = BigUInt(bytes: aBytes)
			A = GSASRPClient.g.power(a, modulus: GSASRPClient.N).bytes()
		}
		self.a = a
		self.A = A
	}

	struct Proof {
		let M1: [UInt8]
		let expectedM2: [UInt8]
		let K: [UInt8]
	}

	/// Derives P from the account password as GSA's "s2k" / "s2k_fo" protocols specify.
	static func derivePassword(_ password: String, salt: [UInt8], iterations: Int, protocolName: String) throws -> [UInt8] {
		var digest = AppleIDCrypto.sha256(Array(password.utf8))
		if protocolName == "s2k_fo" {
			digest = Array(AppleIDCrypto.hex(digest).utf8)
		}
		return try AppleIDCrypto.pbkdf2SHA256(password: digest, salt: salt, iterations: iterations)
	}

	func process(username: String, derivedPassword p: [UInt8], salt s: [UInt8], serverB Bbytes: [UInt8]) -> Proof? {
		let H = AppleIDCrypto.sha256
		let N = GSASRPClient.N
		let g = GSASRPClient.g
		let nBytes = N.bytes()
		let B = BigUInt(bytes: Bbytes)
		guard !(B % N).isZero else { return nil }

		let k = BigUInt(bytes: H(nBytes + g.bytes(padTo: nBytes.count)))
		// u = H(PAD(A) | PAD(B)), both padded to the length of N (RFC 5054), as the web signer does.
		let Apad = BigUInt(bytes: A).bytes(padTo: nBytes.count)
		let Bpad = B.bytes(padTo: nBytes.count)
		let u = BigUInt(bytes: H(Apad + Bpad))
		guard !u.isZero else { return nil }
		let x = BigUInt(bytes: H(s + H(Array(":".utf8) + p)))

		let kgx = (k * g.power(x, modulus: N)) % N
		let base = ((B % N) + N - kgx) % N
		let S = base.power(a + u * x, modulus: N)
		let K = H(S.bytes())

		let hN = H(nBytes)
		// RFC 5054 / Apple: H(N) xor H(PAD(g)), g left-padded to the length of N. Hashing the 1-byte g gives a wrong M1,
		// which Apple reports as "Enter the correct password" (-22406 / -20101).
		let hg = H(g.bytes(padTo: nBytes.count))
		let hxor = zip(hN, hg).map { $0 ^ $1 }
		// A and B go into M1 as minimal big-endian bytes (no padding), like pysrp and the web signer.
		let M1 = H(hxor + H(Array(username.utf8)) + s + BigUInt(bytes: A).bytes() + B.bytes() + K)
		let M2 = H(A + M1 + K)
		return Proof(M1: M1, expectedM2: M2, K: K)
	}
}
