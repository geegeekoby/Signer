// Prepares a development identity for the uploaded IPA and hands signing to GitHub Actions.
// The work is split into short steps (see _lib/signflow.ts). The page calls POST {action:"start"}, then POST {action:"step", id} until the job is
// queued, then polls GET ?id=. If a connection drops ("Load failed") the page just asks again: every step is idempotent and guarded by a lock.
import { waitUntil } from "@vercel/functions";
import { json, isOwner, origin, errMsg } from "./_lib/http.js";
import { loadState, saveState, cleanup } from "./_lib/store.js";
import { randomId } from "./_lib/crypto.js";
import { DevClient, makeKeyAndCSR, derToPem } from "./_lib/dev.js";
import { runStep, STEP_LABELS, STEPS, teamBundleId, type Job } from "./_lib/signflow.js";
import { NetStepError } from "./_lib/net.js";
import { watchJob } from "./_lib/runwatch.js";
import { reqSid, sidOf, deviceKey, appleKey } from "./_lib/fresh.js";

export const maxDuration = 60;
/** The tiny test app's unsigned IPA (published by the "Test app" workflow). */
export const TEST_IPA_URL = process.env.TEST_IPA_URL || "https://github.com/geegeekoby/Signer/releases/download/testapp/AssignTest.ipa";
const blobHost = /^https:\/\/[a-z0-9]+\.public\.blob\.vercel-storage\.com\/uploads\//;
const LOCK_MS = 55_000;

const view = (id: string, j: Job) => ({ id, status: j.status, step: j.step, stepNumber: Math.max(1, STEPS.indexOf(j.step) + 1), steps: STEPS.length,
  label: STEP_LABELS[j.step], error: j.error, failedStep: j.failedStep, installUrl: j.installUrl, altInstallUrl: j.altInstallUrl, testApp: j.testApp, downloadUrl: j.downloadUrl, report: j.report, deviceLabel: j.deviceLabel, bundleId: j.bundleId, runUrl: j.runUrl });

export async function GET(req: Request) {
  if (!isOwner(req)) return json({ error: "Not signed in" }, 401);
  const id = new URL(req.url).searchParams.get("id") || "";
  const job = /^[0-9a-f]{32}$/.test(id) ? await loadState<Job>("job-" + id) : null;
  if (!job) return json({ error: "Unknown job" }, 404);
  // Signing runs on GitHub; if that run died or never started without calling back, say so now instead of waiting forever.
  const err = await watchJob(job, id, process.env.GITHUB_REPO || "geegeekoby/Signer", process.env.GITHUB_DISPATCH_TOKEN);
  if (err) {
    const fresh = await loadState<Job>("job-" + id);
    if (fresh && (fresh.status === "queued" || fresh.status === "signing")) { // the runner may have called back in the meantime
      const { spec, running, ...rest } = fresh as any;
      const failed: Job = { ...rest, status: "failed", error: err, failedStep: fresh.step };
      await saveState("job-" + id, failed);
      console.log("[sign] watchdog: " + err.slice(0, 200));
      return json(view(id, failed));
    }
    if (fresh) return json(view(id, fresh));
  }
  return json(view(id, job));
}

export async function POST(req: Request) {
  if (!isOwner(req)) return json({ error: "Not signed in" }, 401);
  const body = (await req.json().catch(() => ({}))) as Record<string, any>;
  try {
    if (body.action === "step") return await step(req, body.id || "");
    return await start(req, body);
  } catch (e) { return json({ error: errMsg(e) }, 400); }
}

