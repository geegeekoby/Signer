import test from "node:test";
import assert from "node:assert/strict";
process.env.SIGNER_SECRET ||= "test-secret-test-secret-test-secret";
const { newPairCode, normaliseCode, isDevice, newDeviceToken } = await import("../api/_lib/notify.js");

const ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";

test("pairing codes are 8 characters from an unambiguous alphabet", () => {
  for (let i = 0; i < 30; i++) {
    const code = newPairCode();
    assert.equal(code.length, 8);
    assert.match(code, /^[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{8}$/);
    for (const bad of ["0", "O", "1", "I", "L"]) assert.equal(code.includes(bad), false);
  }
  assert.equal(ALPHABET.length, 31);
});

test("pairing codes ignore spaces and letter case", () => {
  assert.equal(normaliseCode("ab cd-efgh"), "ABCDEFGH");
  assert.equal(normaliseCode("  hk 23 "), "HK23");
  assert.equal(normaliseCode(""), "");
});

test("a signed device token works without being stored, and reset revokes it", () => {
  const c = { topic: "assign-test", devices: {} as Record<string, { pairedAt: number }>, apps: {}, seen: {} };
  const token = newDeviceToken();
  assert.equal(isDevice(c, token), true);
  assert.equal(isDevice(c, "not-a-token"), false);
  assert.equal(isDevice(c, ""), false);
  c.devices.legacy = { pairedAt: 1 };
  assert.equal(isDevice(c, "legacy"), true);
  c.tokensRevokedAt = Date.now() + 60_000;
  assert.equal(isDevice(c, token), false);
  assert.equal(isDevice(c, "legacy"), true);
});
