// Known-answer and round-trip tests for the GrandSlam SRP-6a maths (2048-bit group, SHA-256).
// The vectors come from pysrp's pure-Python module (srp._pysrp with rfc5054_enable() and no_username_in_x(), SHA-256, NG_2048),
// configured exactly as the widely used gsa.py clients do, and each was accepted by pysrp's own Verifier (server side).
// An earlier hand-written Python reference shared our mistake (H(g) instead of H(PAD(g)) in M1), so these replace it.
// Regenerate with /workspace/signer/srpcheck/gen_vectors.py (not part of the deploy).
import test from "node:test";
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { bytes, hex, toBig, toBuf, srpProof, decryptSpd, derivePassword, hmac, N, g, modpow } from "../api/_lib/srp.js";

const VECTORS: { proto: string; user: string; pw: string; salt: string; iters: number; a: string; B: string; A: string; K: string; M1: string; M2: string }[] = [{"proto": "s2k", "user": "Alice.Example@iCloud.com", "pw": "Correct Horse 9!", "salt": "000102030405060708090a0b0c0d0e0f", "iters": 20000, "a": "60975527035cf2ad1989806f0407210bc81edc04e2762a56afd529ddda2d4393", "B": "2b33e0d19018b4b2be1a1e705894eb07c5a4012bd17a882f5d6f11d88883efad6a12106f7dd059b605fd6a096688af704c9d20449e546877c2fc5a5008988137ae5fb817371691f572430c6d53b417829d7fd38215a3ac9e3208f2aec1bf2b0b4f8bf744a04d0186e65ba32e0e9cf062c0cb3a320d9ade5f40a0da9724e21ceb57317423bd363cd91d43a37bbffb813e2e0373ad1ba798f21bccc8cb41b4f6f0f0536509d315a879fcf117e4f31da79096a61a13970c58c3ea4f4aa30fc14c16cece010cb7bdfc4e99db3a4e7406db758fbf7f0621644a9041774558decbc522042c483b9696cfa6153acf36516a05754a07282be9ce57ef4a079789e6be4587", "A": "4b700f8d48e69c9aae40c684ac7c7c03121e2b7602eb4c3514804ccada0ed4019193a351ecc65a6f854ede91eb096e721b22d701c7adc64e9cedacd75f2e26bb2f5e45dd53dc8dbeafffe82aa49fca0573444691212537a73cf80e25039258205a7edf4749b30adaf25877c62fcd09d6613598bcd4baf2a9727a53706a278148992b2abb23ad5d512d269e16ca11bc0895b5a3b5ec4721cde40a8c39c796e94f0be86dbbeb33da7037018983921aba3f5053195d5ac1da4e567e3c0e75d9e0609f92e850657b2be4771f415b9cacc5c1ecedc30133bf6474f5022c6519d780760ca4d8d3b966b034bd73877c1b3b33f474b9c3c5299a1968f3e6cd3bfe84445a", "K": "253ee99079659c5b4580dc5c917172067298bd24db0787bf4e9122ce8539a0e2", "M1": "e420778cb466fe611d45b43696aab5a1ea231401edbc2d9b9b0dc480fa4cc30f", "M2": "c66274ab2775a629130b1e65fcb2d76e547ad343793b3fac7a421db1a8392c3c"}, {"proto": "s2k_fo", "user": "bob@example.com", "pw": "hunter2 \u00fcn\u00ef", "salt": "101112131415161718191a1b1c1d1e1f", "iters": 1000, "a": "1f2e3d4c5b6a79881726354453627180918273645546372819aabbccddeeff01", "B": "7ef840c435a001d703e61b541e85afc6c3eac287a9f07732a6db42a7d07c32cb0198d7b7b08b061595669018ef3d2b158205b4d5f1ec454e46d5f03cebd185a69604bebf5d03824060b22d0880c41019df210061e3964dfdbdd6b44844a778db145a230911709bbd9648515f5b251355dc8163901dff88906019e177cecf480198c1f42f2e4e27bd25e3fdde4f66c10576276c69b142731bb0f194ce1c6b1ddc6e274de7c1db2712761a7373e563daeb2f13a28dbce46cdb119a4a54a47f6caebb14bfcf2047fa24c2e76836e044cd2eeef7889011a89a472bf38599fde93ffe4245b3ca4821f28679a9380caa131f83570e98a25ce43212f58b97c3da40f738", "A": "40891701014062d4874d7c0178e62e3e6cfaf8c7fb7eb22b1b430bdce37ebbf0ba3863925d61f4f378b47bb2cae6e5132858b2f9cb30942c9b2896cc1de550419410707593976f5b3a34110f54ffa06e24c65b8b60d79adbfe96fbd987e1ce1353173d633098d5422356ae0e3bde06ee3b24e28a8742d2708fd77bb76292148f46f184ced461dcbc5131a7d65a68a8962802f79dc4b583cf66edcb031de2b15ba9ef78a0bba4515bc443147ac863e3e6d6a1bbfbb3eb4b5fe841fa5cdd1ccc039a36c60d3847d0de2af255cc0a1542a0e034fab37648a89515a451fedd0d67bb85edfa71257d7f6d2054d97bab560ea4e1a6f8b32a56f94cfe6366541f1f5ed7", "K": "027dfacf8576921dcc7bd4d532a21ea3d3e9b1ef30bdf9f908a4984567c813ed", "M1": "c4d15c562a268df4991b10ee482de18f470259eb1653c6033d4315153784ea02", "M2": "41df3f511970e69ac66aa486277731cd93246b136364a53b4510ab9cf73f0379"}];

