// Endpoints used only by the GitHub Actions runner, authenticated with HMAC(SIGNER_RUNNER_SECRET, job id).
import * as plist from "plist";
import { put } from "@vercel/blob";
import { generateClientTokenFromReadWriteToken } from "@vercel/blob/client";
import { json, errMsg } from "./_lib/http.js";
import { loadState, saveState } from "./_lib/store.js";
import { runnerToken, safeEqual, randomId } from "./_lib/crypto.js";
import { probeIpaUrl } from "./_lib/serving.js";

const authed = (req: Request, id: string) => {
  const h = (req.headers.get("authorization") || "").replace(/^Bearer /, "");
  return !!id && /^[0-9a-f]{32}$/.test(id) && !!h && safeEqual(h, runnerToken(id));
};

export async function GET(req: Request) {
  const id = new URL(req.url).searchParams.get("id") || "";
  if (!authed(req, id)) return json({ error: "forbidden" }, 403);
  const job = await loadState<any>("job-" + id);
  if (!job || job.status !== "queued" || Date.now() - job.created > 3600_000) return json({ error: "job not available" }, 410);
  const pathname = "signed/" + id + "/" + randomId(8) + "/app.ipa";
  const uploadToken = await generateClientTokenFromReadWriteToken({ pathname, validUntil: Date.now() + 30 * 60_000, maximumSizeInBytes: 4 * 1024 * 1024 * 1024, addRandomSuffix: false } as any);
  await saveState("job-" + id, { ...job, status: "signing", pathname });
  return json({ ...job.spec, pathname, uploadToken });
}

export async function POST(req: Request) {
  const id = new URL(req.url).searchParams.get("id") || "";
  if (!authed(req, id)) return json({ error: "forbidden" }, 403);
  const job = await loadState<any>("job-" + id);
  if (!job || job.status !== "signing") return json({ error: "job not signing" }, 410);
  const b = (await req.json().catch(() => ({}))) as { url?: string; error?: string; runUrl?: string; bundleVersion?: string; report?: string; bytes?: number };
  const report = typeof b.report === "string" ? b.report.slice(0, 3000) : undefined; // the runner's install check (no secrets)
  const { spec, ...rest } = job; // drop key/profile from the record once signing is over
  try {
    if (b.error || !b.url || !b.url.includes("/" + job.pathname)) {
      await saveState("job-" + id, { ...rest, status: "failed", error: b.error || "Signing failed", runUrl: b.runUrl, report });
      return json({ ok: true });
    }
    // Make sure a phone will really get plain bytes of the right length before offering the install.
    const bad = await probeIpaUrl(b.url, typeof b.bytes === "number" ? b.bytes : undefined);
    if (bad) { await saveState("job-" + id, { ...rest, status: "failed", error: "The signed app was built but " + bad + ".", runUrl: b.runUrl, report }); return json({ ok: true }); }
    const manifest = plist.build({ items: [{ assets: [{ kind: "software-package", url: b.url }],
      metadata: { "bundle-identifier": job.bundleId, "bundle-version": (b.bundleVersion || job.version), kind: "software", title: job.name } }] } as any);
    const m = await put("signed/" + id + "/" + randomId(8) + "/manifest.plist", manifest, { access: "public", addRandomSuffix: false, contentType: "text/xml", cacheControlMaxAge: 60 });
    await saveState("job-" + id, { ...rest, status: "done", runUrl: b.runUrl, report, downloadUrl: b.url, installUrl: "itms-services://?action=download-manifest&url=" + encodeURIComponent(m.url) });
    return json({ ok: true });
  } catch (e) { return json({ error: errMsg(e) }, 500); }
}
