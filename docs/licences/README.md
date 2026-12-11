# Third-party licences and credits

Signer as a whole is licensed under the GNU GPL v3 (see `/LICENSE`).

| Component | Licence | How it is used |
|---|---|---|
| [Feather](https://github.com/claration/feather) by Samara M | GPL-3.0 | Signer is a fork of Feather v2.10.1. |
| [Impactor](https://github.com/claration/impactor) (`plume_core`, `omnisette`) by Samara M and contributors | MIT (repo) / MPL-2.0 (crates) | Apple ID (GrandSlam SRP + 2FA), anisette v3 and developer-services request logic was ported to Swift in `Feather/AppleID/**`. Those files carry an MPL-2.0 notice (`MPL-2.0.txt`, `Impactor-MIT.txt`). MPL-2.0 is GPL-compatible (section 3.3). |
| [LiveContainer](https://github.com/LiveContainer/LiveContainer) by Duy Tran and contributors | AGPL-3.0 | Credited as the origin of the run-inside-the-host technique. Signer's host (`Feather/SignerHost/**`) is an independent implementation; no LiveContainer source is copied. `AGPL-3.0.txt` is kept for reference. |
| [SideStore](https://github.com/SideStore/SideStore) / [AltStore](https://github.com/altstoreio/AltStore) | AGPL-3.0 | Consulted for the overall flow only; no code copied. SideStore/AltSign (no licence file) was not used. |
| [zsign](https://github.com/zhlynn/zsign) via Zsign-Package | MIT | Code signing. |
| OpenSSL | Apache-2.0 | Used by zsign. |

The in-app **Settings → Acknowledgements** screen shows the same credits.
