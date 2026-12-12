import test from "node:test";
import assert from "node:assert/strict";
import { runStep, ensureCert, teamBundleId, STEPS, type Job, type Env, type DevLike, type Cert, type CertInfo } from "../api/_lib/signflow.js";
import { DevClient, friendlyAppIdError } from "../api/_lib/dev.js";
import { AppleError } from "../api/_lib/gsa.js";

type Calls = string[];
function fake(over: Partial<DevLike> = {}, calls: Calls = []) {
  let certs: CertInfo[] = [];
  const dev: DevLike = {
    listTeams: async () => { calls.push("listTeams"); return []; },
    ensureDevice: async (_t, name, udid) => { calls.push("device:" + udid); },
    listCerts: async () => { calls.push("listCerts"); return certs; },
    revokeCert: async (_t, s) => { calls.push("revoke:" + s); certs = certs.filter(c => c.serial !== s); },
    submitCSR: async () => { calls.push("csr"); certs.push({ serial: "AA11", machineName: "Assign Web", content: Buffer.from("der") }); return "AA11"; },
    ensureAppId: async (_t, _n, id) => { calls.push("appid:" + id); return "APPID1"; },
    downloadProfile: async () => { calls.push("profile"); return Buffer.from("PROFILE"); },
    ...over,
  };
  let saved: Cert | null = null;
  const env: Env = { dev, teamId: "TEAM123", isFree: true, device: { udid: "UDID-1", product: "iPhone15,2" },
    loadCert: async () => saved, saveCert: async (c) => { saved = c; calls.push("saveCert"); },
    makeKeyAndCSR: () => ({ keyPem: "KEY", csrPem: "CSR" }), derToPem: (b) => "PEM:" + b.toString(), dispatch: async () => {} };
  return { env, dev, calls, setCerts: (c: CertInfo[]) => { certs = c; }, getSaved: () => saved };
}
const job = (): Job => ({ status: "preparing", step: "device", created: 1, ipaUrl: "https://x.public.blob.vercel-storage.com/uploads/app.ipa", reqBundleId: "com.example.app", bundleId: "com.example.app.TEAM123", name: "Example", version: "1" });

test("full flow runs device, cert, appid, profile in order and queues the job with the spec", async () => {
  const f = fake(); let j = job();
  const seen: string[] = [];
  while (j.status === "preparing") { seen.push(j.step); j = await runStep(j, f.env); }
  assert.deepEqual(seen, STEPS);
  assert.equal(j.status, "queued"); assert.equal(j.step, "done");
  assert.equal(j.bundleId, "com.example.app.TEAM123");
  const spec = j.spec as any;
  assert.equal(spec.keyPem, "KEY"); assert.equal(spec.certPem, "PEM:der"); assert.equal(spec.profile, Buffer.from("PROFILE").toString("base64")); assert.equal(spec.bundleId, "com.example.app.TEAM123");
  assert.equal(spec.udid, "UDID-1"); // the runner checks the profile contains this device
  assert.ok(f.calls.includes("device:UDID-1"));
});

test("steps are idempotent: running the cert step twice reuses the saved certificate", async () => {
  const f = fake();
  await ensureCert(f.env); await ensureCert(f.env);
  assert.equal(f.calls.filter(c => c === "csr").length, 1);
});

test("at the free certificate limit our own old certificate is revoked and the CSR retried", async () => {
  let n = 0; const f = fake({ submitCSR: async () => { n++; if (n === 1) throw new Error("already have a current iOS Development certificate"); return "BB22"; } });
  f.setCerts([{ serial: "OLD1", machineName: "Assign Web", content: Buffer.from("o") }]);
  // second listCerts must contain the new cert
  const orig = f.dev.listCerts; let lists = 0;
  f.dev.listCerts = async (t) => { lists++; const r = await orig(t); return lists >= 2 ? [...r, { serial: "BB22", content: Buffer.from("new") }] : r; };
  const c = await ensureCert(f.env);
  assert.equal(c.serial, "BB22"); assert.ok(f.calls.includes("revoke:OLD1"));
});

test("a certificate made by something else is never revoked; the user gets clear instructions", async () => {
  const f = fake({ submitCSR: async () => { throw new Error("limit"); } });
  f.setCerts([{ serial: "X1", machineName: "Xcode on Macbook" }]);
  await assert.rejects(ensureCert(f.env), /only one.*Xcode on Macbook.*Revoke it/s);
  assert.ok(!f.calls.some(c => c.startsWith("revoke")));
});

test("team bundle id suffix is added once", () => {
  assert.equal(teamBundleId("a.b", "T1"), "a.b.T1"); assert.equal(teamBundleId("a.b.T1", "T1"), "a.b.T1");
});

class MockDev extends DevClient {
  calls: [string, any][] = [];
  constructor(private script: Record<string, (b: any) => any>) { super("adsid", "tok"); }
  async send(path: string, body: Record<string, unknown> = {}) { this.calls.push([path, body]); return this.script[path](body); }
}

test("ensureAppId reuses an existing App ID (free accounts only get 10 per 7 days)", async () => {
  const d = new MockDev({ "ios/listAppIds.action": () => ({ appIds: [{ identifier: "Com.Example.App.TEAM123", appIdId: "ID9" }] }) });
  assert.equal(await d.ensureAppId("T", "Example", "com.example.app.TEAM123"), "ID9");
  assert.ok(!d.calls.some(([p]) => p === "ios/addAppId.action"));
});

test("ensureAppId creates one when missing, with a plain-text name", async () => {
  const d = new MockDev({ "ios/listAppIds.action": () => ({ appIds: [] }), "ios/addAppId.action": (b) => ({ appId: { appIdId: "NEW1" }, echo: b }) });
  assert.equal(await d.ensureAppId("T", "My App! (beta)", "x.y.T"), "NEW1");
  assert.equal(d.calls[1][1].name, "My App beta");
});

test("the App ID limit becomes an explanation with the date it frees up", async () => {
  const d = new MockDev({ "ios/listAppIds.action": () => ({ appIds: [{ identifier: "a", appIdId: "1", expirationDate: new Date("2026-12-15T00:00:00Z") }, { identifier: "b", appIdId: "2", expirationDate: new Date("2026-12-14T00:00:00Z") }] }),
    "ios/addAppId.action": () => { throw new AppleError(35, "You have reached the maximum number of App IDs (Apple code 35)"); } });
  await assert.rejects(d.ensureAppId("T", "N", "new.id.T"), /10 App IDs for the week.*2026-12-14/s);
});

test("friendlyAppIdError leaves other errors alone", () => {
  const e = new Error("boom"); assert.equal(friendlyAppIdError(e), e);
});

test("a missing provisioning profile is an error, not an empty job", async () => {
  const d = new MockDev({ "ios/downloadTeamProvisioningProfile.action": () => ({}) });
  await assert.rejects(d.downloadProfile("T", "1"), /No provisioning profile/);
});
