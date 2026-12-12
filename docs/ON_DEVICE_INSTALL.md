# Install on this iPhone (on-device install)

Installing a free-Apple-ID-signed app from a web page (`itms-services`) is refused by some iPhones
(seen on an iPhone 15 on the iOS 27.3 developer beta: "Unable to Install"). Assign can instead install the
way a computer does: over a loopback VPN to the iPhone's own lockdown / RemotePairing services, uploading the
IPA to `PublicStaging` with AFC and calling `installation_proxy` with `PackageType = Developer`.

## Setup (Settings → On-device install)
1. **Developer Mode**: Settings › Privacy & Security › Developer Mode › On, restart, confirm.
2. **Pair**
   - iOS 27 and later: tap **Pair** in Assign. Assign publishes `_remotepairing-pairable-host._tcp` over Bonjour.
     In Settings › Privacy & Security › Developer Mode tap **Pair with…**, choose *Assign on <iPhone>*, and type the
     6-digit code Assign shows. The RemotePairing record is saved to `Documents/rpPairingFile.plist`.
   - Older iOS (or as a fallback): **Import pairing file** made on a computer by jitterbugpair, idevice_pair or iloader
     (`.plist` / `.mobiledevicepairing`). Saved to `Documents/pairingFile.plist`.
3. **Loopback VPN**: switch on LocalDevVPN, StosVPN, or WireGuard with the 10.7.0.0 → 10.7.0.1 loopback config.
   Assign checks for a `utun` interface with a 10.7.0.x address and for lockdownd answering on 10.7.0.1:62078.

A free Apple ID can't have the Network Extension (packet tunnel) entitlement (it isn't offered to Personal Teams),
so Assign can't ship its own VPN; it relies on one of the apps above.

## Transports
- RemotePairing record present → RSD tunnel (`tunnel_create_rppairing` to 10.7.0.1, port 49152 then any
  `_remotepairing._tcp` port found via Bonjour), then AFC and installation_proxy over RSD.
- Classic pairing file → lockdown over TCP to 10.7.0.1:62078, then AFC and installation_proxy.

## Install and refresh
- Library → long-press → **Sign & install on this iPhone** (signs with your Apple ID, then installs) or, for signed apps,
  **Install on this iPhone**. The Apple ID sign sheet has the same button.
- Errors show the installd error name (for example `ApplicationVerificationFailed`, `0xe8008015`) with advice and the raw message.
- Apps installed with *Sign & install on this iPhone* are listed under **Refresh every 7 days**; a reminder fires a day
  before expiry. **Refresh Assign itself** packs the running Assign.app, re-signs it with the same bundle ID and installs over it.

## Building
`scripts/build-idevice.sh` builds idevice (MIT) at a pinned commit for `aarch64-apple-ios` into
`IDeviceKitten/IDevice.xcframework` (CI caches it). Run it before `make iphoneos`.
