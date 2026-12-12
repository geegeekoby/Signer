// Part of Assign (GPL-3.0-or-later). Checks that a signed IPA will actually be delivered as plain bytes.
// Vercel's CDN brotli-compresses responses for Content-Type application/octet-stream when the client sends Accept-Encoding: br
// (Safari and iOS's installer do). The reply then has Content-Encoding: br, Transfer-Encoding: chunked and no Content-Length, so Safari shows
// "Zero KB" and the over-the-air installer never gets a sized download. application/x-itunes-ipa is served as is, with Content-Length.

export const IPA_CONTENT_TYPE = "application/x-itunes-ipa";
/** What Safari / CFNetwork send, so the check sees what the phone will get. */
export const PHONE_ACCEPT_ENCODING = "gzip, deflate, br";

/** Returns null if the headers of a HEAD request describe a good IPA download, otherwise a sentence saying what's wrong. */
export function checkIpaHeaders(h: Headers, expectedBytes?: number): string | null {
  const enc = h.get("content-encoding");
  if (enc && enc.toLowerCase() !== "identity") return "the download is served compressed (Content-Encoding: " + enc + "), which iPhones can't install from";
  const len = h.get("content-length");
  if (!len) return "the download has no Content-Length, so the iPhone can't size it";
  if (expectedBytes !== undefined && Number(len) !== expectedBytes) return "the download is " + len + " bytes but the signed app is " + expectedBytes + " bytes";
  return null;
}

/** HEADs the URL the way a phone would. Returns the problem, or null if fine. */
export async function probeIpaUrl(url: string, expectedBytes?: number, f: typeof fetch = fetch): Promise<string | null> {
  try {
    const r = await f(url, { method: "HEAD", headers: { "accept-encoding": PHONE_ACCEPT_ENCODING }, redirect: "manual", signal: AbortSignal.timeout(15000) });
    if (r.status >= 300) return "the download URL answered HTTP " + r.status + (r.status < 400 ? " (a redirect)" : "");
    return checkIpaHeaders(r.headers, expectedBytes);
  } catch (e) { return "the download URL couldn't be reached from the server (" + (e as Error).message + ")"; }
}

/** The over-the-air install manifest. Like Apple's docs (and Feather/Assign's own installer) it lists the display/full-size images too; newer iOS can refuse an install without them. */
export function manifestItems(o: { ipaUrl: string; base: string; bundleId: string; version: string; title: string }) {
  return { items: [{ assets: [
    { kind: "software-package", url: o.ipaUrl },
    { kind: "display-image", url: o.base + "/icon-57.png" },
    { kind: "full-size-image", url: o.base + "/icon-512.png" },
  ], metadata: { "bundle-identifier": o.bundleId, "bundle-version": o.version, kind: "software", title: o.title } }] };
}

/** The same IPA through this site's own domain (a rewrite in vercel.json to the Blob store), e.g. https://site/ipa/<job>/<rand>/app.ipa. null if the URL isn't a signed-IPA URL. */
export function ownDomainIpaUrl(blobUrl: string, base: string): string | null {
  const m = /^https:\/\/[a-z0-9]+\.public\.blob\.vercel-storage\.com\/signed\/([0-9a-f]{32})\/([A-Za-z0-9_-]+)\/app\.ipa$/.exec(blobUrl);
  return m ? base + "/ipa/" + m[1] + "/" + m[2] + "/app.ipa" : null;
}
