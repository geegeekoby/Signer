# Assign Web (owner-only)

A private page you open in Safari on your iPhone: register the phone's UDID, sign in with your Apple ID (password + 2FA),
upload an IPA, and install the signed app straight from Safari (`itms-services`).

```
iPhone Safari ──► Vercel (web/api/*)  ──► Apple GrandSlam + developer services (cert, device, App ID, profile)
      │                 │  workflow_dispatch(job_id, callback)  — no secrets in inputs
      │                 ▼
      │          GitHub Actions (.github/workflows/web-sign.yml, ubuntu + zsign)
      │                 │  GET /api/job (HMAC auth) → one-time spec;  PUT signed IPA → one-time Blob path
      ▼                 ▼
 itms-services://…manifest.plist  ◄── Vercel Blob (public, unguessable paths, deleted after ~1 h)
```

## Access control
* Production URL is public on the network but every API needs the owner cookie, obtained with `SIGNER_PASSCODE`
  (min 12 chars, 1.5 s delay on wrong guesses). Preview deployments are additionally behind Vercel Authentication.
* The UDID callback (posted by iOS, not Safari) is authorised by a signed token embedded in the profile URL (1 h).
* Runner endpoints (`/api/job`) are authorised by `HMAC-SHA256(SIGNER_RUNNER_SECRET, "job:"+id)`; a job spec can be fetched once.

## Credential handling
* The Apple ID password is sent from the page to `/api/apple` and used only in memory for the SRP exchange. It is never
  stored, logged, or passed to GitHub. The page keeps it in memory to resend with the 2FA code (Apple needs a fresh SRP login after 2FA).
* Between the password and the 2FA step only Apple's short-lived identity token is kept (encrypted, 10 min).
* Apple session tokens, the development private key/cert, the device UDID and anisette state are AES-256-GCM encrypted
  with a key derived from `SIGNER_SECRET` before they're written to Blob.
* GitHub only receives a job id and the callback URL. The key/cert/profile travel over HTTPS from Vercel to the runner,
  are masked/written with umask 077, and wiped at the end of the job. The job record drops them once signing finishes.
* `gsa.apple.com` uses Apple's private PKI; the code pins Apple Root CA (SHA-256 `B0B1730E…1001F024`) for those calls only.

## Environment variables (Vercel project `signer-web`, Production)
| Name | Set by | Purpose |
|---|---|---|
| `SIGNER_PASSCODE` | you | Owner passcode for the page |
| `GITHUB_DISPATCH_TOKEN` | you | Fine-grained PAT, repo `geegeekoby/Signer` only, **Actions: Read and write** |
| `SIGNER_SECRET` | generated | Encryption + cookie signing key |
| `SIGNER_RUNNER_SECRET` | generated | Same value as the GitHub Actions secret of the same name |
| `CRON_SECRET` | generated | Daily cleanup cron |
| `BLOB_READ_WRITE_TOKEN` | Vercel Blob store `signer-web-blob` | Storage |
| `GITHUB_REPO`, `GITHUB_REF_NAME` | generated | Where `web-sign.yml` lives (`main`) |
| `ANISETTE_URL` | optional | Defaults to https://ani.sidestore.io |

`workflow_dispatch` only works for workflows on the default branch, so signing starts working once this PR is merged.

## Notes / limits
* Cloud notifications replay one HTTPS read the app itself made (a check recipe) about once a minute, including while the app is swipe-killed. Instagram keeps its own checker. Apps that only use a long-lived websocket or MQTT connection and never make an HTTP poll (Messenger, WhatsApp, Discord style) cannot be checked reliably while closed; Assign Web marks those as unsupported. A Beeper or Matrix homeserver checker is not part of this.
* Bundle IDs get `.<TEAMID>` appended; PlugIns/Extensions/Watch apps are stripped (each would need its own App ID).
* Free Apple IDs: apps last 7 days, 10 App IDs per 7 days, 3 sideloaded apps at a time.
* Assign revokes only development certs it created (machine name starting "Assign") when Apple's cert limit is hit.

Protocol code in `api/_lib/{gsa,anisette,dev}.ts` is ported from Impactor (MPL-2.0) and is also available under MPL-2.0.

## Assign Shield (DNS profile)

`/dns-query` is an RFC 8484 DNS-over-HTTPS endpoint that blocks Apple's certificate-revocation hosts and forwards everything else
(Cloudflare, then Google). `/shield.mobileconfig` and `/shield-updates.mobileconfig` are the iPhone profiles. All four are public.
The block list, reasoning, environment variables and Hobby-plan usage notes are in `docs/ASSIGN_SHIELD.md`.
