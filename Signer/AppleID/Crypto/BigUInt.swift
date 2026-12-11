//
//  BigUInt.swift
//  Signer
//
//  Part of Signer (GPL-3.0-or-later).
//  Minimal arbitrary-precision unsigned integer, just enough for SRP-6a.
//

import Foundation

/// Little-endian base-2^32 unsigned big integer.
struct BigUInt: Equatable {
	private(set) var limbs: [UInt32]

	init(_ v: UInt32 = 0) { limbs = v == 0 ? [] : [v]; }
	init(limbs: [UInt32]) { self.limbs = limbs; normalize() }

	/// Big-endian bytes.
	init(bytes: [UInt8]) {
		var out: [UInt32] = []
		out.reserveCapacity(bytes.count / 4 + 1)
		var i = bytes.count
		while i > 0 {
			let start = max(0, i - 4)
			var w: UInt32 = 0
			for b in bytes[start..<i] { w = (w << 8) | UInt32(b) }
			out.append(w)
			i = start
		}
		self.init(limbs: out)
	}

	init?(hex: String) {
		var bytes: [UInt8] = []
		var s = hex.filter { !$0.isWhitespace }
		if s.count % 2 == 1 { s = "0" + s }
		var idx = s.startIndex
		while idx < s.endIndex {
			let next = s.index(idx, offsetBy: 2)
			guard let b = UInt8(s[idx..<next], radix: 16) else { return nil }
			bytes.append(b)
			idx = next
		}
		self.init(bytes: bytes)
	}

	var isZero: Bool { limbs.isEmpty }

	private mutating func normalize() {
		while let last = limbs.last, last == 0 { limbs.removeLast() }
	}

	/// Big-endian bytes without leading zeros (empty for zero is avoided: returns [0]).
	func bytes(padTo length: Int = 0) -> [UInt8] {
		var out: [UInt8] = []
		out.reserveCapacity(limbs.count * 4)
		for w in limbs.reversed() {
			out.append(UInt8(truncatingIfNeeded: w >> 24))
			out.append(UInt8(truncatingIfNeeded: w >> 16))
			out.append(UInt8(truncatingIfNeeded: w >> 8))
			out.append(UInt8(truncatingIfNeeded: w))
		}
		var firstNonZero = 0
		while firstNonZero < out.count && out[firstNonZero] == 0 { firstNonZero += 1 }
		var trimmed = Array(out[firstNonZero...])
		if trimmed.isEmpty { trimmed = [0] }
		if trimmed.count < length {
			trimmed = [UInt8](repeating: 0, count: length - trimmed.count) + trimmed
		}
		return trimmed
	}

	var bitWidth: Int {
		guard let last = limbs.last else { return 0 }
		return limbs.count * 32 - last.leadingZeroBitCount
	}

	func bit(_ i: Int) -> Bool {
		let w = i / 32
		guard w < limbs.count else { return false }
		return (limbs[w] >> UInt32(i % 32)) & 1 == 1
	}

