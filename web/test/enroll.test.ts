import test from "node:test";
import assert from "node:assert/strict";
process.env.SIGNER_SECRET ||= "test-secret-test-secret-test-secret";
const { makeEnrollToken, checkEnrollToken, extractPlist, ENROLL_TTL_MS } = await import("../api/_lib/enroll.js");
const { signToken } = await import("../api/_lib/crypto.js");

test("a fresh enrollment token is accepted", () => { assert.equal(checkEnrollToken(makeEnrollToken()), true); });
test("an expired token is rejected", () => { assert.equal(checkEnrollToken(makeEnrollToken(Date.now() - ENROLL_TTL_MS - 1000)), false); });
test("a tampered, missing or malformed token is rejected", () => {
  const t = makeEnrollToken();
  assert.equal(checkEnrollToken(t.slice(0, -2) + "xx"), false);
  assert.equal(checkEnrollToken(null), false); assert.equal(checkEnrollToken(""), false); assert.equal(checkEnrollToken("a.b"), false);
});
test("a session token is not an enrollment token", () => { assert.equal(checkEnrollToken(signToken({ o: 1, exp: Date.now() + 60_000 })), false); });
test("plist extraction handles a bare plist and a PKCS7-wrapped one", () => {
  const xml = '<?xml version="1.0"?><plist version="1.0"><dict><key>UDID</key><string>00008120-0012345678901234</string><key>PRODUCT</key><string>iPhone15,4</string></dict></plist>';
  assert.equal(extractPlist(Buffer.from(xml)), xml);
  const wrapped = Buffer.concat([Buffer.from([0x30, 0x82, 0x01, 0x00, 0x06, 0x09, 0x2a]), Buffer.from(xml, "utf8"), Buffer.from([0x00, 0xff, 0x01])]);
  assert.equal(extractPlist(wrapped), xml);
  assert.equal(extractPlist(Buffer.from("nothing here")), null);
});
