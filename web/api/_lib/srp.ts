// Part of Assign (GPL-3.0-or-later). SRP-6a client maths for Apple's GrandSlam login (2048-bit group, SHA-256).
// Protocol logic ported from Impactor's plume_core (https://github.com/claration/impactor, MPL-2.0); this file is also available under MPL-2.0.
// No network or storage here, so it can be unit-tested with fixed vectors.
import crypto from "node:crypto";

/** Anything that can hold bytes. plist's <data> comes back as a plain Uint8Array (not a Buffer), so every byte input is normalised through bytes(). */
export type ByteLike = Uint8Array | ArrayBuffer | readonly number[];

/** Normalise any byte container to a real Buffer. Strings are rejected on purpose: a hex string and raw bytes must never be mixed up. */
export function bytes(x: ByteLike | null | undefined, what = "value"): Buffer {
  if (x == null || typeof x === "string") throw new TypeError("Expected bytes for " + what + ", got " + (x == null ? String(x) : "string"));
  if (x instanceof ArrayBuffer) return Buffer.from(x);
  if (ArrayBuffer.isView(x)) return Buffer.from(x.buffer, x.byteOffset, x.byteLength);
  if (Array.isArray(x)) return Buffer.from(x);
  throw new TypeError("Expected bytes for " + what);
}
/** Bytes to lowercase hex. Works on Buffer, Uint8Array and plain arrays (Uint8Array.toString("hex") ignores its argument and prints "1,2,3"). */
export const hex = (b: ByteLike): string => bytes(b).toString("hex");
/** Big-endian bytes to bigint. */
export const toBig = (b: ByteLike): bigint => BigInt("0x" + (hex(b) || "0"));
/** bigint to big-endian bytes, left-padded with zeros to at least pad bytes. */
export const toBuf = (n: bigint, pad = 0): Buffer => {
  let h = n.toString(16); if (h.length % 2) h = "0" + h;
  const b = Buffer.from(h, "hex");
  return pad && b.length < pad ? Buffer.concat([Buffer.alloc(pad - b.length), b]) : b;
};

export const N = BigInt("0xAC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B855F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA71D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748544523B524B0D57D5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB694B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73");
export const N_BYTES = 256;
export const g = 2n;
export const H = (...b: ByteLike[]): Buffer => { const h = crypto.createHash("sha256"); for (const x of b) h.update(bytes(x)); return h.digest(); };
export const hmac = (k: ByteLike, ...d: ByteLike[]): Buffer => { const h = crypto.createHmac("sha256", bytes(k)); d.forEach(x => h.update(bytes(x))); return h.digest(); };
export function modpow(b: bigint, e: bigint, m: bigint) { let r = 1n; b %= m; while (e > 0n) { if (e & 1n) r = (r * b) % m; e >>= 1n; b = (b * b) % m; } return r; }

/** Client public value A = g^a mod N, as bytes. */
export const publicA = (a: bigint): Buffer => toBuf(modpow(g, a, N));

export type SrpInit = { s: ByteLike; B: ByteLike; i: number; sp?: string };
export type SrpProof = { M1: Buffer; M2: Buffer; K: Buffer; A: Buffer };

/** Password to the SRP "p" value: SHA-256, optionally hex-encoded (s2k_fo), then PBKDF2-HMAC-SHA256 with Apple's salt and iteration count. */
export function derivePassword(password: string, salt: ByteLike, iterations: number, protocol: string): Buffer {
  if (!Number.isInteger(iterations) || iterations < 1) throw new TypeError("Apple sent an invalid iteration count");
  let digest: Buffer = H(Buffer.from(password, "utf8"));
  if (protocol === "s2k_fo") digest = Buffer.from(digest.toString("hex"), "utf8");
  return crypto.pbkdf2Sync(digest, bytes(salt, "salt"), iterations, 32, "sha256");
}

/** Computes the client proof M1 and the expected server proof M2 for the user, password, our private value a and Apple's init response. */
export function srpProof(user: string, password: string, a: bigint, init: SrpInit): SrpProof {
  const A = publicA(a);
  const s = bytes(init.s, "salt"), Bb = bytes(init.B, "B");
  const p = derivePassword(password, s, init.i, init.sp || "s2k");
  const nB = toBuf(N), B = toBig(Bb);
  if (B % N === 0n) throw new Error("Invalid server challenge");
  const k = toBig(H(nB, toBuf(g, nB.length)));
  // u = H(PAD(A) | PAD(B)) as in pysrp with rfc5054 (A is always 256 bytes here; B is padded in case Apple drops a leading zero).
  const u = toBig(H(toBuf(toBig(A), N_BYTES), toBuf(B, N_BYTES)));
  if (u === 0n) throw new Error("Invalid server challenge");
  const x = toBig(H(s, H(Buffer.from(":"), p)));
  const kgx = (k * modpow(g, x, N)) % N;
  const S = modpow(((B % N) + N - kgx) % N, a + u * x, N);
  const K = H(toBuf(S));
  // RFC 5054 / Apple: H(N) xor H(PAD(g)), with g left-padded to the length of N. Hashing the 1-byte g here gives a wrong M1,
  // which Apple reports as "Enter the correct password" (-20101).
  const hN = H(nB), hg = H(toBuf(g, nB.length));
  const hx = Buffer.from(hN.map((v, i) => v ^ hg[i]));
  // A and B go into M1 as minimal big-endian bytes (no padding), like pysrp's long_to_bytes and the Rust srp crate.
  const M1 = H(hx, H(Buffer.from(user, "utf8")), s, toBuf(toBig(A)), toBuf(B), K);
  const M2 = H(A, M1, K);
  return { M1, M2, K, A };
}

/** Decrypts the "spd" blob from the complete step (AES-256-CBC, key and IV derived from K with HMAC-SHA256). */
export function decryptSpd(K: ByteLike, spd: ByteLike): Buffer {
  const key = hmac(K, Buffer.from("extra data key:"));
  const iv = hmac(K, Buffer.from("extra data iv:")).subarray(0, 16);
  const dc = crypto.createDecipheriv("aes-256-cbc", key, iv);
  return Buffer.concat([dc.update(bytes(spd, "spd")), dc.final()]);
}