	static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
		if a.count != b.count { return a.count < b.count ? -1 : 1 }
		var i = a.count - 1
		while i >= 0 {
			if a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
			i -= 1
		}
		return 0
	}

	static func < (a: BigUInt, b: BigUInt) -> Bool { compare(a.limbs, b.limbs) < 0 }

	static func + (a: BigUInt, b: BigUInt) -> BigUInt {
		let n = max(a.limbs.count, b.limbs.count)
		var out = [UInt32](repeating: 0, count: n + 1)
		var carry: UInt64 = 0
		for i in 0..<n {
			let x = UInt64(i < a.limbs.count ? a.limbs[i] : 0)
			let y = UInt64(i < b.limbs.count ? b.limbs[i] : 0)
			let s = x + y + carry
			out[i] = UInt32(truncatingIfNeeded: s)
			carry = s >> 32
		}
		out[n] = UInt32(truncatingIfNeeded: carry)
		return BigUInt(limbs: out)
	}

	/// a - b, requires a >= b.
	static func - (a: BigUInt, b: BigUInt) -> BigUInt {
		precondition(compare(a.limbs, b.limbs) >= 0, "BigUInt underflow")
		var out = a.limbs
		var borrow: Int64 = 0
		for i in 0..<out.count {
			let y = Int64(i < b.limbs.count ? b.limbs[i] : 0)
			var d = Int64(out[i]) - y - borrow
			if d < 0 { d += 1 << 32; borrow = 1 } else { borrow = 0 }
			out[i] = UInt32(truncatingIfNeeded: d)
		}
		return BigUInt(limbs: out)
	}

	static func * (a: BigUInt, b: BigUInt) -> BigUInt {
		if a.isZero || b.isZero { return BigUInt() }
		var out = [UInt32](repeating: 0, count: a.limbs.count + b.limbs.count)
		for i in 0..<a.limbs.count {
			var carry: UInt64 = 0
			let x = UInt64(a.limbs[i])
			for j in 0..<b.limbs.count {
				let t = x &* UInt64(b.limbs[j]) &+ UInt64(out[i + j]) &+ carry
				out[i + j] = UInt32(truncatingIfNeeded: t)
				carry = t >> 32
			}
			var k = i + b.limbs.count
			while carry != 0 {
				let t = UInt64(out[k]) &+ carry
				out[k] = UInt32(truncatingIfNeeded: t)
				carry = t >> 32
				k += 1
			}
		}
		return BigUInt(limbs: out)
	}

	private static func shiftLeft(_ a: [UInt32], _ s: Int) -> [UInt32] {
		guard s > 0 else { return a }
		var out = [UInt32](repeating: 0, count: a.count + 1)
		for i in 0..<a.count {
			out[i] |= a[i] << UInt32(s)
			out[i + 1] = a[i] >> UInt32(32 - s)
		}
		return out
	}

	private static func shiftRight(_ a: [UInt32], _ s: Int) -> [UInt32] {
		guard s > 0 else { return a }
		var out = [UInt32](repeating: 0, count: a.count)
		for i in 0..<a.count {
			out[i] = a[i] >> UInt32(s)
			if i + 1 < a.count { out[i] |= a[i + 1] << UInt32(32 - s) }
		}
		return out
	}

	/// a mod m (Knuth algorithm D, after Hacker's Delight divmnu).
	static func % (a: BigUInt, m: BigUInt) -> BigUInt {
		precondition(!m.isZero, "division by zero")
		if compare(a.limbs, m.limbs) < 0 { return a }
		if m.limbs.count == 1 {
			let d = UInt64(m.limbs[0])
			var r: UInt64 = 0
			for w in a.limbs.reversed() { r = ((r << 32) | UInt64(w)) % d }
			return BigUInt(UInt32(r))
		}
		let s = m.limbs.last!.leadingZeroBitCount
		let v = Array(shiftLeft(m.limbs, s).prefix(m.limbs.count))
		var u = shiftLeft(a.limbs, s)
		if s == 0 { u.append(0) }
		let n = v.count
		let b: UInt64 = 1 << 32
		var j = u.count - n - 1
		while j >= 0 {
			let num = (UInt64(u[j + n]) << 32) | UInt64(u[j + n - 1])
			var qhat = num / UInt64(v[n - 1])
			var rhat = num % UInt64(v[n - 1])
			while qhat >= b || qhat * UInt64(v[n - 2]) > ((rhat << 32) | UInt64(u[j + n - 2])) {
				qhat -= 1
				rhat += UInt64(v[n - 1])
				if rhat >= b { break }
			}
			var k: Int64 = 0
			var t: Int64 = 0
			for i in 0..<n {
				let p = qhat &* UInt64(v[i])
				t = Int64(u[i + j]) - k - Int64(p & 0xFFFF_FFFF)
				u[i + j] = UInt32(truncatingIfNeeded: t)
				k = Int64(p >> 32) - (t >> 32)
			}
			t = Int64(u[j + n]) - k
			u[j + n] = UInt32(truncatingIfNeeded: t)
			if t < 0 {
				k = 0
				for i in 0..<n {
					t = Int64(u[i + j]) + Int64(v[i]) + k
					u[i + j] = UInt32(truncatingIfNeeded: t)
					k = t >> 32
				}
				u[j + n] = UInt32(truncatingIfNeeded: Int64(u[j + n]) + k)
			}
			j -= 1
		}
		return BigUInt(limbs: shiftRight(Array(u.prefix(n)), s))
	}

	func power(_ e: BigUInt, modulus m: BigUInt) -> BigUInt {
		var result = BigUInt(1) % m
		let base = self % m
		let bits = e.bitWidth
		var i = bits - 1
		while i >= 0 {
			result = (result * result) % m
			if e.bit(i) { result = (result * base) % m }
			i -= 1
		}
		return result
	}
}
