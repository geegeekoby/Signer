import test from "node:test";
import assert from "node:assert/strict";
import { parseQuery, blockedResponse, DnsError, minTtl, b64urlDecode, b64urlEncode, forward, TtlCache, servfail, skipName, T_A, T_AAAA, type Fetcher } from "../api/_lib/dns.js";
import { rulesFor, matchRule, REVOKE_HOSTS, UPDATE_HOSTS, NEVER_BLOCK, VARIANTS, buildProfile } from "../api/_lib/shield.js";
import { handleDns } from "../api/_lib/doh.js";

// Builds a query message by hand (independent of the code under test).
function query(name: string, type: number, opts: { id?: number; edns?: boolean; doBit?: boolean; rd?: boolean } = {}): Uint8Array {
  const a: number[] = [];
  const p16 = (v: number) => a.push(v >> 8 & 255, v & 255);
  p16(opts.id ?? 0); p16(opts.rd === false ? 0 : 0x0100); p16(1); p16(0); p16(0); p16(opts.edns ? 1 : 0);
  for (const l of name.split(".")) { a.push(l.length); for (const c of l) a.push(c.charCodeAt(0)); } a.push(0);
  p16(type); p16(1);
  if (opts.edns) { a.push(0); p16(41); p16(4096); p16(0); p16(opts.doBit ? 0x8000 : 0); p16(0); }
  return Uint8Array.from(a);
}
const hex = (b: Uint8Array) => [...b].map(x => x.toString(16).padStart(2, "0")).join("");

test("parseQuery reads name, type, class, flags and EDNS", () => {
  const q = parseQuery(query("OCSP.Apple.com", T_A, { id: 0x1234, edns: true, doBit: true }));
  assert.equal(q.id, 0x1234); assert.equal(q.qname, "ocsp.apple.com"); assert.equal(q.qtype, 1); assert.equal(q.qclass, 1);
  assert.ok(q.rd); assert.deepEqual(q.edns, { udp: 4096, dnssecOk: true });
  assert.equal(parseQuery(query("a.b", 1)).edns, null);
});

test("parseQuery rejects junk", () => {
  assert.throws(() => parseQuery(new Uint8Array(5)), DnsError);
  const resp = query("a.b", 1); resp[2] |= 0x80; assert.throws(() => parseQuery(resp), /response/);
  const two = query("a.b", 1); two[5] = 2; assert.throws(() => parseQuery(two), /one question/);
  const trunc = query("example.com", 1).slice(0, 20); assert.throws(() => parseQuery(trunc), DnsError);
  const ptr = Uint8Array.from([0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0xc0, 0x0c, 0, 1, 0, 1]); assert.throws(() => parseQuery(ptr), /compressed/);
});


test("blocked A answers 0.0.0.0 with the question echoed and the client's ID", () => {
  const raw = query("ocsp.apple.com", T_A, { id: 0xbeef });
  const q = parseQuery(raw); const r = blockedResponse(raw, q, "ocsp.apple.com", "null");
  assert.equal(hex(r.slice(0, 2)), "beef"); assert.equal(r[2] & 0x80, 0x80); assert.equal(r[2] & 1, 1); assert.equal(r[3] & 15, 0);
  assert.deepEqual([...r.slice(4, 12)], [0, 1, 0, 1, 0, 0, 0, 0]); // QD 1, AN 1
  assert.deepEqual([...r.slice(12, q.questionEnd)], [...raw.slice(12, q.questionEnd)]);
  const ans = r.slice(q.questionEnd);
  assert.deepEqual([...ans.slice(0, 4)], [0xc0, 0x0c, 0, 1]); assert.deepEqual([...ans.slice(-6)], [0, 4, 0, 0, 0, 0]);
  assert.equal(minTtl(r), 600);
});

test("blocked AAAA answers ::, and HTTPS/TXT get an empty NOERROR with an SOA", () => {
  const raw = query("valid.apple.com", T_AAAA); const r = blockedResponse(raw, parseQuery(raw), "valid.apple.com", "null");
  assert.deepEqual([...r.slice(-18)], [0, 16, ...new Array(16).fill(0)]);
  const https = query("valid.apple.com", 65); const h = blockedResponse(https, parseQuery(https), "valid.apple.com", "null");
  assert.equal(h[3] & 15, 0); assert.deepEqual([...h.slice(6, 12)], [0, 0, 0, 1, 0, 0]); assert.equal(minTtl(h), 600);
});

test("nxdomain mode returns rcode 3 with an SOA and no answers; EDNS is echoed", () => {
  const raw = query("crl.apple.com", T_A, { edns: true, doBit: true }); const q = parseQuery(raw);
  const r = blockedResponse(raw, q, "crl.apple.com", "nxdomain");
  assert.equal(r[3] & 15, 3); assert.deepEqual([...r.slice(6, 12)], [0, 0, 0, 1, 0, 1]);
  assert.deepEqual([...r.slice(-11)], [0, 0, 41, 4, 0xd0, 0, 0, 0x80, 0, 0, 0]);
});

