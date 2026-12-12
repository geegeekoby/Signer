// Encrypted state in Vercel Blob. Everything secret is AES-256-GCM sealed with a key derived from SIGNER_SECRET.
import { put, head, del, list } from "@vercel/blob";
import { seal, open } from "./crypto.js";

export async function saveState(name: string, obj: unknown) {
  await put("state/" + name + ".bin", seal(obj), {
    access: "public", addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60, contentType: "application/octet-stream",
  });
}
export async function loadState<T>(name: string): Promise<T | null> {
  try {
    // A public Blob is served through a CDN that can hand back the previous version for a while after an overwrite (other regions especially).
    // job.ts and sign.ts both read and write job records, so read around the cache: ask for the current URL, then add a unique query string.
    const h = await head("state/" + name + ".bin");
    const r = await fetch(h.url + "?v=" + Math.random().toString(16).slice(2), { cache: "no-store", signal: AbortSignal.timeout(10000) });
    if (!r.ok) return null;
    return open<T>(Buffer.from(await r.arrayBuffer()));
  } catch { return null; }
}
export async function deleteState(name: string) {
  try { await del("state/" + name + ".bin"); } catch {}
}
/** Deletes uploads, signed IPAs, manifests and job records older than maxAgeMs. */
export async function cleanup(maxAgeMs = 60 * 60 * 1000) {
  const cutoff = Date.now() - maxAgeMs;
  let removed = 0;
  for (const prefix of ["uploads/", "signed/", "state/job-"]) {
    let cursor: string | undefined;
    do {
      const r = await list({ prefix, cursor, limit: 1000 });
      const old = r.blobs.filter(b => new Date(b.uploadedAt).getTime() < cutoff).map(b => b.url);
      if (old.length) { await del(old); removed += old.length; }
      cursor = r.hasMore ? r.cursor : undefined;
    } while (cursor);
  }
  return removed;
}
