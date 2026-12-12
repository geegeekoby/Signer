import test from "node:test";
import assert from "node:assert/strict";
import * as plist from "plist";
import { checkIpaHeaders, probeIpaUrl, IPA_CONTENT_TYPE, manifestItems, ownDomainIpaUrl } from "../api/_lib/serving.js";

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

test("manifest lists package, display and full-size images, all https, with matching metadata", () => {
  const m: any = plist.parse(plist.build(manifestItems({ ipaUrl: "https://x.public.blob.vercel-storage.com/signed/a/b/app.ipa", base: "https://site.example", bundleId: "com.a.b.TEAM", version: "2.10.0", title: "Assign" }) as any));
  const a = m.items[0].assets;
  assert.deepEqual(a.map((x: any) => x.kind), ["software-package", "display-image", "full-size-image"]);
  assert.ok(a.every((x: any) => x.url.startsWith("https://")));
  assert.equal(m.items[0].metadata["bundle-identifier"], "com.a.b.TEAM");
  assert.equal(m.items[0].metadata.kind, "software");
});

test("own-domain IPA URL mirrors the signed-IPA path, and only that", () => {
  const id = "a".repeat(32);
  assert.equal(ownDomainIpaUrl("https://ncehpqs02jn8fa9f.public.blob.vercel-storage.com/signed/" + id + "/0123abcd/app.ipa", "https://site.example"), "https://site.example/ipa/" + id + "/0123abcd/app.ipa");
  assert.equal(ownDomainIpaUrl("https://evil.example/signed/" + id + "/0123abcd/app.ipa", "https://site.example"), null);
  assert.equal(ownDomainIpaUrl("https://ncehpqs02jn8fa9f.public.blob.vercel-storage.com/uploads/app.ipa", "https://site.example"), null);
});
test("vercel.json rewrites /ipa/:id/:rand/app.ipa to the signed/ path of the Blob store", async () => {
  const { readFileSync } = await import("node:fs");
  const r = JSON.parse(readFileSync("vercel.json", "utf8")).rewrites.find((x: any) => x.source.startsWith("/ipa/"));
  assert.equal(r.source, "/ipa/:id/:rand/app.ipa");
  assert.match(r.destination, /^https:\/\/[a-z0-9]+\.public\.blob\.vercel-storage\.com\/signed\/:id\/:rand\/app\.ipa$/);
});
