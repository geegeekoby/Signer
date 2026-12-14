// Looks up an App Store app icon by bundle ID (public iTunes lookup) and caches it in Blob.
import { loadState, saveState } from "./store.js";

export const ASSIGN_ICON_PATH = "/icon-512.png";
const TTL = 30 * 24 * 60 * 60 * 1000;
type Cache = Record<string, { url: string; at: number }>;
let mem: Cache | null = null;

export async function appIconUrl(bundleId: string | null | undefined, origin: string): Promise<string> {
  const fallback = origin + ASSIGN_ICON_PATH;
  if (!bundleId) return fallback;
  try {
    if (!mem) mem = (await loadState<Cache>("notify-icons")) || {};
    const hit = mem[bundleId];
    if (hit && Date.now() - hit.at < TTL) return hit.url || fallback;
    const r = await fetch("https://itunes.apple.com/lookup?bundleId=" + encodeURIComponent(bundleId) + "&country=nz", { signal: AbortSignal.timeout(6000) });
    const j = (await r.json()) as { results?: { artworkUrl512?: string; artworkUrl100?: string }[] };
    let url = j.results?.[0]?.artworkUrl512 || j.results?.[0]?.artworkUrl100 || "";
    url = url.replace(/\/\d+x\d+bb\.(jpg|png)$/, "/256x256bb.$1");
    mem[bundleId] = { url, at: Date.now() };
    await saveState("notify-icons", mem).catch(() => {});
    return url || fallback;
  } catch { return fallback; }
}
