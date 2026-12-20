// Assign Shield per-phone verification switch (2.13.25).
//
// Each phone can install one Shield profile whose DoH URL carries a random phone id:
//   /dns-query/p/<id>            (block revokes)
//   /dns-query/updates/p/<id>    (block revokes + hold iOS updates)
// The id is how the server tells phones apart. Only that phone's profile knows its id.
//
// The switch lives in Vercel Blob (the store Assign Web already uses): shield-phones/<id>.json holds
// {"until": <ms>}. While now < until, PPQ hosts are answered normally for requests that carry that id, and
// nothing changes for any other phone or for the shared /dns-query. The record expires by itself, so an
// allow that is left on ends after ALLOW_MS.
//
// Everything here uses Web APIs and fetch only, so it runs on the Edge runtime.

export const ALLOW_MS = 10 * 60 * 1000;
export const PPQ_BLOCK_TTL = 15; // seconds; short so turning the switch on or off takes effect quickly
export const PPQ_ALLOW_TTL_CAP = 30;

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

export type AllowStore = {
  get(id: string): Promise<number>; // "until" in ms, 0 when not allowed
  set(id: string, until: number): Promise<void>;
};

function blobAuth(): { token: string; storeId: string } | null {
  const token = env("BLOB_READ_WRITE_TOKEN");
  if (!token) return null;
  const storeId = token.split("_")[3] || "";
  return storeId ? { token, storeId } : null;
}

export const blobStore: AllowStore = {
  async get(id) {
    const a = blobAuth();
    if (!a) return 0;
    try {
      // Ask the Blob API where the record is (always current), then read it with a unique query so the CDN
      // can't hand back an older copy.
      const meta = await fetch("https://vercel.com/api/blob?url=" + encodeURIComponent("shield-phones/" + id + ".json"), {
        headers: { authorization: "Bearer " + a.token, "x-api-version": "13", "x-vercel-blob-store-id": a.storeId },
        cache: "no-store", signal: AbortSignal.timeout(4000),
      });
      if (!meta.ok) return 0;
      const { url } = (await meta.json()) as { url?: string };
      if (!url) return 0;
      const r = await fetch(url + (url.includes("?") ? "&" : "?") + "v=" + Math.random().toString(16).slice(2), { cache: "no-store", signal: AbortSignal.timeout(4000) });
      if (!r.ok) return 0;
      const j = (await r.json()) as { until?: number };
      return typeof j.until === "number" ? j.until : 0;
    } catch { return 0; } // fail closed: PPQ stays blocked
  },
  async set(id, until) {
    const a = blobAuth();
    if (!a) throw new Error("storage is not configured");
    const r = await fetch("https://vercel.com/api/blob/?" + new URLSearchParams({ pathname: "shield-phones/" + id + ".json" }), {
      method: "PUT",
      headers: {
        authorization: "Bearer " + a.token, "x-api-version": "13", "x-vercel-blob-store-id": a.storeId,
        "x-vercel-blob-access": "public", "x-add-random-suffix": "0", "x-allow-overwrite": "1",
        "x-cache-control-max-age": "60", "x-content-type": "application/json",
      },
      body: JSON.stringify({ until }),
      signal: AbortSignal.timeout(8000),
    });
    if (!r.ok) throw new Error("storage write failed (" + r.status + ")");
  },
};

// Per warm instance: remember a phone's state for a few seconds so repeated PPQ lookups don't each hit storage.
const memo = new Map<string, { until: number; at: number }>();
export async function allowedUntil(id: string, store: AllowStore, now: number): Promise<number> {
  const m = memo.get(id);
  if (m && now - m.at < 5000) return m.until;
  const until = await store.get(id);
  if (memo.size > 500) memo.clear();
  memo.set(id, { until, at: now });
  return until;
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
