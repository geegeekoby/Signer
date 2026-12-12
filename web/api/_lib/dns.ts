// Assign Shield: a small RFC 1035 / RFC 8484 toolkit. Web APIs only (no Node imports), so it runs on the Edge runtime.
// It parses a DNS query just far enough to read the question, answers blocked names itself, and forwards the raw
// query to a DoH upstream for everything else.

export class DnsError extends Error {}
export type Edns = { udp: number; dnssecOk: boolean };
export type Query = { id: number; flags: number; qname: string; qtype: number; qclass: number; questionEnd: number; rd: boolean; cd: boolean; edns: Edns | null };
export type BlockMode = "null" | "nxdomain";

export const T_A = 1, T_AAAA = 28, T_OPT = 41, T_SOA = 6;
const u16 = (b: Uint8Array, o: number) => (b[o] << 8) | b[o + 1];
const u32 = (b: Uint8Array, o: number) => ((b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]) >>> 0;

// Skips a (possibly compressed) name starting at o and returns the offset just after it. Pointers are followed only
// to validate nothing, never to read: a pointer ends the name in place, so there is no loop to guard against.
export function skipName(b: Uint8Array, o: number): number {
  for (let n = 0; n < 128; n++) {
    if (o >= b.length) throw new DnsError("name runs past the end of the message");
    const len = b[o];
    if (len === 0) return o + 1;
    if ((len & 0xc0) === 0xc0) { if (o + 1 >= b.length) throw new DnsError("truncated pointer"); return o + 2; }
    if (len & 0xc0) throw new DnsError("bad label type");
    o += 1 + len;
  }
  throw new DnsError("name has too many labels");
}

function readQuestionName(b: Uint8Array, o: number): { name: string; end: number } {
  const labels: string[] = []; let total = 0;
  for (;;) {
    if (o >= b.length) throw new DnsError("name runs past the end of the message");
    const len = b[o];
    if (len === 0) { o++; break; }
    if (len & 0xc0) throw new DnsError("compressed or extended label in the question");
    if (o + 1 + len > b.length) throw new DnsError("label runs past the end of the message");
    total += len + 1; if (total > 254) throw new DnsError("name too long");
    let s = ""; for (let i = 0; i < len; i++) { const c = b[o + 1 + i]; s += String.fromCharCode(c >= 65 && c <= 90 ? c + 32 : c); }
    labels.push(s); o += 1 + len;
  }
  return { name: labels.join("."), end: o };
}

export function parseQuery(b: Uint8Array): Query {
  if (b.length < 17) throw new DnsError("message too short");
  const flags = u16(b, 2);
  if (flags & 0x8000) throw new DnsError("this is a response, not a query");
  if (u16(b, 4) !== 1) throw new DnsError("expected exactly one question");
  const { name, end } = readQuestionName(b, 12);
  if (end + 4 > b.length) throw new DnsError("question runs past the end of the message");
  const q: Query = { id: u16(b, 0), flags, qname: name, qtype: u16(b, end), qclass: u16(b, end + 2), questionEnd: end + 4, rd: !!(flags & 0x0100), cd: !!(flags & 0x0010), edns: null };
  // Walk the answer/authority/additional records of the query looking for an EDNS OPT record. Malformed trailing
  // records are ignored: the question was fine, and the upstream will judge the rest.
  try {
    let o = q.questionEnd; const n = u16(b, 6) + u16(b, 8) + u16(b, 10);
    for (let i = 0; i < n; i++) {
      o = skipName(b, o);
      const type = u16(b, o), cls = u16(b, o + 2), ttl = u32(b, o + 4), rdlen = u16(b, o + 8);
      if (type === T_OPT) q.edns = { udp: Math.max(512, cls), dnssecOk: !!(ttl & 0x8000) };
      o += 10 + rdlen;
    }
  } catch { /* ignore */ }
  return q;
}

const enc = new TextEncoder();
function encodeName(name: string): number[] {
  const out: number[] = [];
  for (const l of name.split(".").filter(Boolean)) { const bytes = enc.encode(l); out.push(bytes.length, ...bytes); }
  out.push(0); return out;
}
const push16 = (a: number[], v: number) => a.push((v >> 8) & 255, v & 255);
const push32 = (a: number[], v: number) => a.push((v >>> 24) & 255, (v >>> 16) & 255, (v >>> 8) & 255, v & 255);