test("bytes/hex/toBig accept Buffer, Uint8Array and number[] alike", () => {
  const raw = [0x11, 0xce, 0x44, 0xe5];
  for (const v of [Buffer.from(raw), new Uint8Array(raw), raw]) {
    assert.equal(hex(v), "11ce44e5");
    assert.equal(toBig(v), 0x11ce44e5n);
  }
  assert.equal(toBig(new Uint8Array(0)), 0n);
  assert.deepEqual(toBuf(0x0102n, 4), Buffer.from([0, 0, 1, 2]));
  assert.throws(() => bytes("11ce" as any), TypeError);
  // a subarray view must respect its offset
  assert.equal(hex(new Uint8Array([9, 9, 1, 2]).subarray(2)), "0102");
});

for (const v of VECTORS) {
  // plist hands back plain Uint8Array for <data>, so feed exactly that.
  const u8 = (h: string) => new Uint8Array(Buffer.from(h, "hex"));
  test("SRP known answer (" + v.proto + ")", () => {
    const r = srpProof(v.user, v.pw, BigInt("0x" + v.a), { s: u8(v.salt), B: u8(v.B), i: v.iters, sp: v.proto });
    assert.equal(r.A.toString("hex"), v.A);
    assert.equal(r.K.toString("hex"), v.K);
    assert.equal(r.M1.toString("hex"), v.M1);
    assert.equal(r.M2.toString("hex"), v.M2);
  });
  test("SRP same answer for Buffer and Uint8Array inputs (" + v.proto + ")", () => {
    const a = srpProof(v.user, v.pw, BigInt("0x" + v.a), { s: Buffer.from(v.salt, "hex"), B: Buffer.from(v.B, "hex"), i: v.iters, sp: v.proto });
    const b = srpProof(v.user, v.pw, BigInt("0x" + v.a), { s: u8(v.salt), B: u8(v.B), i: v.iters, sp: v.proto });
    assert.deepEqual(a, b);
  });
}

test("s2k and s2k_fo derive different keys; PBKDF2 uses the iteration count", () => {
  const salt = Buffer.alloc(16, 7);
  const a = derivePassword("pw", salt, 10, "s2k"), b = derivePassword("pw", salt, 10, "s2k_fo"), c = derivePassword("pw", salt, 11, "s2k");
  assert.notEqual(a.toString("hex"), b.toString("hex"));
  assert.notEqual(a.toString("hex"), c.toString("hex"));
  assert.equal(a.length, 32);
  assert.throws(() => derivePassword("pw", salt, 0, "s2k"));
});

test("rejects a bad server value B (0 mod N)", () => {
  assert.throws(() => srpProof("u", "p", 5n, { s: Buffer.alloc(16), B: new Uint8Array(256), i: 10 }), /Invalid server challenge/);
  assert.throws(() => srpProof("u", "p", 5n, { s: Buffer.alloc(16), B: toBuf(N), i: 10 }), /Invalid server challenge/);
});

test("spd decrypt round-trips (AES-256-CBC with HMAC-derived key and IV), given a Uint8Array", () => {
  const K = crypto.randomBytes(32);
  const key = hmac(K, Buffer.from("extra data key:")), iv = hmac(K, Buffer.from("extra data iv:")).subarray(0, 16);
  const c = crypto.createCipheriv("aes-256-cbc", key, iv);
  const plain = Buffer.from("<plist><dict><key>adsid</key><string>x</string></dict></plist>");
  const ct = Buffer.concat([c.update(plain), c.final()]);
  assert.equal(decryptSpd(new Uint8Array(K), new Uint8Array(ct)).toString(), plain.toString());
});

test("group sanity: g^a is below N and modpow matches BigInt arithmetic", () => {
  assert.equal(modpow(g, 10n, N), 1024n);
  assert.ok(N.toString(2).length === 2048);
});

test("M1 uses H(PAD(g)): the unpadded-g variant Apple rejects gives a different proof", async () => {
  const v = VECTORS[0];
  const crypto = await import("node:crypto");
  const r = srpProof(v.user, v.pw, BigInt("0x" + v.a), { s: Buffer.from(v.salt, "hex"), B: Buffer.from(v.B, "hex"), i: v.iters, sp: v.proto });
  const H2 = (...b: Buffer[]) => crypto.createHash("sha256").update(Buffer.concat(b)).digest();
  const hN = H2(toBuf(N)), hgWrong = H2(toBuf(g));
  const hx = Buffer.from(hN.map((x, i) => x ^ hgWrong[i]));
  const wrong = H2(hx, H2(Buffer.from(v.user)), Buffer.from(v.salt, "hex"), r.A, Buffer.from(v.B, "hex"), r.K);
  assert.notEqual(wrong.toString("hex"), v.M1);
  assert.equal(r.M1.toString("hex"), v.M1);
});

test("the username is used exactly as given in H(I) (case matters to M1)", () => {
  const v = VECTORS[0];
  const args = { s: Buffer.from(v.salt, "hex"), B: Buffer.from(v.B, "hex"), i: v.iters, sp: v.proto };
  assert.equal(srpProof(v.user, v.pw, BigInt("0x" + v.a), args).M1.toString("hex"), v.M1);
  assert.notEqual(srpProof(v.user.toLowerCase(), v.pw, BigInt("0x" + v.a), args).M1.toString("hex"), v.M1);
});
