# Signer

An on-device IPA signer for iOS, packaged as both a sideloadable IPA and a rootless jailbreak `.deb`.

## Credits and license

Signer is a fork of **[Feather](https://github.com/khcrysalis/Feather)** by **khcrysalis (claration)** and its contributors,
based on Feather v2.10.1. All signing, injection and install code comes from Feather and its submodules
([Zsign-Package](https://github.com/khcrysalis/Zsign-Package), [IDeviceKit](https://github.com/khcrysalis/IDeviceKit)).

Like Feather, Signer is licensed under the **GNU General Public License v3.0**; see [LICENSE](LICENSE).

Changes from upstream so far:
- Display name `Signer`, bundle identifier `com.geegeekoby.signer`
- New CI workflow (`.github/workflows/build.yml`) that builds an unsigned `Signer.ipa` plus a rootless `.deb`
- Upstream release/repo-update/issue workflows removed

You need your own signing certificate (`.p12` + `.mobileprovision`) to sign apps with Signer.

## Build

CI runs on every push to `main`, on `v*` tags (which also publish a GitHub Release), and manually.
Locally on macOS:

```sh
git submodule update --init --recursive
make iphoneos
scripts/package.sh 0.0.0-dev   # needs dpkg (brew install dpkg)
```

Outputs land in `packages/`:
- `Signer.ipa`: `Payload/Signer.app`, ad-hoc signed; sign it with your own certificate to sideload.
- `com.geegeekoby.signer_<version>_iphoneos-arm64.deb`: installs to `/var/jb/Applications/Signer.app`;
  postinst re-signs with `ldid` (if present) and runs `uicache -p`; prerm runs `uicache -u`.
