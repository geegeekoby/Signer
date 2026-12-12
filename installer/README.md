# Assign Installer

A small Windows/macOS program that puts **Assign** on an iPhone over USB using your own Apple ID, then leaves a pairing file inside Assign so the app can refresh itself on the phone afterwards (over its loopback VPN) without a computer.

## What it does
1. Finds the iPhone over USB (Windows needs Apple's driver: the **Apple Devices** app from the Microsoft Store, or iTunes).
2. Pairs ("Trust This Computer").
3. Signs in to your Apple ID (2FA supported; anisette from a public anisette v3 server).
4. Registers the iPhone, an App ID and a development profile on your team.
5. Signs the latest Assign IPA (downloaded from this repo's `installer` release, or `--ipa <file>`).
6. Installs it.
7. Writes the pairing record to `Documents/pairingFile.plist` in Assign's container (the path Assign's on-device install reads).

Your password goes only to Apple and is never printed or logged. The signing certificate and key are cached in `%LOCALAPPDATA%\AssignInstaller` so re-runs reuse them.

## Expiry
With a **free** Apple ID, Apple's profile lasts **7 days**, whatever tool installs it. Assign refreshes itself before then using the pairing file. A paid Apple Developer account gives 1-year profiles.

## Options
`AssignInstaller [--ipa <path or URL>] [--apple-id <email>] [--bundle-id <id>] [--no-pairing-file]`

## Credits
Built on [isideload](https://github.com/nab138/isideload) (MIT, nab138) and [idevice](https://github.com/jkcoxson/idevice) (MIT, jkcoxson). isideload used [Impactor](https://github.com/claration/Impactor) (MIT/MPL-2.0) as a reference. No AltStore, SideStore, AltServer, AltSign, minimuxer, em_proxy or LiveContainer code is used. Assign Installer is GPL-3.0 like the rest of the repo.
