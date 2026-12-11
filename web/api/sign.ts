// Prepares a development identity for the uploaded IPA and hands signing to GitHub Actions.
import { waitUntil } from "@vercel/functions";
import { json, isOwner, origin, errMsg } from "./_lib/http.js";
import { loadState, saveState, cleanup } from "./_lib/store.js";
import { randomId } from "./_lib/crypto.js";
import { DevClient, makeKeyAndCSR, derToPem } from "./_lib/dev.js";

export const maxDuration = 60;
const blobHost = /^https:\/\/[a-z0-9]+\.public\.blob\.vercel-storage\.com\/uploads\//;

export async function GET(req: Request) {
  if (!isOwner(req)) return json({ error: "Not signed in" }, 401);
  const id = new URL(req.url).searchParams.get("id") || "";
  const job = await loadState<any>("job-" + id);
  if (!job) return json({ error: "Unknown job" }, 404);
  return json({ status: job.status, error: job.error, installUrl: job.installUrl, bundleId: job.bundleId, runUrl: job.runUrl });
}

export async function POST(req: Request) {
  if (!isOwner(req)) return json({ error: "Not signed in" }, 401);
  waitUntil(cleanup().catch(() => 0));
  const { ipaUrl, bundleId, name, version } = (await req.json().catch(() => ({}))) as Record<string, string>;
  if (!ipaUrl || !blobHost.test(ipaUrl) || !bundleId) return json({ error: "Upload an IPA first" }, 400);
  const [apple, device] = await Promise.all([loadState<any>("apple"), loadState<any>("device")]);
  if (!apple) return json({ error: "Sign in with your Apple ID first" }, 400);
  if (!device) return json({ error: "Install the device-ID profile first" }, 400);
  if (!process.env.GITHUB_DISPATCH_TOKEN) return json({ error: "GITHUB_DISPATCH_TOKEN is not set in Vercel, so signing can't start." }, 503);
  try {
    const dev = new DevClient(apple.session.adsid, apple.xcode);
    const teamId: string = apple.team.teamId;
    try { await dev.listTeams(); } catch { return json({ error: "Your Apple session expired. Sign in again." }, 401); }
    await dev.ensureDevice(teamId, "Assign " + (device.product || "iPhone"), device.udid);

    let cert = await loadState<{ serial: string; keyPem: string; certPem: string }>("cert-" + teamId);
    let certs = await dev.listCerts(teamId);
    if (!cert || !certs.some(c => c.serial.toLowerCase() === cert!.serial.toLowerCase())) {
      const { keyPem, csrPem } = makeKeyAndCSR();
      let serial: string;
      try { serial = await dev.submitCSR(teamId, csrPem, "Assign Web"); }
      catch (e) {
        const ours = certs.filter(c => (c.machineName || "").startsWith("Assign") || (c.machineName || "").startsWith("Signer"));
        if (!ours.length) throw e;
        for (const c of ours) await dev.revokeCert(teamId, c.serial);
        serial = await dev.submitCSR(teamId, csrPem, "Assign Web");
      }
      certs = await dev.listCerts(teamId);
      const mine = certs.find(c => c.serial.toLowerCase() === serial.toLowerCase());
      if (!mine?.content) throw new Error("Apple created the certificate but didn't return it");
      cert = { serial, keyPem, certPem: derToPem(mine.content) };
      await saveState("cert-" + teamId, cert);
    }
    const newId = bundleId.endsWith("." + teamId) ? bundleId : bundleId + "." + teamId;
    const appIdId = await dev.ensureAppId(teamId, name || "App", newId);
    const profile = await dev.downloadProfile(teamId, appIdId);

    const id = randomId();
    await saveState("job-" + id, {
      status: "queued", created: Date.now(), bundleId: newId, name: name || "App", version: version || "1.0",
      spec: { ipaUrl, keyPem: cert.keyPem, certPem: cert.certPem, profile: profile.toString("base64"), bundleId: newId, strip: !!apple.team.isFree || true },
    });
    const repo = process.env.GITHUB_REPO || "geegeekoby/Signer";
    const r = await fetch("https://api.github.com/repos/" + repo + "/actions/workflows/web-sign.yml/dispatches", {
      method: "POST",
      headers: { authorization: "Bearer " + process.env.GITHUB_DISPATCH_TOKEN, accept: "application/vnd.github+json", "x-github-api-version": "2022-11-28", "user-agent": "signer-web" },
      body: JSON.stringify({ ref: process.env.GITHUB_REF_NAME || "main", inputs: { job_id: id, callback: origin(req) } }),
    });
    if (!r.ok) throw new Error("GitHub refused to start the signing workflow (HTTP " + r.status + "): " + (await r.text()).slice(0, 200));
    return json({ id, bundleId: newId });
  } catch (e) { return json({ error: errMsg(e) }, 400); }
}
