# Third-party licences and credits

Assign as a whole is licensed under the GNU GPL v3 (see `/LICENSE`).

| Component | Licence | How it is used |
|---|---|---|
| [Feather](https://github.com/claration/feather) by Samara M | GPL-3.0 | Assign is a fork of Feather v2.10.1. |
| [Impactor](https://github.com/claration/impactor) (`plume_core`, `omnisette`) by Samara M and contributors | MIT (repo) / MPL-2.0 (crates) | Apple ID (GrandSlam SRP + 2FA), anisette v3 and developer-services request logic was ported to Swift in `Feather/AppleID/**`. Those files carry an MPL-2.0 notice (`MPL-2.0.txt`, `Impactor-MIT.txt`). MPL-2.0 is GPL-compatible (section 3.3). |
| [LiveContainer](https://github.com/LiveContainer/LiveContainer) by Duy Tran and contributors | AGPL-3.0 | Credited as the origin of the run-inside-the-host technique. Assign's host (`Assign/AssignHost/**`) is an independent implementation; no LiveContainer source is copied. `AGPL-3.0.txt` is kept for reference. |
| [SideStore](https://github.com/SideStore/SideStore) / [AltStore](https://github.com/altstoreio/AltStore) | AGPL-3.0 | Consulted for the overall flow only; no code copied. SideStore/AltSign (no licence file) was not used. |
| [zsign](https://github.com/zhlynn/zsign) via Zsign-Package | MIT | Code signing. |
| OpenSSL | Apache-2.0 | Used by zsign. |
| [idevice](https://github.com/jkcoxson/idevice) by Jackson Coxson and contributors | MIT | On-device install: device-initiated pairing (pairable host), RemotePairing tunnel, lockdown, AFC and installation_proxy. Built from source for `aarch64-apple-ios` in CI by `scripts/build-idevice.sh` (pinned commit). `idevice-MIT.txt`. |
| [IDeviceKit](https://github.com/khcrysalis/IDeviceKit) by Samara M | MIT | Swift wrapper around idevice, vendored in `IDeviceKitten/` and extended (self-pairing host, loopback VPN check, installd error messages). `IDeviceKit-MIT.txt`. |
| [RustCrypto](https://github.com/RustCrypto) `chacha20poly1305`, `blake2`, `hmac`; [x25519-dalek](https://github.com/dalek-cryptography/curve25519-dalek) | MIT / Apache-2.0; BSD-3-Clause | Crypto for Assign's own WireGuard loopback responder (`native/assign-wg`), linked into the idevice static library. |
| [boringtun](https://github.com/cloudflare/boringtun) by Cloudflare | BSD-3-Clause | Test-only: plays the WireGuard app in `native/assign-wg/tests/interop.rs`. Not shipped in the app. `boringtun-BSD-3.txt`. |
| [isideload](https://github.com/nab138/isideload) by Nicholas Sharp (nab138) | MIT | Assign Installer (`installer/`, Windows/macOS): Apple ID sign-in, anisette, developer services, signing and install. Used as a crates.io dependency. |
| [Impactor](https://github.com/claration/Impactor) | MIT / MPL-2.0 | Also the reference isideload used for its certificate/p12 handling (credited above for the Swift port). |
| idevice (again) | MIT | Assign Installer uses it directly for usbmuxd, pairing, house_arrest/AFC (writing `pairingFile.plist` into Assign). |
| StikDebug, atelier-install, TreeNB | — | Consulted for the on-device self-pairing + loopback VPN approach only; no code copied. minimuxer, em_proxy, AltStore, SideStore and LiveContainer code (AGPL) is **not** used. |

The in-app **Settings → Acknowledgements** screen shows the same credits.
