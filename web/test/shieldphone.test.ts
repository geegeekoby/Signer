import test from "node:test";
import assert from "node:assert/strict";
import { parseQuery, minTtl, T_A, type Fetcher } from "../api/_lib/dns.js";
import { handleDns } from "../api/_lib/doh.js";
import { phoneIdFromUrl, isPpqName, capTtls, validPhoneId, effectiveEnd, parseWindow, INSTALL_ALLOW_MS, MANUAL_ALLOW_MS, LOOKUP_GRACE_MS, type AllowStore, type PhoneWindow } from "../api/_lib/shieldphone.js";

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
function memStore(): AllowStore & { m: Map<string, PhoneWindow>; writes: number } {
  const m = new Map<string, PhoneWindow>();
  const s = { m, writes: 0, async get(id: string) { return m.get(id) ?? { until: 0, seen: 0 }; }, async set(id: string, w: PhoneWindow) { s.writes++; m.set(id, { ...w }); } };
  return s;
}
const open = (until: number, seen = 0): PhoneWindow => ({ until, seen });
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
  store.m.set(A, open(t + INSTALL_ALLOW_MS));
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
  t += INSTALL_ALLOW_MS + 6000;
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
  store.m.set(A, open(Date.now() + MANUAL_ALLOW_MS));
  const { forgetMemo } = await import("../api/_lib/shieldphone.js");
  forgetMemo(A);
  const ok = await handleDns(post(query("ppq.apple.com", T_A), "/dns-query/p/" + A), { store, fetcher: upstream });
  assert.equal(ok.headers.get("x-shield"), "forwarded");
  assert.equal(ok.headers.get("cache-control"), "no-store");
  assert.equal(minTtl(new Uint8Array(await ok.arrayBuffer())), 10);
});

test("capTtls lowers record TTLs", () => {
  const q = query("ppq.apple.com", T_A);
  const resp = Uint8Array.from([...q, 0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 1, 0x2c, 0, 4, 1, 2, 3, 4]);
  resp[2] |= 0x80; resp[7] = 1;
  assert.equal(minTtl(resp), 300);
  assert.equal(minTtl(capTtls(resp, 30)), 30);
  assert.equal(parseQuery(q).qname, "ppq.apple.com");
});

test("2.13.26: the window closes 45 s after this phone's first answered PPQ lookup", async () => {
  const store = memStore();
  let t = 5_000_000;
  const o = { fetcher: upstream, store, now: () => t };
  const state = async (path: string, name = "ppq.apple.com") => (await handleDns(post(query(name, T_A), path), o)).headers.get("x-shield");
  store.m.set(A, open(t + INSTALL_ALLOW_MS));
  // blocked lookups before the window don't count; inside it, the first answered lookup starts the countdown
  assert.equal(await state("/dns-query/p/" + A), "forwarded");
  assert.equal(store.m.get(A)!.seen, t);
  const writes = store.writes;
  t += 10_000;
  assert.equal(await state("/dns-query/p/" + A, "ppq-ext.apple.com"), "forwarded"); // repeat lookup still allowed
  assert.equal(store.writes, writes); // and doesn't push the countdown back
  assert.equal(store.m.get(A)!.seen, t - 10_000);
  t += LOOKUP_GRACE_MS - 10_000 + 1;
  assert.equal(await state("/dns-query/p/" + A), "blocked");
  assert.ok(t < 5_000_000 + INSTALL_ALLOW_MS); // closed well before the 2 minute maximum
});

test("2.13.26: a lookup never lengthens a window, reopens a blocked phone, or touches other phones", async () => {
  const store = memStore();
  let t = 9_000_000;
  const o = { fetcher: upstream, store, now: () => t };
  // window with less than the grace left: unchanged
  store.m.set(A, open(t + 20_000));
  await handleDns(post(query("ppq.apple.com", T_A), "/dns-query/p/" + A), o);
  assert.deepEqual(store.m.get(A), open(t + 20_000));
  // blocked phone: a PPQ lookup is refused and writes nothing
  store.m.set(B, open(0));
  const r = await handleDns(post(query("ppq.apple.com", T_A), "/dns-query/p/" + B), o);
  assert.equal(r.headers.get("x-shield"), "blocked");
  assert.deepEqual(store.m.get(B), open(0));
  // shared endpoint never writes
  const before = store.writes;
  await handleDns(post(query("ppq.apple.com", T_A), "/dns-query"), o);
  assert.equal(store.writes, before);
  // a non-PPQ lookup by the allowed phone doesn't start the countdown
  store.m.set(A, open(t + INSTALL_ALLOW_MS));
  await handleDns(post(query("example.com", T_A), "/dns-query/p/" + A), o);
  assert.equal(store.m.get(A)!.seen, 0);
});

