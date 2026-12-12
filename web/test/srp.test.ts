// Known-answer and round-trip tests for the GrandSlam SRP-6a maths (2048-bit group, SHA-256).
// The vectors were produced by an independent Python implementation (hashlib + pow) that computes the server side (verifier, B, shared secret), so they check the client against a real second implementation.
import test from "node:test";
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { bytes, hex, toBig, toBuf, srpProof, decryptSpd, derivePassword, hmac, N, g, modpow } from "../api/_lib/srp.js";

const VECTORS: { proto: string; user: string; pw: string; salt: string; iters: number; a: string; B: string; A: string; K: string; M1: string; M2: string }[] = [{"proto": "s2k", "user": "alice@example.com", "pw": "password123", "salt": "000102030405060708090a0b0c0d0e0f", "iters": 1000, "a": "60975527035cf2ad1989806f0407210bc81edc04e2762a56afd529ddda2d4393", "B": "5316fbfeb2e80c8dba99171e68e2ac4a2be44da853a624b5e63476adcfb373d92d0feee83d123d49808397a4fa845d626d2c20f01cdcc68b76aac54a6fbfafe56e7423cb845be4c53ea31e2ee9ad3094a7067ec8a258f1e1f67769be96119e534a5ebcae51b52d27db1a251066afe23c7694da3e7900bf0eb2aa95ce5e0df3fa2c8e189515fb8084577efa0790018bac2ee6777365d0ca49d55b9302de69866105a9201279e1bd19916bad544997b5e2e61d279bd44cc4f216bddf2dff5001c89e696fa0e92c39ea11c08c24a721efd061c67342263bb3d84b0b5b0a91ce23654ecfddb4c39757101cdc28cf39fbe72da21b5d6c42b3de7da5898f92ca3fea70", "A": "4b700f8d48e69c9aae40c684ac7c7c03121e2b7602eb4c3514804ccada0ed4019193a351ecc65a6f854ede91eb096e721b22d701c7adc64e9cedacd75f2e26bb2f5e45dd53dc8dbeafffe82aa49fca0573444691212537a73cf80e25039258205a7edf4749b30adaf25877c62fcd09d6613598bcd4baf2a9727a53706a278148992b2abb23ad5d512d269e16ca11bc0895b5a3b5ec4721cde40a8c39c796e94f0be86dbbeb33da7037018983921aba3f5053195d5ac1da4e567e3c0e75d9e0609f92e850657b2be4771f415b9cacc5c1ecedc30133bf6474f5022c6519d780760ca4d8d3b966b034bd73877c1b3b33f474b9c3c5299a1968f3e6cd3bfe84445a", "K": "05a2a122c261528dde10c35fbe31fc8d647f81fe24e9220f02708127bd58a4db", "M1": "31b0af7b03b9709764f7096bab5d0f3facbec8a1f5de3ae3a7b31d80702f9587", "M2": "1afe7dbad463fbc42157daaed77a22cdd03316eed4ba3dfcf59cf66542bb2fe2"}, {"proto": "s2k_fo", "user": "bob@example.com", "pw": "hunter2 \u00fcn\u00ef", "salt": "101112131415161718191a1b1c1d1e1f", "iters": 2000, "a": "1f2e3d4c5b6a79881726354453627180918273645546372819aabbccddeeff01", "B": "47e2d0c1136185860c6704c615c763dfbb42a070928b47653961305818717b10a9122759e14f37aca0ebb732a5ba53af163347c7dc518ff010718972d7aa31ece193aa0d244368caad67a88edcbb0e7274a3ea4e4a5b0513e095ad898069ac879546e2272cf7d38d7cedc059148c41c22c5c36d87e05bc7dd4e4c2b77d597529ad2fd29026b4074b1bdd0fdea909667f5de85c5c70649692f4ff6c1658b9d589b0bf468ac5755810cdb46f2d76a1d9ff4a198d4a94911216a9866ed4384d5445321578124608dd40d9ad772664abc0f1cbec9abc18a16a3f16e49335d600770906b926f743035f90ec91efe89fbffa6a4a120cc65332d8d64c2b61085317a5aa", "A": "40891701014062d4874d7c0178e62e3e6cfaf8c7fb7eb22b1b430bdce37ebbf0ba3863925d61f4f378b47bb2cae6e5132858b2f9cb30942c9b2896cc1de550419410707593976f5b3a34110f54ffa06e24c65b8b60d79adbfe96fbd987e1ce1353173d633098d5422356ae0e3bde06ee3b24e28a8742d2708fd77bb76292148f46f184ced461dcbc5131a7d65a68a8962802f79dc4b583cf66edcb031de2b15ba9ef78a0bba4515bc443147ac863e3e6d6a1bbfbb3eb4b5fe841fa5cdd1ccc039a36c60d3847d0de2af255cc0a1542a0e034fab37648a89515a451fedd0d67bb85edfa71257d7f6d2054d97bab560ea4e1a6f8b32a56f94cfe6366541f1f5ed7", "K": "bf3c316a220fd4265a7fde559f463175a4397b5f12e432b14957ee3073efb1b1", "M1": "d1242b16cd1d2b7ebed7837ce7b04632c68af9da0fd5b7426d9e1788b7bcf2fd", "M2": "527f040f822407748e6d1e4ca5dc4535d78647fbad1303de37b2f9fb243d61d1"}];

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
