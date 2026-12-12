import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
process.env.SIGNER_SECRET ||= "test-secret-test-secret-test-secret";
const { sidOf, reqSid, deviceKey, appleKey } = await import("../api/_lib/fresh.js");
const { makeEnrollToken, enrollSid } = await import("../api/_lib/enroll.js");

const A = "a".repeat(32), B = "b".repeat(32);
test("sid must be 32 hex chars", () => {
  assert.equal(sidOf(A), A); assert.equal(sidOf("nope"), null); assert.equal(sidOf(null), null); assert.equal(sidOf("../x"), null);
  assert.equal(reqSid(new Request("https://x/", { headers: { "x-assign-sid": A } })), A);
  assert.equal(reqSid(new Request("https://x/")), null);
});
test("state keys differ per page load, so a new load sees nothing", () => {
  assert.notEqual(deviceKey(A), deviceKey(B)); assert.notEqual(appleKey(A), appleKey(B));
  assert.notEqual(deviceKey(A), "device"); assert.notEqual(appleKey(A), "apple"); // old global records are never read
});
test("the enrollment token carries the page-load id", () => {
  assert.equal(enrollSid(makeEnrollToken(Date.now(), A)), A);
  assert.equal(enrollSid(makeEnrollToken()), null);           // old-style token: valid but no id -> refused by the endpoint
  assert.equal(enrollSid("bad.token"), undefined);
  assert.equal(enrollSid(makeEnrollToken(Date.now() - 3600_000, A)), undefined); // expired
});
test("no-store headers are configured for the page, script and API, but not the DNS endpoint", () => {
  const v = JSON.parse(readFileSync("vercel.json", "utf8"));
  const h = v.headers.find((x: any) => x.headers.some((y: any) => y.key === "Cache-Control"));
  assert.match(h.headers.find((y: any) => y.key === "Cache-Control").value, /no-store/);
  const re = new RegExp("^" + h.source + "$");
  for (const p of ["/", "/index.html", "/app.js", "/api/session", "/api/udid"]) assert.ok(re.test(p), p);
  assert.ok(!re.test("/dns-query"));
});
test("index.html loads app.js with a version query", () => {
  assert.match(readFileSync("public/index.html", "utf8"), /app\.js\?v=[0-9a-f]{6,}/);
});