test("2.13.26: upstream failure isn't counted as verification; storage errors fail closed", async () => {
  const store = memStore();
  const t = 3_000_000;
  store.m.set(A, open(t + INSTALL_ALLOW_MS));
  const failing: Fetcher = async () => { throw new Error("down"); };
  const r = await handleDns(post(query("ppq-st-ext.itunes.apple.com", T_A, 0x2222), "/dns-query/p/" + A), { fetcher: failing, store, now: () => t, upstreams: ["https://u1.test/dns-query"] });
  assert.equal(r.headers.get("x-shield"), "forwarded");
  assert.equal(store.m.get(A)!.seen, 0);
  const broken: AllowStore = { async get() { throw new Error("storage"); }, async set() { throw new Error("storage"); } };
  const b = await handleDns(post(query("ppq.apple.com", T_A), "/dns-query/p/" + "c".repeat(32)), { fetcher: upstream, store: broken, now: () => t });
  assert.equal(b.headers.get("x-shield"), "blocked");
});

test("2.13.26: records and limits", () => {
  assert.equal(INSTALL_ALLOW_MS, 120_000);
  assert.equal(MANUAL_ALLOW_MS, 180_000);
  assert.equal(LOOKUP_GRACE_MS, 45_000);
  assert.deepEqual(parseWindow({ until: 50 }), { until: 50, seen: 0 }); // 2.13.25 record
  assert.deepEqual(parseWindow({ until: "x" }), { until: 0, seen: 0 });
  assert.deepEqual(parseWindow(null), { until: 0, seen: 0 });
  assert.equal(effectiveEnd({ until: 100_000, seen: 10_000 }), 55_000);
  assert.equal(effectiveEnd({ until: 30_000, seen: 10_000 }), 30_000);
  assert.equal(effectiveEnd({ until: 0, seen: 10_000 }), 0);
});

test("2.13.27: the phone-id name returns this profile's id as an AAAA, only through a per-phone URL", async () => {
  const store = memStore();
  const o = { fetcher: upstream, store };
  const r = await handleDns(post(query("shield-phone-id.assign.invalid", 28), "/dns-query/p/" + A), o);
  assert.equal(r.headers.get("x-shield"), "phone-id");
  const b = new Uint8Array(await r.arrayBuffer());
  const pq = parseQuery(query("shield-phone-id.assign.invalid", 28));
  assert.equal((b[6] << 8) | b[7], 1); // one answer
  const rd = b.slice(pq.questionEnd + 12, pq.questionEnd + 28);
  assert.equal([...rd].map(x => x.toString(16).padStart(2, "0")).join(""), A);
  assert.equal(b[3] & 15, 0);
  // updates variant too
  const u = new Uint8Array(await (await handleDns(post(query("SHIELD-PHONE-ID.assign.invalid", 28), "/dns-query/updates/p/" + B), o)).arrayBuffer());
  assert.equal([...u.slice(pq.questionEnd + 12, pq.questionEnd + 28)].map(x => x.toString(16).padStart(2, "0")).join(""), B);
  // A query through a per-phone URL: empty NOERROR
  const a = new Uint8Array(await (await handleDns(post(query("shield-phone-id.assign.invalid", 1), "/dns-query/p/" + A), o)).arrayBuffer());
  assert.equal((a[6] << 8) | a[7], 0); assert.equal(a[3] & 15, 0);
  // shared endpoint: NXDOMAIN, no id
  const s = new Uint8Array(await (await handleDns(post(query("shield-phone-id.assign.invalid", 28), "/dns-query"), o)).arrayBuffer());
  assert.equal(s[3] & 15, 3); assert.equal((s[6] << 8) | s[7], 0);
  // asking for the id never opens anything and PPQ stays blocked
  assert.equal(store.writes, 0);
  assert.equal((await handleDns(post(query("ppq.apple.com", T_A), "/dns-query/p/" + A), o)).headers.get("x-shield"), "blocked");
  assert.equal((await handleDns(post(query("ocsp.apple.com", T_A), "/dns-query/p/" + A), o)).headers.get("x-shield"), "blocked");
});