// Our own answer for a blocked name. mode "null": A -> 0.0.0.0, AAAA -> ::, everything else (HTTPS, TXT ...) is an
// empty NOERROR answer. mode "nxdomain": the name simply doesn't exist. Both carry an SOA so the negative answer is
// cached for ttl seconds instead of being retried at once.
export function blockedResponse(req: Uint8Array, q: Query, rule: string, mode: BlockMode, ttl = 600): Uint8Array {
  const answerA = mode === "null" && q.qclass === 1 && (q.qtype === T_A || q.qtype === T_AAAA);
  const rcode = mode === "nxdomain" ? 3 : 0;
  const out: number[] = [];
  push16(out, q.id);
  push16(out, 0x8000 | (q.rd ? 0x0100 : 0) | 0x0080 | rcode); // QR, RD echoed, RA
  push16(out, 1); push16(out, answerA ? 1 : 0); push16(out, answerA ? 0 : 1); push16(out, q.edns ? 1 : 0);
  for (let i = 12; i < q.questionEnd; i++) out.push(req[i]);
  if (answerA) {
    out.push(0xc0, 0x0c); push16(out, q.qtype); push16(out, 1); push32(out, ttl);
    if (q.qtype === T_A) { push16(out, 4); out.push(0, 0, 0, 0); } else { push16(out, 16); for (let i = 0; i < 16; i++) out.push(0); }
  } else {
    out.push(...encodeName(rule)); push16(out, T_SOA); push16(out, 1); push32(out, ttl);
    const rdata: number[] = [...encodeName("shield.assign.invalid"), ...encodeName("hostmaster.assign.invalid")];
    push32(rdata, 1); push32(rdata, 3600); push32(rdata, 600); push32(rdata, 86400); push32(rdata, ttl);
    push16(out, rdata.length); out.push(...rdata);
  }
  if (q.edns) { out.push(0); push16(out, T_OPT); push16(out, Math.min(q.edns.udp, 1232)); push32(out, q.edns.dnssecOk ? 0x8000 : 0); push16(out, 0); }
  return Uint8Array.from(out);
}

export function servfail(id: number, rd = true): Uint8Array {
  return Uint8Array.from([id >> 8 & 255, id & 255, 0x80 | (rd ? 1 : 0), 0x82, 0, 0, 0, 0, 0, 0, 0, 0]);
}

export const rcodeOf = (b: Uint8Array) => b[3] & 15;
export const withId = (b: Uint8Array, id: number) => { const c = b.slice(); c[0] = (id >> 8) & 255; c[1] = id & 255; return c; };

// Smallest TTL among the answer/authority/additional records (OPT excluded), or null if there are none or the
// message can't be walked.
export function minTtl(b: Uint8Array): number | null {
  try {
    if (b.length < 12) return null;
    let o = 12;
    for (let i = u16(b, 4); i > 0; i--) { o = skipName(b, o) + 4; }
    let min: number | null = null; const n = u16(b, 6) + u16(b, 8) + u16(b, 10);
    for (let i = 0; i < n; i++) {
      o = skipName(b, o);
      if (o + 10 > b.length) return null;
      const type = u16(b, o), ttl = u32(b, o + 4), rdlen = u16(b, o + 8);
      if (type !== T_OPT) min = min === null ? ttl : Math.min(min, ttl);
      o += 10 + rdlen;
    }
    return min;
  } catch { return null; }
}

