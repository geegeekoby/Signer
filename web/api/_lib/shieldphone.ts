// Assign Shield per-phone verification switch (2.13.25).
//
// Each phone can install one Shield profile whose DoH URL carries a random phone id:
//   /dns-query/p/<id>            (block revokes)
//   /dns-query/updates/p/<id>    (block revokes + hold iOS updates)
// The id is how the server tells phones apart. Only that phone's profile knows its id.
//
// The switch lives in Vercel Blob (the store Assign Web already uses): shield-phones/<id>.json holds
// {"until": <ms>, "seen": <ms>}. While now < until (and, once a lookup was seen, now < seen + 45 s), PPQ hosts
// are answered normally for requests that carry that id, and nothing changes for any other phone or for the
// shared /dns-query. The record expires by itself.
//
// Everything here uses Web APIs and fetch only, so it runs on the Edge runtime.

// 2.13.26: the window is short and closes by itself soon after this phone's verification lookup.
//   "install": opened automatically by Assign just before a developer-certificate install, at most 2 minutes.
//   "allow":   the manual button, at most 3 minutes.
// Once the server has answered this phone's first real PPQ lookup inside a window, the window ends
// LOOKUP_GRACE_MS later, so iOS can finish verifying (repeat lookups, A and AAAA, retries). If the phone never
// asks, the window ends at its maximum. Either way it ends far sooner than the old fixed 10 minutes.
export const INSTALL_ALLOW_MS = 2 * 60 * 1000;
export const MANUAL_ALLOW_MS = 3 * 60 * 1000;
export const ALLOW_MS = MANUAL_ALLOW_MS; // kept for older callers
export const LOOKUP_GRACE_MS = 45 * 1000;
export const PPQ_BLOCK_TTL = 15; // seconds; short so turning the switch on or off takes effect quickly
export const PPQ_ALLOW_TTL_CAP = 10; // short, so the phone asks again soon after the window closes

export const PPQ_HOSTS = [
  "ppq.apple.com", "ppq-ext.apple.com", "use1-ppq-ext-prod.apple.com", "usw2-ppq-ext-prod.apple.com",
  "ppq-ext.v.aaplimg.com", "ppq-st-ext.itunes.apple.com",
];

const env = (k: string) => (typeof process !== "undefined" && process.env ? process.env[k] : undefined) || "";

export const validPhoneId = (s: string | null | undefined): s is string => !!s && /^[a-f0-9]{32}$/.test(s);

/** Reads the phone id out of a DoH URL path or the ?p= parameter a rewrite may add. */
export function phoneIdFromUrl(url: URL): string | null {
  const m = /\/dns-query(?:\/updates)?\/p\/([^\/]+)\/?$/.exec(url.pathname);
  const id = m ? m[1] : url.searchParams.get("p");
  return validPhoneId(id) ? id : null;
}

export function isPpqName(name: string): boolean {
  const n = name.toLowerCase().replace(/\.$/, "");
  return PPQ_HOSTS.some(h => n === h || n.endsWith("." + h));
}

/** One phone's window. until: hard end in ms (0 = blocked). seen: when this window's first PPQ lookup was answered (0 = none yet). */
export type PhoneWindow = { until: number; seen: number };
export const BLOCKED: PhoneWindow = { until: 0, seen: 0 };

export type AllowStore = {
  get(id: string): Promise<PhoneWindow>;
  set(id: string, w: PhoneWindow): Promise<void>;
};

/** When the window really ends: LOOKUP_GRACE_MS after the first answered lookup, but never after "until". */
export function effectiveEnd(w: PhoneWindow): number {
  if (!(w.until > 0)) return 0;
  return w.seen > 0 ? Math.min(w.until, w.seen + LOOKUP_GRACE_MS) : w.until;
}

/** Parses a stored record. 2.13.25 records only had "until" and still work. Anything odd means blocked. */
export function parseWindow(j: unknown): PhoneWindow {
  if (!j || typeof j !== "object") return BLOCKED;
  const o = j as { until?: unknown; seen?: unknown };
  const until = typeof o.until === "number" && isFinite(o.until) ? o.until : 0;
  const seen = typeof o.seen === "number" && isFinite(o.seen) ? o.seen : 0;
  return { until, seen };
}