test("rd=0 is echoed as rd=0", () => {
  const raw = query("ocsp.apple.com", T_A, { rd: false }); const r = blockedResponse(raw, parseQuery(raw), "ocsp.apple.com", "null");
  assert.equal(r[2] & 1, 0);
});

test("blocklist matches the host and its subdomains on label boundaries only", () => {
  const rules = rulesFor("revoke");
  for (const h of REVOKE_HOSTS) assert.equal(matchRule(h, rules), h);
  assert.equal(matchRule("eu.ppq.apple.com", rules), "ppq.apple.com");
  assert.equal(matchRule("OCSP.APPLE.COM.", rules), "ocsp.apple.com");
  assert.equal(matchRule("notocsp.apple.com", rules), null);
  assert.equal(matchRule("ocsp.apple.com.evil.example", rules), null);
});

test("nothing the signer, App Store or Apple ID needs is blocked by either profile", () => {
  for (const set of ["revoke", "updates"] as const) { const rules = rulesFor(set); for (const h of NEVER_BLOCK) assert.equal(matchRule(h, rules), null, h + " must stay reachable (" + set + ")"); }
  for (const h of ["www.google.com", "apple.com", "gsa.apple.com", "idmsa.apple.com", "developerservices2.apple.com"]) assert.equal(matchRule(h, rulesFor("revoke")), null);
});

test("the updates set adds gdmf/mesu only for the updates profile; SHIELD_ALLOW wins", () => {
  assert.equal(matchRule("gdmf.apple.com", rulesFor("revoke")), null);
  for (const h of UPDATE_HOSTS) assert.equal(matchRule(h, rulesFor("updates")), h);
  assert.equal(matchRule("ppq.apple.com", rulesFor("revoke"), new Set(["ppq.apple.com"])), null);
  assert.equal(matchRule("x.example.org", rulesFor("revoke", ["*.example.org"])), "example.org");
});

test("base64url round trip and rejection", () => {
  const raw = query("example.com", 1); assert.deepEqual([...b64urlDecode(b64urlEncode(raw))], [...raw]);
  assert.ok(!b64urlEncode(raw).includes("="));
  assert.throws(() => b64urlDecode("a+b"), DnsError);
});

// A pretend upstream that returns a one-record A answer with the given TTL.
function answer(raw: Uint8Array, ttl: number, ip = [93, 184, 216, 34]): Uint8Array {
  const q = parseQuery(raw);
  return Uint8Array.from([...raw.slice(0, 2), 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0, ...raw.slice(12, q.questionEnd), 0xc0, 12, 0, 1, 0, 1, ttl >>> 24 & 255, ttl >>> 16 & 255, ttl >>> 8 & 255, ttl & 255, 0, 4, ...ip]);
}
const upstreamOk = (log: string[], ttl = 120): Fetcher => async (url, init) => { log.push(url); assert.equal(init.method, "POST"); assert.equal(init.body[0], 0); assert.equal(init.body[1], 0); return new Response(answer(init.body, ttl), { status: 200 }); };

test("minTtl reads the smallest TTL", () => { assert.equal(minTtl(answer(query("a.com", 1), 77)), 77); assert.equal(minTtl(servfail(1)), null); });

test("forward: a slow first upstream is hedged by the second, and failures fall through", async () => {
  const slow: Fetcher = (url, init) => url.includes("cloudflare") ? new Promise((_, rej) => init.signal.addEventListener("abort", () => rej(new Error("aborted")))) : Promise.resolve(new Response(answer(init.body, 5), { status: 200 }));
  const t0 = Date.now(); const r = await forward(query("example.com", 1), ["https://cloudflare-dns.com/dns-query", "https://dns.google/dns-query"], slow, 2000, 50);
  assert.equal(r[3] & 15, 0); assert.ok(Date.now() - t0 < 1000);
  const broken: Fetcher = async (url, init) => url.includes("cloudflare") ? new Response("no", { status: 503 }) : new Response(answer(init.body, 5), { status: 200 });
  assert.equal((await forward(query("example.com", 1), ["https://cloudflare-dns.com/dns-query", "https://dns.google/dns-query"], broken, 2000, 5000)).length > 12, true);
  await assert.rejects(forward(query("example.com", 1), ["https://a.invalid/x"], async () => new Response("nope", { status: 500 }), 500));
});

test("TtlCache expires and evicts", () => {
  const c = new TtlCache(2); c.set("a", Uint8Array.of(1), 10, 0); c.set("b", Uint8Array.of(2), 10, 0); c.set("c", Uint8Array.of(3), 10, 0);
  assert.equal(c.get("a", 1), null); assert.equal(c.get("c", 1)!.ttlLeft, 10); assert.equal(c.get("c", 11000), null);
});

const post = (raw: Uint8Array, path = "/dns-query") => new Request("https://shield.test" + path, { method: "POST", headers: { "content-type": "application/dns-message" }, body: raw });
const get = (raw: Uint8Array, path = "/dns-query") => new Request("https://shield.test" + path + "?dns=" + b64urlEncode(raw));