// ---- RFC 8484 transport ----
export function b64urlDecode(s: string): Uint8Array {
  if (!/^[A-Za-z0-9_-]*$/.test(s)) throw new DnsError("dns parameter is not base64url");
  const std = s.replace(/-/g, "+").replace(/_/g, "/"); const bin = atob(std + "=".repeat((4 - (std.length % 4)) % 4));
  const out = new Uint8Array(bin.length); for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i); return out;
}
export function b64urlEncode(b: Uint8Array): string {
  let s = ""; for (const x of b) s += String.fromCharCode(x);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export const MAX_QUERY = 1024;
export async function readQueryBytes(req: Request): Promise<Uint8Array> {
  if (req.method === "GET") {
    const dns = new URL(req.url).searchParams.get("dns");
    if (!dns) throw new DnsError("missing dns parameter");
    if (dns.length > Math.ceil(MAX_QUERY * 4 / 3) + 4) throw new DnsError("query too large");
    return b64urlDecode(dns);
  }
  if (req.method === "POST") {
    const ct = (req.headers.get("content-type") || "").toLowerCase();
    if (!ct.startsWith("application/dns-message")) throw Object.assign(new DnsError("content-type must be application/dns-message"), { status: 415 });
    const len = Number(req.headers.get("content-length") || 0);
    if (len > MAX_QUERY) throw new DnsError("query too large");
    const buf = new Uint8Array(await req.arrayBuffer());
    if (buf.length > MAX_QUERY) throw new DnsError("query too large");
    return buf;
  }
  throw Object.assign(new DnsError("use GET or POST"), { status: 405 });
}

// ---- Upstreams ----
export type Fetcher = (url: string, init: { method: string; headers: Record<string, string>; body: Uint8Array; signal: AbortSignal }) => Promise<Response>;
export const DEFAULT_UPSTREAMS = ["https://cloudflare-dns.com/dns-query", "https://dns.google/dns-query"];

// Asks the first upstream at once and the next one if the first hasn't answered within hedgeMs or has failed.
// The first valid answer wins and the others are cancelled. The query goes upstream with ID 0 (RFC 8484 section 4.1).
export async function forward(query: Uint8Array, upstreams: string[], fetcher: Fetcher, timeoutMs = 3000, hedgeMs = 400): Promise<Uint8Array> {
  const body = withId(query, 0);
  const ctls = upstreams.map(() => new AbortController());
  const timers: number[] = [];
  const timer = setTimeout(() => ctls.forEach(c => c.abort()), timeoutMs);
  const started: boolean[] = [];
  const starters: (() => void)[] = [];
  const ask = (i: number) => new Promise<Uint8Array>((resolve, reject) => {
    const url = upstreams[i], c = ctls[i];
    const host = new URL(url).host;
    starters[i] = () => {
      if (started[i]) return; started[i] = true;
      (async () => {
        try {
          if (c.signal.aborted) throw new Error("cancelled");
          const r = await fetcher(url, { method: "POST", headers: { "content-type": "application/dns-message", accept: "application/dns-message" }, body, signal: c.signal });
          if (!r.ok) throw new Error(host + " answered HTTP " + r.status);
          const buf = new Uint8Array(await r.arrayBuffer());
          if (buf.length < 12 || !(buf[2] & 0x80)) throw new Error(host + " sent something that isn't a DNS response");
          resolve(buf);
        } catch (e) { reject(e); starters[i + 1]?.(); } // an upstream that fails brings the next one in at once
      })();
    };
    c.signal.addEventListener("abort", () => reject(new Error("cancelled")));
  });
  try {
    const attempts = upstreams.map((_, i) => ask(i));
    starters[0]();
    for (let i = 1; i < upstreams.length; i++) timers.push(setTimeout(() => starters[i](), i * hedgeMs) as unknown as number);
    return await Promise.any(attempts);
  } finally { clearTimeout(timer); timers.forEach(t => clearTimeout(t)); ctls.forEach(c => c.abort()); }
}

// ---- Small TTL cache (per warm instance) ----
export class TtlCache {
  private m = new Map<string, { b: Uint8Array; exp: number }>();
  constructor(private max = 500) {}
  get(k: string, now = Date.now()) { const e = this.m.get(k); if (!e) return null; if (e.exp <= now) { this.m.delete(k); return null; } return { bytes: e.b, ttlLeft: Math.ceil((e.exp - now) / 1000) }; }
  set(k: string, b: Uint8Array, ttlSec: number, now = Date.now()) {
    if (this.m.size >= this.max) { const first = this.m.keys().next().value; if (first !== undefined) this.m.delete(first); }
    this.m.delete(k); this.m.set(k, { b, exp: now + ttlSec * 1000 });
  }
  get size() { return this.m.size; }
}
