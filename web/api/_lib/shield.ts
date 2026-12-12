// Assign Shield: which names get blocked, and the .mobileconfig that points an iPhone at the DoH endpoint.
// Why these names: see docs/ASSIGN_SHIELD.md. A rule matches the name itself and everything below it.

// Certificate revocation and validity checks, the reason a signed app "gets revoked".
export const REVOKE_HOSTS = [
  // OCSP responders for Apple's certificate authorities
  "ocsp.apple.com", "ocsp2.apple.com", "ocsp3.apple.com", "ocsp4.apple.com", "ocsp2-lb.apple.com", "ocsp2.g.aaplimg.com", "ocsp2-lb.apple.com.akadns.net",
  // Apple's "is this certificate still valid" service and CRL / issuer-certificate hosts
  "valid.apple.com", "crl.apple.com", "crl2.apple.com", "crl3.apple.com", "certs.apple.com",
  // Provisioning Profile Qualification: where iOS asks Apple whether an app's profile is still allowed
  "ppq.apple.com", "ppq-ext.apple.com", "use1-ppq-ext-prod.apple.com", "usw2-ppq-ext-prod.apple.com", "ppq-ext.v.aaplimg.com", "ppq-st-ext.itunes.apple.com",
];
// Added only by the second profile: stops iOS finding out that an update exists.
export const UPDATE_HOSTS = ["gdmf.apple.com", "mesu.apple.com", "appldnld.apple.com", "updates.cdn-apple.com", "updates-http.cdn-apple.com"];

// Names the signer, the App Store and Apple ID need. Never blocked; the tests check it, and SHIELD_ALLOW can add to it.
export const NEVER_BLOCK = [
  "gsa.apple.com", "gsas.apple.com", "idmsa.apple.com", "appleid.apple.com", "developerservices2.apple.com", "developer.apple.com",
  "buy.itunes.apple.com", "itunes.apple.com", "init.itunes.apple.com", "apps.apple.com", "api.push.apple.com", "push.apple.com", "albert.apple.com", "setup.icloud.com",
  "icloud.com", "apple.com", "mask-api.icloud.com", "ocsp.digicert.com", "api.palera.in", "app.localhost.direct", "github.com", "api.github.com",
];

export type ShieldSet = "revoke" | "updates";
export function rulesFor(set: ShieldSet, extra: string[] = []): Set<string> {
  return new Set([...REVOKE_HOSTS, ...(set === "updates" ? UPDATE_HOSTS : []), ...extra].map(s => s.trim().toLowerCase().replace(/^\*\./, "").replace(/\.$/, "")).filter(Boolean));
}
// Returns the rule that matches name (or one of its parent domains), else null. allow wins over block.
export function matchRule(name: string, rules: Set<string>, allow: Set<string> = new Set()): string | null {
  const labels = name.toLowerCase().replace(/\.$/, "").split(".");
  for (let i = 0; i < labels.length; i++) if (allow.has(labels.slice(i).join("."))) return null;
  for (let i = 0; i < labels.length; i++) { const s = labels.slice(i).join("."); if (rules.has(s)) return s; }
  return null;
}

// ---- .mobileconfig ----
export type ProfileVariant = { id: ShieldSet; file: string; name: string; endpointPath: string; description: string; identifier: string; uuid: string; contentUuid: string };
export const VARIANTS: Record<ShieldSet, ProfileVariant> = {
  revoke: {
    id: "revoke", file: "Assign-Shield.mobileconfig", name: "Assign Shield (block revokes)", endpointPath: "/dns-query",
    description: "Encrypted DNS that stops your iPhone asking Apple whether signed apps have been revoked. Everything else resolves normally.",
    identifier: "com.geegeekoby.assign.shield", uuid: "5E0B1F57-4C0A-4B7E-9D0B-6A3C1D2E7A01", contentUuid: "5E0B1F57-4C0A-4B7E-9D0B-6A3C1D2E7A02",
  },
  updates: {
    id: "updates", file: "Assign-Shield-NoUpdates.mobileconfig", name: "Assign Shield + hold iOS updates", endpointPath: "/dns-query/updates",
    description: "Everything in Assign Shield (block revokes), and it also hides iOS update checks so Settings never offers an update.",
    identifier: "com.geegeekoby.assign.shield.noupdates", uuid: "5E0B1F57-4C0A-4B7E-9D0B-6A3C1D2E7A11", contentUuid: "5E0B1F57-4C0A-4B7E-9D0B-6A3C1D2E7A12",
  },
};
const esc = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

export function buildProfile(v: ProfileVariant, baseUrl: string): string {
  const url = baseUrl.replace(/\/+$/, "") + v.endpointPath;
  return '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0">\n<dict>\n' +
    "\t<key>PayloadContent</key>\n\t<array>\n\t\t<dict>\n" +
    "\t\t\t<key>DNSSettings</key>\n\t\t\t<dict>\n\t\t\t\t<key>DNSProtocol</key>\n\t\t\t\t<string>HTTPS</string>\n\t\t\t\t<key>ServerURL</key>\n\t\t\t\t<string>" + esc(url) + "</string>\n\t\t\t</dict>\n" +
    "\t\t\t<key>PayloadDescription</key>\n\t\t\t<string>" + esc(v.description) + "</string>\n" +
    "\t\t\t<key>PayloadDisplayName</key>\n\t\t\t<string>" + esc(v.name) + "</string>\n" +
    "\t\t\t<key>PayloadIdentifier</key>\n\t\t\t<string>" + v.identifier + ".dns</string>\n" +
    "\t\t\t<key>PayloadType</key>\n\t\t\t<string>com.apple.dnsSettings.managed</string>\n" +
    "\t\t\t<key>PayloadUUID</key>\n\t\t\t<string>" + v.contentUuid + "</string>\n" +
    "\t\t\t<key>PayloadVersion</key>\n\t\t\t<integer>1</integer>\n\t\t</dict>\n\t</array>\n" +
    "\t<key>PayloadDescription</key>\n\t<string>" + esc(v.description) + "</string>\n" +
    "\t<key>PayloadDisplayName</key>\n\t<string>" + esc(v.name) + "</string>\n" +
    "\t<key>PayloadIdentifier</key>\n\t<string>" + v.identifier + "</string>\n" +
    "\t<key>PayloadOrganization</key>\n\t<string>Assign</string>\n" +
    "\t<key>PayloadRemovalDisallowed</key>\n\t<false/>\n" +
    "\t<key>PayloadType</key>\n\t<string>Configuration</string>\n" +
    "\t<key>PayloadUUID</key>\n\t<string>" + v.uuid + "</string>\n" +
    "\t<key>PayloadVersion</key>\n\t<integer>1</integer>\n</dict>\n</plist>\n";
}
