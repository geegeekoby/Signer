// Endpoints used only by the GitHub Actions runner, authenticated with HMAC(SIGNER_RUNNER_SECRET, job id).
import * as plist from "plist";
import { put } from "@vercel/blob";
import { generateClientTokenFromReadWriteToken } from "@vercel/blob/client";
import { json, errMsg, origin } from "./_lib/http.js";
import { loadState, saveState } from "./_lib/store.js";
import { runnerToken, safeEqual, randomId } from "./_lib/crypto.js";
import { probeIpaUrl, manifestItems, ownDomainIpaUrl } from "./_lib/serving.js";
import { decideRunnerPost } from "./_lib/runnerpost.js";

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
  let job = await loadState<any>("job-" + id);
  if (!job) { await new Promise((r) => setTimeout(r, 1500)); job = await loadState<any>("job-" + id); } // a failed or stale read
  const b = (await req.json().catch(() => ({}))) as { url?: string; error?: string; runUrl?: string; bundleVersion?: string; report?: string; bytes?: number };
  const decision = decideRunnerPost(job, id, b);
  if (decision.action === "reject") return json({ error: "job not accepting results" }, 410);
  if (decision.action === "ack") return json({ ok: true, ignored: true });
  const report = typeof b.report === "string" ? b.report.slice(0, 3000) : undefined; // the runner's install check (no secrets)
  const { spec, ...rest } = job as any; // drop key/profile from the record once signing is over
  try {
    if (decision.action === "fail") {
      await saveState("job-" + id, { ...rest, status: "failed", error: decision.error, runUrl: b.runUrl, report });
      return json({ ok: true });
    }
    delete rest.error; delete rest.failedStep;
    // Make sure a phone will really get plain bytes of the right length before offering the install.
    const bad = await probeIpaUrl(decision.url, typeof b.bytes === "number" ? b.bytes : undefined);
    if (bad) { await saveState("job-" + id, { ...rest, status: "failed", error: "The signed app was built but " + bad + ".", runUrl: b.runUrl, report }); return json({ ok: true }); }
    const manifest = plist.build(manifestItems({ ipaUrl: decision.url, base: origin(req), bundleId: job.bundleId, version: b.bundleVersion || job.version, title: job.name }) as any);
    const m = await put("signed/" + id + "/" + randomId(8) + "/manifest.plist", manifest, { access: "public", addRandomSuffix: false, contentType: "text/xml", cacheControlMaxAge: 60 });
    // Second route: the same IPA from this site's own domain. Only offered if it really serves plain, complete bytes.
    let altInstallUrl: string | undefined;
    const own = ownDomainIpaUrl(decision.url, origin(req));
    if (own && !(await probeIpaUrl(own, typeof b.bytes === "number" ? b.bytes : undefined))) {
      const m2 = await put("signed/" + id + "/" + randomId(8) + "/manifest.plist", plist.build(manifestItems({ ipaUrl: own, base: origin(req), bundleId: job.bundleId, version: b.bundleVersion || job.version, title: job.name }) as any), { access: "public", addRandomSuffix: false, contentType: "text/xml", cacheControlMaxAge: 60 });
      altInstallUrl = "itms-services://?action=download-manifest&url=" + encodeURIComponent(m2.url);
    }
    await saveState("job-" + id, { ...rest, status: "done", runUrl: b.runUrl, report, downloadUrl: decision.url, installUrl: "itms-services://?action=download-manifest&url=" + encodeURIComponent(m.url), altInstallUrl });
    return json({ ok: true });
  } catch (e) { return json({ error: errMsg(e) }, 500); }
}
