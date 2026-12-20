# Assign Shield

Assign Shield is a DNS profile for iPhone. It points the phone at a small DNS-over-HTTPS (DoH) endpoint on Assign Web
that refuses to answer for Apple's certificate-check servers and passes every other lookup straight through.
Without those checks, iOS can't find out that the certificate behind a sideloaded or enterprise-signed app was revoked.

It's original code: a DoH server written for Assign (RFC 8484 / RFC 1035), a generated `.mobileconfig`, and a Shield screen
in the app. Nothing is taken from KSign, Feather or any other project. Only the idea (block Apple's check hosts by DNS) is shared.

## Where things live

| Piece | Path |
| --- | --- |
| DoH endpoint (Edge runtime) | `web/api/dns-query.ts` -> `/dns-query`, `/dns-query/updates` |
| Wire format, upstream forwarding, cache | `web/api/_lib/dns.ts`, `web/api/_lib/doh.ts` |
| Block lists and profile builder | `web/api/_lib/shield.ts` |
| Profile download | `web/api/shield.ts` -> `/shield.mobileconfig`, `/shield-updates.mobileconfig` |
| Web card | `web/public/index.html` (visible without the passcode) |
| In-app screen | `Assign/Views/Settings/Shield/ShieldView.swift` (Settings, Protection, Assign Shield) |
| Tests | `web/test/dns.test.ts` |

## What gets blocked, and why

A rule matches the name and everything under it.

**Assign Shield (block revokes), the default profile**

| Hosts | What they do |
| --- | --- |
| `ocsp.apple.com`, `ocsp2.apple.com`, `ocsp3.apple.com`, `ocsp4.apple.com`, `ocsp2-lb.apple.com`, `ocsp2.g.aaplimg.com`, `ocsp2-lb.apple.com.akadns.net` | OCSP: "is this certificate revoked?" |
| `valid.apple.com` | Apple's certificate validity service |
| `crl.apple.com`, `crl2.apple.com`, `crl3.apple.com`, `certs.apple.com` | Revocation lists and issuer certificates |
| `ppq.apple.com`, `ppq-ext.apple.com`, `use1-ppq-ext-prod.apple.com`, `usw2-ppq-ext-prod.apple.com`, `ppq-ext.v.aaplimg.com`, `ppq-st-ext.itunes.apple.com` | Provisioning Profile Qualification: where iOS asks whether an app's profile is still allowed. This is the check behind most "revoked" enterprise apps |

The list is the intersection of what the public anti-revoke lists agree on (the sideloading.net PPQ denylist, the AppTesters
NextDNS guide, the community "anti-cert" lists), trimmed to hosts whose only job is revocation or validity.

**Deliberately left alone**

- `gsa.apple.com`, `gsas.apple.com`, `idmsa.apple.com`, `appleid.apple.com`: Apple ID sign-in. Some public lists block `gsas`; that
  can break iCloud or sign-in, and revocation doesn't depend on it.
- `developerservices2.apple.com`, `developer.apple.com`: the Apple developer API that Assign Web and the app's Apple ID signing use.
- App Store and iTunes (`buy.`, `init.`, `apps.`), push (`api.push.apple.com`), activation (`albert.apple.com`), iCloud and Private Relay hosts.
- `appattest.apple.com` (App Attest, used by banking apps), `vpp.itunes.apple.com` (managed-app licences) and the DigiCert OCSP/CRL hosts:
  other lists block them, but they aren't how sideloaded apps get revoked, and blocking them can break unrelated apps. Add them yourself
  with the `SHIELD_EXTRA_BLOCK` environment variable if you want them.

The tests assert that none of the "left alone" names matches either profile.

**Shield + hold iOS updates** (second, clearly labelled profile): everything above plus `gdmf.apple.com`, `mesu.apple.com`,
`appldnld.apple.com`, `updates.cdn-apple.com` and `updates-http.cdn-apple.com`. Settings stops offering updates. `mesu` also serves some
asset catalogues, so a few on-demand extras (for example some dictionaries) may not download while it's on.

## How blocked names are answered

- `A` gets `0.0.0.0` and `AAAA` gets `::`, so a connection fails at once instead of waiting for a timeout. iOS treats a failed OCSP lookup as
  "couldn't check", which means "carry on".
- Every other type (HTTPS/SVCB, TXT ...) gets an empty NOERROR answer with an SOA record, so it is cached rather than retried.
- Set `SHIELD_BLOCK_MODE=nxdomain` to answer NXDOMAIN instead.
- TTL is 600 seconds.

Everything else is forwarded unchanged (ID zeroed for cacheability, ID restored in the reply) to Cloudflare
(`https://cloudflare-dns.com/dns-query`); if it hasn't answered in 400 ms, or has failed, Google (`https://dns.google/dns-query`) is asked as well and the first
valid answer wins. If both fail the client gets SERVFAIL rather than a hang. Answers are cached in memory per warm instance for their own TTL (at most one hour).

## Environment variables (all optional)

| Variable | Effect |
| --- | --- |
| `SHIELD_BASE_URL` | Base URL written into the profile's `ServerURL`. Use it to host the endpoint on a separate Vercel project. |
| `SHIELD_EXTRA_BLOCK` | Comma-separated extra hostnames to block (both profiles). |
| `SHIELD_ALLOW` | Comma-separated hostnames that must never be blocked. Wins over every block rule. |
| `SHIELD_BLOCK_MODE` | `null` (default) or `nxdomain`. |
| `SHIELD_UPSTREAMS` | Comma-separated DoH URLs, in order, replacing Cloudflare then Google. |

## Profiles

Both are `com.apple.dnsSettings.managed` payloads with `DNSProtocol` `HTTPS`. Identifiers and UUIDs are fixed, so reinstalling replaces rather than duplicates:

| Profile | Identifier | ServerURL |
| --- | --- | --- |
| Assign Shield (block revokes) | `com.geegeekoby.assign.shield` (payload `.dns`) | `<site>/dns-query` |
| Assign Shield + hold iOS updates | `com.geegeekoby.assign.shield.noupdates` (payload `.dns`) | `<site>/dns-query/updates` |

The profiles are unsigned, so iOS shows "Not Signed". They contain no certificates and no secrets. Remove them under Settings, General,
VPN & Device Management.

## Vercel Hobby limits

Hobby includes 1,000,000 function invocations, 1,000,000 CDN requests and 4 hours of Active CPU a month, and going over pauses the
project for 30 days. A DoH lookup is one invocation each. A busy iPhone typically makes a few thousand to around twenty thousand
uncached lookups a day, which is roughly 100,000 to 600,000 a month. Each one costs a couple of milliseconds of CPU and about 100 bytes, so CPU and bandwidth
aren't a concern. The invocation count is. If the phone is a heavy user the endpoint could use most of the allowance and, if it ran out, pause Assign Web as well.
If that looks likely, deploy this folder as its own Vercel project and set `SHIELD_BASE_URL` on signer-web to the new project's URL.

## Developer / enterprise certificates: "Unable to Verify App" (2.13.24)

Before an app signed with a developer or enterprise certificate runs for the first time, iOS has to verify the developer
online, and that check goes to `ppq.apple.com`. The full Shield blocks `ppq.apple.com`, so with it on the check fails:
"Unable to Verify App. An internet connection is required to verify trust of the developer", and the developer shows
"Not Verified" in Settings.

Other anti-revoke setups handle this with two profiles (a "pre-install" profile that leaves PPQ reachable and a
"post-install" profile that blocks it). Assign 2.13.24 adds the same thing: **Assign Shield (first launch)**, served by
Assign itself on 127.0.0.1 from Settings, Assign Shield. It points at the same `/dns-query`, but lists only the non-PPQ
revoke hosts in `SupplementalMatchDomains`, so OCSP, CRL, `valid.apple.com` and `certs.apple.com` still go through Shield
and stay blocked, while `ppq.apple.com` uses the normal DNS and the developer can be verified. Afterwards the user switches
DNS back to Assign Shield (block revokes), which blocks PPQ again. Its identifiers are `com.geegeekoby.assign.shield.verify`
(payload `.dns`), so it installs alongside the other Shield profiles instead of replacing them.

## One profile and the per-phone verification switch (2.13.25)

The recommended setup is **one** Shield profile. Assign 2.13.25 adds **Install Shield for this iPhone** (and a
hold-updates variant) in Settings, Assign Shield. It is the normal Shield profile, with the same name and identifiers,
so installing it replaces the shared Assign Shield (block revokes) instead of adding a second profile. The only
difference is the DNS address: `<site>/dns-query/p/<id>` (or `/dns-query/updates/p/<id>`), where `<id>` is a random
32-hex value Assign creates on that phone and keeps in its settings. The server uses that id to tell phones apart.
The profile is served by Assign on 127.0.0.1, so the id isn't put in a public download URL.

**Allow verification for 10 minutes** sends `POST /api/shield-phone` with the phone's id. The server writes
`shield-phones/<id>.json` (`{"until": ...}`) to the Vercel Blob store Assign Web already uses. While that time hasn't
passed, DoH requests that carry this id get normal answers for the PPQ hosts. Every other phone, and the shared
`/dns-query`, keeps PPQ blocked. OCSP, CRL, `valid.apple.com` and `certs.apple.com` stay blocked for the allowed phone too.
**Block again now** ends it early, and it ends by itself after 10 minutes. If storage can't be read, PPQ stays blocked.

PPQ answers on a phone URL use a 15 second TTL when blocked and at most 30 seconds when allowed, and are never CDN
cached, so turning the switch on or off takes effect within seconds rather than the usual 10 minute block TTL.

The id is a secret kept only in that phone's profile. Someone who copied the profile could allow PPQ for that one
phone during the window they set; they can't affect any other phone.

The two-profile method from 2.13.24 (Assign Shield (first launch) and Assign Shield (block revokes), the same idea as
Novoker's pre-install and post-install profiles) is still there under Other profiles for people who already use it.

## Automatic, short verification window (2.13.26)

The 10 minute manual window in 2.13.25 was longer than it needed to be. 2.13.26 makes the window automatic and short.

**When iOS verifies.** Apple's documentation says development and ad hoc apps from teams created after 6 June 2021
"check in with the PPQ service when the app is first launched", and that manually installed enterprise apps are verified
when the user trusts the developer in Settings, General, VPN & Device Management, which happens after the first launch
attempt (on iOS 18 that step can restart the iPhone). So verification normally happens after Assign reports "installed",
when the app is first opened or the developer is trusted, not when the install finishes. Blocking again the moment
Assign says "installed" would usually come before the check and cause "Unable to Verify App". KSign, ESign, Feather,
Scarlet, Novoker and the public anti-revoke guides all handle this the same manual way: a profile that leaves
`ppq.apple.com` reachable before installing and first launch, then switching to one that blocks it after the app has
opened. None of them can see that verification finished.

**What 2.13.26 does.**

- When an app signed with a developer or enterprise certificate is installed on this iPhone (Sign & Install, Install
  from the Library, or Install on this iPhone), and "Shield for this iPhone" has been downloaded, Assign sends
  `POST /api/shield-phone` with `action: "install"` just before the install starts, after packaging. The server opens
  this phone's window for at most **2 minutes**. Apple ID signing and installs never do this. If the phone never
  downloaded the per-phone profile, nothing is sent. The request waits at most 6 seconds and any failure is ignored,
  so a Shield problem never stops an install.
- The manual **Allow verification (up to 3 minutes)** button is still there for the first trust of a new certificate,
  which can take longer (opening the app, Settings, Verify App, possibly a restart). **Block again now** still ends it.
- The DoH endpoint records the first time it answers a real PPQ lookup (`NOERROR` from upstream, any record type) for a
  phone whose window is open, as `seen` in `shield-phones/<id>.json` (`{"until": ..., "seen": ...}`; 2.13.25 records
  without `seen` still work). The window then ends **45 seconds** after that lookup, so iOS can finish, including A and
  AAAA lookups and retries. Later lookups don't push the countdown back. The record is only written when that shortens
  the window and the window is still open, so a lookup can't lengthen an allow or undo Block again now. If the phone
  never asks, the window ends at its maximum. If the write fails, the window still ends at its maximum.
- Allowed PPQ answers now carry a TTL of at most 10 seconds (was 30), so the phone asks again soon after the window
  closes. Blocked PPQ answers keep 15 seconds.
- A new install window doesn't cut short or restart a window that is already open for longer, but it does open a fresh
  one if the current window is already counting down after a lookup.

**Unchanged protections.** OCSP, CRL, `valid.apple.com` and `certs.apple.com` stay blocked for the allowed phone. Other
phones and the shared `/dns-query` keep PPQ blocked. If storage can't be read, PPQ stays blocked. There is still one
profile, and PPQ Protection is still on automatically for developer-certificate signing.

**Limits.** The server sees the lookup, not whether iOS accepted the certificate, so the 45 seconds cover that gap. If
the first launch or Verify App happens more than 2 minutes after the install started, the automatic window has closed;
use the manual button and open the app again. The status reply adds `verified` (a lookup was seen in the open window),
`installSeconds` and `version: 2`.

## Finding the per-phone profile from any Assign copy (2.13.27)

**Problem.** PPQ Protection is on automatically for developer-certificate signing and adds a suffix to the bundle ID, so
a developer-certificate Assign is a separate app from the Apple ID Assign, with its own settings. The automatic window
in 2.13.26 only ran if *that* copy had downloaded "Shield for this iPhone" (`Assign.shieldPhoneProfileInstalled`), and it
always used that copy's own random id. If the profile had been downloaded from the other copy, the developer-certificate
Assign sent nothing, and every install after the first verification relied on PPQ staying blocked. The first app could
still work if it had been verified before, or if verification was allowed by hand from the copy that knew the profile.

**Change.** The Shield DNS server now answers one special name, `shield-phone-id.assign.invalid`:

- Through a per-phone URL (`/dns-query/p/<id>` or `/dns-query/updates/p/<id>`), an AAAA query gets that profile's id
  written as one IPv6 address, TTL 0. An A query gets an empty NOERROR.
- Through the shared `/dns-query`, the name is NXDOMAIN (SOA TTL 0).
- Nothing is forwarded upstream, nothing is stored, and no window is opened by the lookup.

Before a developer-certificate install, and when the Shield screen opens or its buttons are used, Assign looks this name
up through the iPhone's DNS, which goes through whichever Shield profile is selected. If it gets an id, that is the
profile the iPhone is using, and Assign opens the install window (or uses the manual buttons) for that id, whether or not
this copy downloaded the profile. The lookup waits at most 3 seconds (4 on the Shield screen). If it can't finish, Assign
uses the last id it found, or this copy's own id if this copy downloaded the profile. If no per-phone profile answers,
Assign falls back to its own id only if this copy downloaded the profile, and otherwise sends nothing.

The window lengths and the 45 second close after the first answered PPQ lookup are unchanged. OCSP, CRL,
`valid.apple.com` and `certs.apple.com` stay blocked, other phones and the shared endpoint stay blocked, and there is
still one profile. Not tested on a phone.