function blobAuth(): { token: string; storeId: string } | null {
  const token = env("BLOB_READ_WRITE_TOKEN");
  if (!token) return null;
  const storeId = token.split("_")[3] || "";
  return storeId ? { token, storeId } : null;
}

export const blobStore: AllowStore = {
  async get(id) {
    const a = blobAuth();
    if (!a) return BLOCKED;
    try {
      // Ask the Blob API where the record is (always current), then read it with a unique query so the CDN
      // can't hand back an older copy.
      const meta = await fetch("https://vercel.com/api/blob?url=" + encodeURIComponent("shield-phones/" + id + ".json"), {
        headers: { authorization: "Bearer " + a.token, "x-api-version": "13", "x-vercel-blob-store-id": a.storeId },
        cache: "no-store", signal: AbortSignal.timeout(4000),
      });
      if (!meta.ok) return BLOCKED;
      const { url } = (await meta.json()) as { url?: string };
      if (!url) return BLOCKED;
      const r = await fetch(url + (url.includes("?") ? "&" : "?") + "v=" + Math.random().toString(16).slice(2), { cache: "no-store", signal: AbortSignal.timeout(4000) });
      if (!r.ok) return BLOCKED;
      return parseWindow(await r.json());
    } catch { return BLOCKED; } // fail closed: PPQ stays blocked
  },
  async set(id, w) {
    const a = blobAuth();
    if (!a) throw new Error("storage is not configured");
    const r = await fetch("https://vercel.com/api/blob/?" + new URLSearchParams({ pathname: "shield-phones/" + id + ".json" }), {
      method: "PUT",
      headers: {
        authorization: "Bearer " + a.token, "x-api-version": "13", "x-vercel-blob-store-id": a.storeId,
        "x-vercel-blob-access": "public", "x-add-random-suffix": "0", "x-allow-overwrite": "1",
        "x-cache-control-max-age": "60", "x-content-type": "application/json",
      },
      body: JSON.stringify({ until: w.until, seen: w.seen }),
      signal: AbortSignal.timeout(8000),
    });
    if (!r.ok) throw new Error("storage write failed (" + r.status + ")");
  },
};

// Per warm instance: remember a phone's state for a few seconds so repeated PPQ lookups don't each hit storage.
const memo = new Map<string, { w: PhoneWindow; at: number }>();
/** The phone's stored window (memoised for 5 s per warm instance). */
export async function readWindow(id: string, store: AllowStore, now: number): Promise<PhoneWindow> {
  const m = memo.get(id);
  if (m && now - m.at < 5000) return m.w;
  const w = await store.get(id);
  if (memo.size > 500) memo.clear();
  memo.set(id, { w, at: now });
  return w;
}
/** When this phone's PPQ allow ends (0 or in the past = blocked). */
export async function allowedUntil(id: string, store: AllowStore, now: number): Promise<number> {
  return effectiveEnd(await readWindow(id, store, now));
}

/**
 * Called after the server answered a real PPQ lookup for a phone whose window is open. Records the first such
 * lookup of this window, which starts the LOOKUP_GRACE_MS countdown. Reads storage fresh (not the memo) and
 * writes only if it shortens the window and the window is still open, so it can never extend an allow or undo
 * "Block again now". Failures are ignored: the window still ends at its maximum.
 */
export async function notePpqLookup(id: string, store: AllowStore, now: number): Promise<void> {
  try {
    const w = await store.get(id);
    if (!(w.until > now)) return;
    if (w.seen > 0 && w.seen <= now) return; // already noted for this window
    if (now + LOOKUP_GRACE_MS >= w.until) return; // ends at its maximum anyway
    const next = { until: w.until, seen: now };
    await store.set(id, next);
    memo.set(id, { w: next, at: now });
  } catch { /* keep the maximum */ }
}

/** Opens a window for this phone. */
export async function openWindow(id: string, store: AllowStore, ms: number, now: number): Promise<PhoneWindow> {
  const w = { until: now + ms, seen: 0 };
  await store.set(id, w);
  memo.set(id, { w, at: now });
  return w;
}
export async function closeWindow(id: string, store: AllowStore, now: number): Promise<void> {
  await store.set(id, BLOCKED);
  memo.set(id, { w: BLOCKED, at: now });
}
export function forgetMemo(id: string) { memo.delete(id); }

