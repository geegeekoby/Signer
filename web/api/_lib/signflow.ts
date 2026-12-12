// Part of Assign (GPL-3.0-or-later). The "prepare an identity for this IPA" flow, split into short idempotent steps so that no single
// request comes near the function time limit and a dropped connection can simply be retried. Dependencies are injected so it can be tested with mocks.
// Behaviour follows Impactor's free-account flow: register the device, reuse or create one development certificate (revoking our own old one
// at the limit), reuse or create the App ID, download the provisioning profile, then hand off to GitHub Actions.

export type Step = "device" | "cert" | "appid" | "profile" | "done";
export const STEPS: Step[] = ["device", "cert", "appid", "profile"];
export const STEP_LABELS: Record<Step, string> = {
  device: "Registering your iPhone with Apple",
  cert: "Getting a development certificate",
  appid: "Creating the App ID for this app",
  profile: "Downloading the provisioning profile and starting the signer",
  done: "Handed to the signer",
};

export type Job = {
  status: "preparing" | "queued" | "signing" | "done" | "failed";
  step: Step; created: number; running?: number; queuedAt?: number; deviceLabel?: string; sid?: string; testApp?: boolean; altInstallUrl?: string;
  ipaUrl: string; reqBundleId: string; bundleId: string; name: string; version: string;
  appIdId?: string; error?: string; downloadUrl?: string; report?: string; failedStep?: Step; runUrl?: string; installUrl?: string; pathname?: string;
  spec?: Record<string, unknown>;
};
export type Cert = { serial: string; keyPem: string; certPem: string };
export type CertInfo = { serial: string; machineName?: string; content?: Buffer };
export interface DevLike {
  listTeams(): Promise<unknown>;
  ensureDevice(teamId: string, name: string, udid: string): Promise<void>;
  listCerts(teamId: string): Promise<CertInfo[]>;
  revokeCert(teamId: string, serial: string): Promise<void>;
  submitCSR(teamId: string, csrPem: string, machineName: string): Promise<string>;
  ensureAppId(teamId: string, name: string, identifier: string): Promise<string>;
  downloadProfile(teamId: string, appIdId: string): Promise<Buffer>;
}
export interface Env {
  dev: DevLike; teamId: string; isFree: boolean; device: { udid: string; product?: string };
  loadCert(): Promise<Cert | null>; saveCert(c: Cert): Promise<void>;
  makeKeyAndCSR(): { keyPem: string; csrPem: string }; derToPem(der: Buffer): string;
  dispatch(): Promise<void>; log?(msg: string): void;
}

const isOurs = (c: CertInfo) => /^(Assign|Signer)/.test(c.machineName || "");

/** Bundle ID Apple will accept for a free team: unique per team, so suffix the team ID once. */
export const teamBundleId = (bundleId: string, teamId: string) => (bundleId.endsWith("." + teamId) ? bundleId : bundleId + "." + teamId);

export async function ensureCert(env: Env): Promise<Cert> {
  const { dev, teamId } = env;
  let cert = await env.loadCert();
  let certs = await dev.listCerts(teamId);
  if (cert && certs.some(c => c.serial.toLowerCase() === cert!.serial.toLowerCase())) return cert;
  const { keyPem, csrPem } = env.makeKeyAndCSR();
  let serial: string;
  try { serial = await dev.submitCSR(teamId, csrPem, "Assign Web"); }
  catch (e) {
    const ours = certs.filter(isOurs);
    if (!ours.length) {
      const others = certs.map(c => c.machineName || "unnamed").slice(0, 3).join(", ");
      throw new Error("Apple wouldn't issue another development certificate (a free account can have only one)." + (others ? " The existing one is from: " + others + "." : "") +
        " Revoke it at developer.apple.com/account/resources/certificates, or in Xcode, then try again. [" + (e as Error).message + "]");
    }
    for (const c of ours) await dev.revokeCert(teamId, c.serial);
    serial = await dev.submitCSR(teamId, csrPem, "Assign Web");
  }
  certs = await dev.listCerts(teamId);
  const mine = certs.find(c => c.serial.toLowerCase() === serial.toLowerCase());
  if (!mine?.content) throw new Error("Apple created the certificate but didn't return it");
  cert = { serial, keyPem, certPem: env.derToPem(mine.content) };
  await env.saveCert(cert);
  return cert;
}

/** Runs the job's current step and moves it to the next. Every step is safe to run twice. Throws on failure; the caller records the error. */
export async function runStep(job: Job, env: Env): Promise<Job> {
  const { dev, teamId } = env;
  switch (job.step) {
    case "device":
      try { await dev.listTeams(); } catch { throw new Error("Your Apple session expired. Sign in to your Apple ID again, then retry."); }
      await dev.ensureDevice(teamId, "Assign " + (env.device.product || "iPhone"), env.device.udid);
      return { ...job, step: "cert" };
    case "cert":
      await ensureCert(env);
      return { ...job, step: "appid" };
    case "appid": {
      const bundleId = teamBundleId(job.reqBundleId, teamId);
      const appIdId = await dev.ensureAppId(teamId, job.name || "App", bundleId);
      return { ...job, bundleId, appIdId, step: "profile" };
    }
    case "profile": {
      const cert = await env.loadCert();
      if (!cert) throw new Error("The development certificate went missing; please try again");
      const profile = await dev.downloadProfile(teamId, job.appIdId!);
      const queued: Job = { ...job, status: "queued", step: "done", spec: { ipaUrl: job.ipaUrl, keyPem: cert.keyPem, certPem: cert.certPem, profile: profile.toString("base64"), bundleId: job.bundleId, strip: true, udid: env.device.udid } };
      return queued;
    }
    default: return job;
  }
}
