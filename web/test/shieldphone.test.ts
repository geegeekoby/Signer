import test from "node:test";
import assert from "node:assert/strict";
import { parseQuery, minTtl, T_A, type Fetcher } from "../api/_lib/dns.js";
import { handleDns } from "../api/_lib/doh.js";
import { phoneIdFromUrl, isPpqName, capTtls, validPhoneId, ALLOW_MS, type AllowStore } from "../api/_lib/shieldphone.js";

function query(name: string, type: number, id = 0x1111): Uint8Array {
  const a: number[] = [id >> 8, id & 255, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0];
  for (const l of name.split(".")) { a.push(l.length); for (const c of l) a.push(c.charCodeAt(0)); } a.push(0);
  a.push(type >> 8, type & 255, 0, 1);
  return Uint8Array.from(a);
}
const post = (q: Uint8Array, path: string) => new Request("https://shield.test" + path, { method: "POST", headers: { "content-type": "application/dns-message" }, body: q as unknown as BodyInit });

// Upstream answer: one A record 1.2.3.4 with TTL 300.
const upstream: Fetcher = async (_u, init) => {
  const q = new Uint8Array(init.body as Uint8Array);
  const out = [...q]; out[2] |= 0x80; out[7] = 1;
  out.push(0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 1, 0x2c, 0, 4, 1, 2, 3, 4);
  return new Response(Uint8Array.from(out), { status: 200 });
};
function memStore(): AllowStore & { m: Map<string, number> } {
  const m = new Map<string, number>();
  return { m, async get(id) { return m.get(id) ?? 0; }, async set(id, u) { m.set(id, u); } };
}
const A = "a".repeat(32), B = "b".repeat(32);

test("phone id is read from the path or the rewrite parameter, and must be 32 hex", () => {
  assert.equal(phoneIdFromUrl(new URL("https://x/dns-query/p/" + A)), A);
  assert.equal(phoneIdFromUrl(new URL("https://x/dns-query/updates/p/" + A)), A);
  assert.equal(phoneIdFromUrl(new URL("https://x/api/dns-query?p=" + A)), A);
  assert.equal(phoneIdFromUrl(new URL("https://x/dns-query")), null);
  assert.equal(phoneIdFromUrl(new URL("https://x/dns-query/p/short")), null);
  assert.equal(validPhoneId("A".repeat(32)), false);
  assert.ok(isPpqName("ppq.apple.com")); assert.ok(isPpqName("PPQ-EXT.apple.com."));
  assert.ok(!isPpqName("ocsp.apple.com"));
});

test("per-phone switch lets PPQ through for that phone only, and only while allowed", async () => {
  const store = memStore();
  let t = 1_000_000;
  const o = { fetcher: upstream, store, now: () => t };
  const state = async (path: string, name = "ppq.apple.com") => (await handleDns(post(query(name, T_A), path), o)).headers.get("x-shield");

  assert.equal(await state("/dns-query/p/" + A), "blocked");
  store.m.set(A, t + ALLOW_MS);
  // memo of the earlier lookup lasts 5 s
  t += 6000;
  assert.equal(await state("/dns-query/p/" + A), "forwarded");
  assert.equal(await state("/api/dns-query?p=" + A, "ppq-ext.apple.com"), "forwarded");
  // other phones and the shared endpoint stay blocked
  assert.equal(await state("/dns-query/p/" + B), "blocked");
  assert.equal(await state("/dns-query"), "blocked");
  // other revoke hosts stay blocked for the allowed phone
  assert.equal(await state("/dns-query/p/" + A, "ocsp.apple.com"), "blocked");
  assert.equal(await state("/dns-query/updates/p/" + A, "valid.apple.com"), "blocked");
  // the allow ends by itself
  t += ALLOW_MS + 6000;
  assert.equal(await state("/dns-query/p/" + A), "blocked");
});

test("PPQ answers on a phone URL are short-lived and never CDN cached", async () => {
  const store = memStore();
  const res = await handleDns(new Request("https://shield.test/dns-query/p/" + A + "?dns=AA"), { store });
  assert.equal(res.status, 400);
  const blocked = await handleDns(post(query("ppq.apple.com", T_A), "/dns-query/p/" + A), { store, fetcher: upstream });
  assert.equal(blocked.headers.get("cache-control"), "no-store");
  const body = new Uint8Array(await blocked.arrayBuffer());
  assert.equal(minTtl(body), 15);
  store.m.set(A, Date.now() + ALLOW_MS);
  const { forgetMemo } = await import("../api/_lib/shieldphone.js");
  forgetMemo(A);
  const ok = await handleDns(post(query("ppq.apple.com", T_A), "/dns-query/p/" + A), { store, fetcher: upstream });
  assert.equal(ok.headers.get("x-shield"), "forwarded");
  assert.equal(ok.headers.get("cache-control"), "no-store");
  assert.equal(minTtl(new Uint8Array(await ok.arrayBuffer())), 30);
});

test("capTtls lowers record TTLs", () => {
  const q = query("ppq.apple.com", T_A);
  const resp = Uint8Array.from([...q, 0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 1, 0x2c, 0, 4, 1, 2, 3, 4]);
  resp[2] |= 0x80; resp[7] = 1;
  assert.equal(minTtl(resp), 300);
  assert.equal(minTtl(capTtls(resp, 30)), 30);
  assert.equal(parseQuery(q).qname, "ppq.apple.com");
});
