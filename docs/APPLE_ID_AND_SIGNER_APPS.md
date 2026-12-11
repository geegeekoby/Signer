# Apple ID signing and Signer Apps

## Apple ID signing
Settings → Apple ID: sign in with a free or paid Apple ID. 2FA (trusted-device code or SMS) is handled in-app.
Then in the Library, long-press an app → **Sign & Install with Apple ID**. Signer will:

1. Get anisette headers from the configured server (default `https://ani.sidestore.io`, v3 provisioning with v1 fallback).
2. Sign in to GrandSlam with SRP-6a (s2k / s2k_fo), handle 2FA, fetch the `com.apple.gs.xcode.auth` app token.
3. Use developer services (`developerservices2.apple.com/services/QH65B2`): pick the first team, register this device's UDID,
   reuse Signer's development certificate (private key in the Keychain) or create one from a new CSR
   (only certificates whose machine name starts with "Signer" are ever revoked automatically), create an App ID
   (`<original bundle id>.<TEAMID>`) and download its provisioning profile.
4. Save the key + profile as a normal certificate entry ("Apple ID • <bundle id>") and sign with the existing zsign pipeline,
   then install with the current installation method (server or IDevice). Free teams: app extensions are removed.

All secrets (password, tokens, anisette identity, private keys) are stored only in the Keychain and never logged.

### UDID
Resolved in this order: manual entry (Settings → Apple ID) → `Documents/pairingFile.plist` (the pairing file Signer already uses for
IDevice installs; its `UDID` key) → MobileGestalt `UniqueDeviceID` (only works in the jailbreak .deb build, which carries the entitlement).

## Signer Apps (run inside Signer)
Library → long-press → **Run in Signer**. Signer copies the app to `Documents/Signer Apps`, removes extensions, turns the
executable into a loadable image, signs it with a profile for Signer's own App ID (same team as the running Signer), then
restarts into it. Only Signer counts toward the free account's 3-app / 10-App-ID limits.
Requirement: Signer itself must be installed signed by the same Apple ID team (e.g. the IPA sideloaded with that Apple ID).
Limitations: no extensions, push, iCloud or app groups; the app shares Signer's Keychain group; CFBundle-level APIs still see Signer.
