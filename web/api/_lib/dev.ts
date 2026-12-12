// Part of Assign (GPL-3.0-or-later). Apple developer services (QH65B2) client.
// Ported from Impactor's plume_core (https://github.com/claration/impactor, MPL-2.0); this file is also available under MPL-2.0.
import crypto from "node:crypto";
import * as plist from "plist";
import forge from "node-forge";
import { anisetteHeaders } from "./anisette.js";
import { AppleError } from "./gsa.js";
import { stepFetch } from "./net.js";

export class DevClient {
  constructor(private adsid: string, private token: string) {}
  async send(path: string, body: Record<string, unknown> = {}): Promise<Record<string, any>> {
    const h = await anisetteHeaders({ clientInfo: true, appInfo: true });
    const r = await stepFetch(fetch as any, "https://developerservices2.apple.com/services/QH65B2/" + path, "Apple developer services", 25000, {
      method: "POST",
      headers: { ...h, "Content-Type": "text/x-xml-plist", Accept: "text/x-xml-plist", "Accept-Language": "en-us", "User-Agent": "Xcode",
        "X-Apple-I-Identity-Id": this.adsid, "X-Apple-GS-Token": this.token },
      body: plist.build({ ...body, requestId: crypto.randomUUID().toUpperCase() } as any),
    });
    let d: any;
    try { d = plist.parse(await r.text()); } catch { throw new AppleError(r.status, "Developer services returned an unreadable response (HTTP " + r.status + ")"); }
    if (d.resultCode && d.resultCode !== 0) throw new AppleError(d.resultCode, d.userString || d.resultString || "Developer services error");
    return d;
  }
  async listTeams() {
    const r = await this.send("listTeams.action");
    return (r.teams || []).map((t: any) => ({ teamId: t.teamId as string, name: (t.name || t.teamId) as string, isFree: !!t.xcodeFreeOnly || (t.memberships || []).some((m: any) => String(m.name || "").includes("Free")) }));
  }
  async ensureDevice(teamId: string, name: string, udid: string) {
    const r = await this.send("ios/listDevices.action", { teamId });
    if ((r.devices || []).some((d: any) => String(d.deviceNumber).toLowerCase() === udid.toLowerCase())) return;
    await this.send("ios/addDevice.action", { teamId, name, deviceNumber: udid });
  }
  async listCerts(teamId: string): Promise<{ serial: string; machineName?: string; content?: Buffer }[]> {
    const r = await this.send("ios/listAllDevelopmentCerts.action", { teamId });
    return (r.certificates || []).map((c: any) => ({ serial: String(c.serialNumber), machineName: c.machineName as string | undefined, content: c.certContent ? Buffer.from(c.certContent) : undefined }));
  }
  async revokeCert(teamId: string, serialNumber: string) { await this.send("ios/revokeDevelopmentCert.action", { teamId, serialNumber }); }
  async submitCSR(teamId: string, csr: string, machineName: string) {
    const r = await this.send("ios/submitDevelopmentCSR.action", { teamId, csrContent: csr, machineId: crypto.randomUUID().toUpperCase(), machineName });
    return String(r.certRequest?.serialNum);
  }
  async ensureAppId(teamId: string, name: string, identifier: string) {
    const r = await this.send("ios/listAppIds.action", { teamId });
    const hit = (r.appIds || []).find((a: any) => a.identifier === identifier);
    if (hit) return String(hit.appIdId);
    const clean = name.replace(/[^A-Za-z]/g, "").slice(0, 48) || "AssignApp";
    const a = await this.send("ios/addAppId.action", { teamId, name: clean, identifier });
    return String(a.appId?.appIdId);
  }
  async downloadProfile(teamId: string, appIdId: string): Promise<Buffer> {
    const r = await this.send("ios/downloadTeamProvisioningProfile.action", { teamId, appIdId });
    if (!r.provisioningProfile?.encodedProfile) throw new AppleError(-1, "No provisioning profile returned");
    return Buffer.from(r.provisioningProfile.encodedProfile);
  }
}

/** New RSA-2048 key + PKCS#10 CSR (PEM). */
export function makeKeyAndCSR() {
  const { privateKey, publicKey } = crypto.generateKeyPairSync("rsa", { modulusLength: 2048 });
  const keyPem = privateKey.export({ type: "pkcs1", format: "pem" }).toString();
  const csr = forge.pki.createCertificationRequest();
  csr.publicKey = forge.pki.publicKeyFromPem(publicKey.export({ type: "spki", format: "pem" }).toString());
  csr.setSubject([{ name: "countryName", value: "US" }, { name: "commonName", value: "Assign Web" }]);
  csr.sign(forge.pki.privateKeyFromPem(keyPem) as forge.pki.rsa.PrivateKey, forge.md.sha256.create());
  return { keyPem, csrPem: forge.pki.certificationRequestToPem(csr) };
}
export const derToPem = (der: Buffer, label = "CERTIFICATE") =>
  "-----BEGIN " + label + "-----\n" + der.toString("base64").match(/.{1,64}/g)!.join("\n") + "\n-----END " + label + "-----\n";