/** Lowers every record TTL in a response to at most cap seconds. Returns the input if it can't be walked. */
export function capTtls(b: Uint8Array, cap: number): Uint8Array {
  try {
    const out = b.slice();
    const u16 = (o: number) => (out[o] << 8) | out[o + 1];
    const skip = (o: number) => { for (let n = 0; n < 128; n++) { const l = out[o]; if (l === 0) return o + 1; if ((l & 0xc0) === 0xc0) return o + 2; o += 1 + l; } throw new Error("name"); };
    let o = 12;
    for (let i = u16(4); i > 0; i--) o = skip(o) + 4;
    const n = u16(6) + u16(8) + u16(10);
    for (let i = 0; i < n; i++) {
      o = skip(o);
      const type = u16(o), ttl = ((out[o + 4] << 24) | (out[o + 5] << 16) | (out[o + 6] << 8) | out[o + 7]) >>> 0;
      if (type !== 41 && ttl > cap) { out[o + 4] = (cap >>> 24) & 255; out[o + 5] = (cap >>> 16) & 255; out[o + 6] = (cap >>> 8) & 255; out[o + 7] = cap & 255; }
      o += 10 + u16(o + 8);
    }
    return out;
  } catch { return b; }
}

// 2.13.27: name an Assign copy looks up to learn the id of the per-phone Shield profile this iPhone uses.
// PPQ Protection can install a developer-certificate Assign as a separate app, whose settings don't know the
// profile another Assign copy downloaded, and whose own random id may differ from the one in that profile.
export const PHONE_ID_NAME = "shield-phone-id.assign.invalid";

/**
 * Answer for PHONE_ID_NAME. With a phone id: AAAA = the id's 16 bytes, TTL 0 (never cached, the profile can change).
 * A queries get an empty NOERROR. Without a phone id (shared endpoint): NXDOMAIN with a 0 s SOA, so nothing is cached.
 */
export function phoneIdAnswer(req: Uint8Array, q: { id: number; qtype: number; qclass: number; questionEnd: number; rd: boolean; edns: { udp: number; dnssecOk: boolean } | null }, phone: string | null): Uint8Array {
  const out: number[] = [];
  const p16 = (v: number) => out.push((v >> 8) & 255, v & 255);
  const p32 = (v: number) => out.push((v >>> 24) & 255, (v >>> 16) & 255, (v >>> 8) & 255, v & 255);
  const aaaa = !!phone && q.qclass === 1 && q.qtype === 28;
  const nx = !phone;
  p16(q.id);
  p16(0x8000 | (q.rd ? 0x0100 : 0) | 0x0080 | (nx ? 3 : 0));
  p16(1); p16(aaaa ? 1 : 0); p16(nx ? 1 : 0); p16(q.edns ? 1 : 0);
  for (let i = 12; i < q.questionEnd; i++) out.push(req[i]);
  if (aaaa) {
    out.push(0xc0, 0x0c); p16(28); p16(1); p32(0); p16(16);
    for (let i = 0; i < 32; i += 2) out.push(parseInt(phone!.slice(i, i + 2), 16));
  } else if (nx) {
    const name = (n: string) => { const a: number[] = []; for (const l of n.split(".")) { a.push(l.length); for (const c of l) a.push(c.charCodeAt(0)); } a.push(0); return a; };
    out.push(...name(PHONE_ID_NAME)); p16(6); p16(1); p32(0);
    const rdata = [...name(PHONE_ID_NAME), ...name("hostmaster.assign.invalid"), 0, 0, 0, 1, 0, 0, 0x0e, 0x10, 0, 0, 0x02, 0x58, 0, 0x01, 0x51, 0x80, 0, 0, 0, 0];
    p16(rdata.length); out.push(...rdata);
  }
  if (q.edns) { out.push(0); p16(41); p16(Math.min(q.edns.udp, 1232)); p32(q.edns.dnssecOk ? 0x8000 : 0); p16(0); }
  return Uint8Array.from(out);
}
