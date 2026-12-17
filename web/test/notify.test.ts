import test from "node:test";
import assert from "node:assert/strict";
process.env.SIGNER_SECRET ||= "test-secret-test-secret-test-secret";
const { newPairCode, normaliseCode, isDevice, newDeviceToken, isCloudSupported, freshCloudEvents, ingestKind } = await import("../api/_lib/notify.js");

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

test("Cloud account checking stays Instagram-only, and any other app can still post alerts", () => {
  assert.equal(isCloudSupported("com.burbn.instagram"), true);
  assert.equal(isCloudSupported("com.burbn.instagram.8NV9D4GF7J"), true);
  assert.equal(isCloudSupported("com.example.notes"), false);
  assert.equal(isCloudSupported(""), false);
  assert.equal(isCloudSupported(null), false);
  assert.equal(ingestKind("com.burbn.instagram", { sessionid: "abc" }), "session");
  assert.equal(ingestKind("com.example.notes", { sessionid: "abc" }), "reject");
  assert.equal(ingestKind("com.example.notes", { events: [{ title: "Hi", body: "There" }] }), "events");
  assert.equal(ingestKind("com.burbn.instagram", {}), "reject");
  assert.equal(ingestKind("", { events: [{ title: "Hi" }] }), "reject");
});

test("posted alerts are sent once, and a reused id with new text is sent again", () => {
  const first = freshCloudEvents(undefined, [
    { id: "1", title: "Ada", body: "Hello" },
    { id: "2", title: " ", body: " " },
    { title: "", body: "" },
  ]);
  assert.equal(first.fresh.length, 1);
  assert.equal(first.fresh[0].title, "Ada");
  assert.equal(first.fresh[0].body, "Hello");
  const again = freshCloudEvents(first.delivered, [{ id: "1", title: "Ada", body: "Hello" }, { id: "1", title: "Ada", body: "Again" }]);
  assert.deepEqual(again.fresh.map(e => e.body), ["Again"]);
  const capped = freshCloudEvents(undefined, Array.from({ length: 250 }, (_, i) => ({ id: String(i), title: "t", body: String(i) })));
  assert.equal(capped.delivered.length, 200);
  assert.equal(capped.fresh.length, 250);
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
