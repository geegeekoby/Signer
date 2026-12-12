import test from "node:test";
import assert from "node:assert/strict";
import { checkIpaHeaders, probeIpaUrl, IPA_CONTENT_TYPE } from "../api/_lib/serving.js";

const H = (o: Record<string, string>) => new Headers(o);

test("plain bytes with the right Content-Length pass", () => {
  assert.equal(checkIpaHeaders(H({ "content-length": "11290000", "content-type": IPA_CONTENT_TYPE }), 11290000), null);
});
test("a brotli/gzip encoded download is rejected (this is what Vercel does to application/octet-stream)", () => {
  assert.match(checkIpaHeaders(H({ "content-encoding": "br", "content-type": "application/octet-stream", "transfer-encoding": "chunked" }))!, /compressed/);
  assert.match(checkIpaHeaders(H({ "content-encoding": "gzip", "content-length": "5" }))!, /compressed/);
});
test("identity encoding is fine", () => { assert.equal(checkIpaHeaders(H({ "content-encoding": "identity", "content-length": "9" })), null); });
test("missing Content-Length is rejected", () => { assert.match(checkIpaHeaders(H({ "content-type": IPA_CONTENT_TYPE }))!, /Content-Length/); });
test("wrong length is rejected", () => { assert.match(checkIpaHeaders(H({ "content-length": "100" }), 200)!, /100 bytes.*200/); });

test("probeIpaUrl sends the phone's Accept-Encoding and does not follow redirects", async () => {
  let seen: any;
  const f = (async (_u: string, init: any) => { seen = init; return new Response(null, { status: 200, headers: { "content-length": "7" } }); }) as any;
  assert.equal(await probeIpaUrl("https://x/y.ipa", 7, f), null);
  assert.equal(seen.method, "HEAD"); assert.match(seen.headers["accept-encoding"], /br/); assert.equal(seen.redirect, "manual");
  const redirect = (async () => new Response(null, { status: 302, headers: { location: "https://z" } })) as any;
  assert.match((await probeIpaUrl("https://x/y.ipa", 7, redirect))!, /redirect/);
  const down = (async () => { throw new Error("boom"); }) as any;
  assert.match((await probeIpaUrl("https://x/y.ipa", 7, down))!, /couldn't be reached/);
});