test("handler: blocked names never reach the upstream, over POST and GET", async () => {
  const log: string[] = [];
  for (const mk of [post, get]) {
    const res = await handleDns(mk(query("ocsp.apple.com", T_A, { id: mk === post ? 7 : 0 })), { fetcher: upstreamOk(log) });
    assert.equal(res.status, 200); assert.equal(res.headers.get("content-type"), "application/dns-message"); assert.equal(res.headers.get("x-shield"), "blocked");
    const b = new Uint8Array(await res.arrayBuffer()); assert.deepEqual([...b.slice(-4)], [0, 0, 0, 0]);
  }
  assert.equal(log.length, 0);
});

test("handler: other names are forwarded with the client's ID restored, then served from cache", async () => {
  const log: string[] = []; let t = 1_000_000; const opts = { fetcher: upstreamOk(log, 120), now: () => t, upstreams: ["https://up.test/dns-query"] };
  const first = await handleDns(post(query("cache-me.example.com", T_A, { id: 0xabcd })), opts);
  const b = new Uint8Array(await first.arrayBuffer()); assert.equal(hex(b.slice(0, 2)), "abcd"); assert.equal(first.headers.get("x-shield"), "forwarded");
  assert.deepEqual([...b.slice(-4)], [93, 184, 216, 34]);
  const second = await handleDns(post(query("cache-me.example.com", T_A, { id: 0x0042 })), opts);
  assert.equal(hex(new Uint8Array(await second.arrayBuffer()).slice(0, 2)), "0042"); assert.equal(log.length, 1);
  t += 121_000; await handleDns(post(query("cache-me.example.com", T_A)), opts); assert.equal(log.length, 2);
});

test("handler: GET with ID 0 is CDN-cacheable, POST is not", async () => {
  const o = { fetcher: upstreamOk([], 90), upstreams: ["https://up.test/x"] };
  assert.match((await handleDns(get(query("a.example.net", 1)), o)).headers.get("cache-control")!, /s-maxage=\d+/);
  assert.equal((await handleDns(post(query("b.example.net", 1)), o)).headers.get("cache-control"), "no-store");
});

test("handler: the updates path blocks gdmf, the default path forwards it", async () => {
  const log: string[] = []; const o = { fetcher: upstreamOk(log), upstreams: ["https://up.test/x"] };
  assert.equal((await handleDns(post(query("gdmf.apple.com", 1), "/dns-query/updates"), o)).headers.get("x-shield"), "blocked");
  assert.equal((await handleDns(post(query("gdmf.apple.com", 1)), o)).headers.get("x-shield"), "forwarded");
});

test("handler: bad requests get proper statuses and an upstream outage is a SERVFAIL, not a hang", async () => {
  assert.equal((await handleDns(new Request("https://shield.test/dns-query"))).status, 400);
  assert.equal((await handleDns(new Request("https://shield.test/dns-query", { method: "PUT" }))).status, 405);
  assert.equal((await handleDns(new Request("https://shield.test/dns-query", { method: "POST", headers: { "content-type": "text/plain" }, body: "x" }))).status, 415);
  assert.equal((await handleDns(post(new Uint8Array(3000)))).status, 400);
  const res = await handleDns(post(query("down.example.com", 1, { id: 9 })), { fetcher: async () => { throw new Error("down"); }, upstreams: ["https://a.test/x", "https://b.test/x"] });
  const b = new Uint8Array(await res.arrayBuffer()); assert.equal(res.status, 200); assert.equal(b[3] & 15, 2); assert.equal(b[1], 9);
});

test("profile: DNS-over-HTTPS payload, unique identifiers, valid XML shape", () => {
  const a = buildProfile(VARIANTS.revoke, "https://h.example/"), b = buildProfile(VARIANTS.updates, "https://h.example");
  assert.match(a, /<string>com\.apple\.dnsSettings\.managed<\/string>/); assert.match(a, /<key>DNSProtocol<\/key>\s*<string>HTTPS<\/string>/);
  assert.match(a, /<string>https:\/\/h\.example\/dns-query<\/string>/); assert.match(b, /<string>https:\/\/h\.example\/dns-query\/updates<\/string>/);
  const ids = [...a.matchAll(/<key>PayloadIdentifier<\/key>\s*<string>([^<]+)/g), ...b.matchAll(/<key>PayloadIdentifier<\/key>\s*<string>([^<]+)/g)].map(m => m[1]);
  assert.equal(new Set(ids).size, 4); assert.ok(ids.every(i => i.startsWith("com.geegeekoby.assign.")));
  const uuids = [...a.matchAll(/PayloadUUID<\/key>\s*<string>([^<]+)/g), ...b.matchAll(/PayloadUUID<\/key>\s*<string>([^<]+)/g)].map(m => m[1]);
  assert.equal(new Set(uuids).size, 4); assert.ok(uuids.every(u => /^[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}$/.test(u)));
  assert.equal((a.match(/<dict>/g) || []).length, (a.match(/<\/dict>/g) || []).length);
  assert.match(buildProfile({ ...VARIANTS.revoke, name: "A & <B>" }, "https://h.example"), /A &amp; &lt;B&gt;/);
});
