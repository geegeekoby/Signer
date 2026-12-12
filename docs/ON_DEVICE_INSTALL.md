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

## Automatic refresh
- **When Assign opens or returns to the front** (Settings > On-device install > Automatic refresh, on by default): if the
  loopback VPN and pairing are ready and you're signed in to your Apple ID, every tracked app whose profile expires within
  2 days is refreshed without asking. Assign itself goes last (its expiry is read from its own embedded profile). A small
  banner shows progress. Each app is tried at most once per 12 hours. If the VPN isn't up yet, Assign waits up to 20 seconds.
- **Sign-in needed:** unattended runs never wait for a 2FA code. If Apple asks for one, Assign posts a notification instead.
- **Background:** a best-effort BGAppRefreshTask (`com.geegeekoby.assign.autoRefresh`) refreshes if the VPN happens to be on,
  otherwise it posts a reminder. iOS decides if and when it runs, so don't rely on it.
- **URL:** `assign://refresh` refreshes everything that is due; `assign://refresh?all=1` refreshes every tracked app;
  add `close=1` (for example `assign://refresh?close=1`) to hand the screen back to Shortcuts afterwards (iOS has no "close app" call).
  It waits up to 45 seconds for the VPN and shows "Done" in the banner when finished.

## Shortcuts automation (turn the VPN on for you)
Assign can't switch another app's VPN on, but Shortcuts can. The same guide is in Settings > On-device install > Automatic refresh.
1. Shortcuts > Automation > New Automation > **Time of Day**. Pick a time you're usually awake and unlocked, **Repeat: Daily**
   (Shortcuts offers Daily, Weekly and Monthly, not "every 5 days"; Assign only does work when something has under 2 days left),
   then **Run Immediately**.
2. **Set VPN** > Connect > LocalDevVPN.
3. **Open URLs** > `assign://refresh` (the app has a copy button).
4. **Wait** 60 seconds.
5. **Set VPN** > Disconnect > LocalDevVPN.
6. Turn off Notify When Run.

Simpler alternative: automation **App > Assign > Is Opened** with only *Set VPN > Connect > LocalDevVPN*, Run Immediately.
Assign waits up to 20 seconds for the VPN and refreshes on its own.

Not verified on a device: that LocalDevVPN appears in Shortcuts' Set VPN list (other sideloaders report it does), that the
shortcut keeps running its Wait and Disconnect steps while Assign is in front, and that an automation can open Assign while
the iPhone is locked (it generally can't).
