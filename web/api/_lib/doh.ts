// Assign Shield DoH request handler (RFC 8484). Web APIs only, so it runs on the Edge runtime.
import { DnsError, parseQuery, blockedResponse, forward, minTtl, rcodeOf, readQueryBytes, servfail, withId, TtlCache, DEFAULT_UPSTREAMS, type BlockMode, type Fetcher } from "./dns.js";
import { rulesFor, matchRule, type ShieldSet } from "./shield.js";
import { PHONE_ID_NAME, phoneIdAnswer, phoneIdFromUrl, isPpqName, allowedUntil, notePpqLookup, blobStore, capTtls, PPQ_BLOCK_TTL, PPQ_ALLOW_TTL_CAP, type AllowStore } from "./shieldphone.js";

const env = (k: string) => (typeof process !== "undefined" && process.env ? process.env[k] : undefined) || "";
const list = (s: string) => s.split(",").map(x => x.trim().toLowerCase()).filter(Boolean);
const cache = new TtlCache(500);
const MSG = "application/dns-message";

export type HandlerOpts = { fetcher?: Fetcher; upstreams?: string[]; extraBlock?: string[]; allow?: string[]; mode?: BlockMode; now?: () => number; store?: AllowStore };

export async function handleDns(req: Request, opts: HandlerOpts = {}): Promise<Response> {
  const text = (s: string, status: number) => new Response(s + "\n", { status, headers: { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" } });
  const url = new URL(req.url);
  const set: ShieldSet = /\/updates(\/|$)/.test(url.pathname) || url.searchParams.get("set") === "updates" ? "updates" : "revoke";
  const phone = phoneIdFromUrl(url);
  const now = opts.now ?? Date.now;
  let raw: Uint8Array, q;
  try { raw = await readQueryBytes(req); q = parseQuery(raw); }
  catch (e) { return text("Assign Shield: " + (e instanceof Error ? e.message : "bad request"), (e as any)?.status || 400); }
  const extra = opts.extraBlock ?? list(env("SHIELD_EXTRA_BLOCK")), allow = new Set(opts.allow ?? list(env("SHIELD_ALLOW")));
  const mode: BlockMode = opts.mode ?? (env("SHIELD_BLOCK_MODE") === "nxdomain" ? "nxdomain" : "null");
  // 2.13.27: an Assign copy can ask which per-phone Shield profile this iPhone is using. Only a request that
  // arrived through a per-phone URL carries the id, and the answer is that id written as one IPv6 address.
  // Through the shared endpoint, or for any other query type, the name does not exist. Nothing is forwarded.
  if (q.qname === PHONE_ID_NAME || q.qname.endsWith("." + PHONE_ID_NAME)) {
    const body = phoneIdAnswer(raw, q, phone);
    return new Response(body as unknown as BodyInit, { status: 200, headers: { "content-type": MSG, "cache-control": "no-store", "x-shield": phone ? "phone-id" : "forwarded" } });
  }
  const rule = matchRule(q.qname, rulesFor(set, extra), allow);
  // Per-phone switch: only a request carrying this phone's id, and only for PPQ names, can be let through.
  const ppq = !!phone && !!rule && isPpqName(q.qname);
  let ppqAllowed = false;
  if (ppq) { try { ppqAllowed = (await allowedUntil(phone!, opts.store ?? blobStore, now())) > now(); } catch { ppqAllowed = false; } } // unreadable: blocked
  const effectiveRule = ppqAllowed ? null : rule;
  const reply = (b: Uint8Array, ttl: number, cacheable: boolean) => new Response(b as unknown as BodyInit, { status: 200, headers: {
    "content-type": MSG, "cache-control": !ppq && cacheable && req.method === "GET" && q.id === 0 && ttl > 0 ? "public, max-age=" + ttl + ", s-maxage=" + ttl : "no-store",
    "x-shield": effectiveRule ? "blocked" : "forwarded", ...(ppq ? { "x-shield-ppq": ppqAllowed ? "allowed" : "blocked" } : {}) } });
  if (effectiveRule) return reply(blockedResponse(raw, q, effectiveRule, mode, ppq ? PPQ_BLOCK_TTL : 600), ppq ? PPQ_BLOCK_TTL : 600, true);
  if (q.flags & 0x7800) return reply(Uint8Array.from([raw[0], raw[1], 0x80, 0x84, 0, 0, 0, 0, 0, 0, 0, 0]), 0, false); // opcode we don't do: NOTIMP

  const key = [set, q.qname, q.qtype, q.qclass, q.rd ? 1 : 0, q.cd ? 1 : 0, q.edns?.dnssecOk ? 1 : 0].join("|");
  const hit = cache.get(key, now());
  if (hit) {
    if (ppqAllowed) { await notePpqLookup(phone!, opts.store ?? blobStore, now()); return reply(withId(capTtls(hit.bytes, PPQ_ALLOW_TTL_CAP), q.id), 0, false); }
    return reply(withId(hit.bytes, q.id), Math.min(hit.ttlLeft, 300), true);
  }
  try {
    const fetcher: Fetcher = opts.fetcher ?? ((u, init) => fetch(u, init as unknown as RequestInit));
    const resp = await forward(raw, opts.upstreams ?? (list(env("SHIELD_UPSTREAMS")).length ? list(env("SHIELD_UPSTREAMS")) : DEFAULT_UPSTREAMS), fetcher);
    const ttl = rcodeOf(resp) === 2 ? 0 : Math.min(minTtl(resp) ?? 30, 3600);
    if (ttl > 0) cache.set(key, withId(resp, 0), ttl, now());
    // While this phone's switch is on, keep PPQ answers short-lived so blocking resumes soon after it ends.
    if (ppqAllowed) {
      // The phone's verification lookup was answered: start the short countdown that closes the window.
      if (rcodeOf(resp) === 0) await notePpqLookup(phone!, opts.store ?? blobStore, now());
      return reply(withId(capTtls(resp, PPQ_ALLOW_TTL_CAP), q.id), 0, false);
    }
    return reply(withId(resp, q.id), Math.min(ttl, 300), true);
  } catch { return reply(servfail(q.id, q.rd), 0, false); }
}