async function start(_req: Request, body: Record<string, any>) {
  waitUntil(cleanup().catch(() => 0));
  const testApp = body.testApp === true || (body.testApp as unknown) === "true";
  const { ipaUrl, bundleId, name, version } = testApp ? { ipaUrl: TEST_IPA_URL, bundleId: "com.geegeekoby.assigntest", name: "Assign Test", version: "1" } : body;
  if (!ipaUrl || !(testApp || blobHost.test(ipaUrl)) || !bundleId) return json({ error: "Upload an IPA first" }, 400);
  const sid = reqSid(_req);
  if (!sid) return json({ error: "This page is out of date. Reload it, register this iPhone and sign in to your Apple ID again." }, 400);
  const [apple, device] = await Promise.all([loadState<any>(appleKey(sid)), loadState<any>(deviceKey(sid))]);
  if (!apple) return json({ error: "Sign in with your Apple ID first" }, 400);
  if (!device) return json({ error: "Install the device-ID profile first" }, 400);
  if (!process.env.GITHUB_DISPATCH_TOKEN) return json({ error: "GITHUB_DISPATCH_TOKEN is not set in Vercel, so signing can't start." }, 503);
  const id = randomId();
  const job: Job = { status: "preparing", step: "device", created: Date.now(), ipaUrl, reqBundleId: bundleId, bundleId: teamBundleId(bundleId, apple.team.teamId), name: name || "App", version: version || "1.0", sid, ...(testApp ? { testApp: true } : {}),
    deviceLabel: (device.product || "iPhone") + (device.version ? ", iOS build " + device.version : "") + ", UDID ending " + String(device.udid).slice(-6) };
  await saveState("job-" + id, job);
  console.log("[sign] job started");
  return json(view(id, job));
}

async function step(req: Request, id: string) {
  const job = /^[0-9a-f]{32}$/.test(id) ? await loadState<Job>("job-" + id) : null;
  if (!job) return json({ error: "Unknown job" }, 404);
  if (job.status !== "preparing") return json(view(id, job)); // already handed on (or failed): just report
  if (job.running && Date.now() - job.running < LOCK_MS) return json({ ...view(id, job), busy: true });
  const sid = sidOf((job as any).sid);
  if (!sid) return json({ error: "This job is from an older page. Reload and start again." }, 400);
  const [apple, device] = await Promise.all([loadState<any>(appleKey(sid)), loadState<any>(deviceKey(sid))]);
  if (!apple || !device) return json({ error: "This page was reloaded, so register this iPhone and sign in to your Apple ID again." }, 400);
  const teamId: string = apple.team.teamId;
  await saveState("job-" + id, { ...job, running: Date.now() });
  const t0 = Date.now(), at = job.step;
  try {
    const next = await runStep(job, {
      dev: new DevClient(apple.session.adsid, apple.xcode), teamId, isFree: !!apple.team.isFree, device,
      loadCert: () => loadState("cert-" + teamId), saveCert: (c) => saveState("cert-" + teamId, c),
      makeKeyAndCSR, derToPem,
      dispatch: async () => {},
    });
    delete next.running;
    if (next.status === "queued") {
      await saveState("job-" + id, { ...next, queuedAt: Date.now() });
      const repo = process.env.GITHUB_REPO || "geegeekoby/Signer";
      const r = await fetch("https://api.github.com/repos/" + repo + "/actions/workflows/web-sign.yml/dispatches", {
        method: "POST", signal: AbortSignal.timeout(15000),
        headers: { authorization: "Bearer " + process.env.GITHUB_DISPATCH_TOKEN, accept: "application/vnd.github+json", "x-github-api-version": "2022-11-28", "user-agent": "signer-web" },
        body: JSON.stringify({ ref: process.env.GITHUB_REF_NAME || "main", inputs: { job_id: id, callback: origin(req) } }),
      });
      if (!r.ok) throw new Error("GitHub refused to start the signing workflow (HTTP " + r.status + "): " + (await r.text()).slice(0, 200));
    } else await saveState("job-" + id, next);
    console.log("[sign] step " + at + " ok in " + (Date.now() - t0) + "ms");
    return json(view(id, next));
  } catch (e) {
    if (e instanceof NetStepError) { // a timeout talking to Apple: leave the job as it was so the page can retry this step
      await saveState("job-" + id, { ...job, running: undefined });
      console.log("[sign] step " + at + " network problem after " + (Date.now() - t0) + "ms: " + e.message);
      return json({ ...view(id, job), retryable: true, error: e.message });
    }
    const { spec, running, ...rest } = job as any;
    const failed: Job = { ...rest, status: "failed", error: errMsg(e), failedStep: at };
    await saveState("job-" + id, failed);
    console.log("[sign] step " + at + " failed in " + (Date.now() - t0) + "ms: " + String((e as any)?.code ?? "") + " " + errMsg(e).slice(0, 200));
    return json(view(id, failed));
  }
}
