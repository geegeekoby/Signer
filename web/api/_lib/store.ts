// Encrypted state in Vercel Blob. Everything secret is AES-256-GCM sealed with a key derived from SIGNER_SECRET.
import { put, get, del, list } from "@vercel/blob";
import { seal, open } from "./crypto.js";

export async function saveState(name: string, obj: unknown) {
  await put("state/" + name + ".bin", seal(obj), {
    access: "public", addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60, contentType: "application/octet-stream",
  });
}
export async function loadState<T>(name: string): Promise<T | null> {
  try {
    const r = await get("state/" + name + ".bin", { access: "public", useCache: false });
    if (!r || r.statusCode !== 200 || !r.stream) return null;
    const buf = Buffer.from(await new Response(r.stream).arrayBuffer());
    return open<T>(buf);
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
