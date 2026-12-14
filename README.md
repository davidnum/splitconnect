<p align="center">
  <img src="docs/icon.png" width="128" alt="SplitConnect icon">
</p>

<h1 align="center">SplitConnect</h1>

<p align="center">
  A native OpenConnect VPN client for the macOS menu bar — with split tunneling you control.
</p>

<p align="center">
  <img src="docs/screenshots/main.png" width="760" alt="SplitConnect main window">
</p>

SplitConnect connects to Cisco AnyConnect / ocserv, GlobalProtect, Juniper, Pulse, F5, Fortinet and Array gateways through libopenconnect, keeps secrets in the Keychain, and lets you send chosen networks **around** the tunnel — for example everything behind Cloudflare — even when the server pushes routes for them.

## Features

- **Bypass networks.** Routes pushed by the server that fall entirely inside the selected networks are not added to the tunnel, so traffic to them goes the usual way. Networks are organised in groups:
  - built-in groups — Cloudflare, Google Cloud, Hetzner, Selectel, Yandex Cloud;
  - your own groups (Settings → Networks), shared between profiles;
  - extra networks for a single profile.

  Every group is off by default; turn on what you need per profile.
- **Bypass domains.** Groups and profiles also accept domain names such as `chatgpt.com`. After connecting, SplitConnect resolves them. Addresses that the tunnel does not cover are left alone and keep their usual path. For addresses inside the tunnel, the helper adds host routes via the most specific route that does not go through the tunnel, so another VPN running alongside (one that splits the internet into `0/1`-style chunks instead of changing the default route) keeps carrying that traffic. Addresses are re-checked every 5 minutes and after wake; all host routes are removed on disconnect.
- **Routes window.** See every route of the connection — through the tunnel or around it, and why (server, group, extra network, local network, domain) — with search, filter, copy and export. “Check address” tells whether an IP or a domain currently goes through the tunnel.
- **Standalone.** libopenconnect, GnuTLS, nettle, GMP, libtasn1 and stoken are linked statically. Nothing from Homebrew is needed to run the app. Server certificates are checked against the macOS Keychain trust store.
- **Profiles** with the same options as openconnect-gui: gateway, protocol, user, group, CA certificate, pinned server certificate, one-time passwords (TOTP / HOTP / RSA SecurID), client certificate and key, reconnect timeout, DTLS, system proxy, reported OS.
- **Keychain.** Passwords, OTP secrets and the secret part of a gateway URL (`?…`, e.g. ocserv camouflage) are stored in the Keychain, never in plain text.
- **Full sign-in forms** from libopenconnect: groups, extra fields, retries.
- **Certificate handling:** system validation by default; on failure — “Trust Once” / “Trust and Remember”, then fingerprint pinning.
- **Menu bar** quick connect, connection details (IP, DNS, split DNS, ciphers, traffic, uptime), searchable log with export, notifications.
- **Auto-connect** on launch, auto-reconnect after a dropped connection or sleep.
- **Automation:** `splitconnect://connect/<profile>`, `splitconnect://toggle/<profile>`, `splitconnect://disconnect`, or `-s <profile>` on the command line.
- **English and Russian** interface; switch in Settings → General → Language.

<p align="center">
  <img src="docs/screenshots/profile-editor.png" width="49%" alt="Bypass networks in the profile editor">
  <img src="docs/screenshots/settings-networks.png" width="40%" alt="Network groups in Settings">
</p>

## Install

Requires a Mac with Apple Silicon and macOS 15 or later.

1. Download `SplitConnect-<version>.zip` from [Releases](https://github.com/davidnum/splitconnect/releases) and move **SplitConnect.app** to Applications.
2. The app is not notarized, so remove the quarantine flag once:

   ```bash
   xattr -dr com.apple.quarantine /Applications/SplitConnect.app
   ```

   or open it, then allow it in System Settings → Privacy & Security → Open Anyway.
3. Create a profile and connect. On the first connection SplitConnect asks for an administrator password to install its helper.

To uninstall: Settings → Helper → Uninstall, then move the app to the Trash.

## Build from source

```bash
brew install xcodegen pkgconf autoconf automake libtool
```

Build OpenConnect and its dependencies once (static, macOS 15 deployment target, into `build/deps`). Sources are downloaded from the upstream sites and verified with SHA-256:

```bash
Scripts/build-openconnect.sh
```

Generate the Xcode project and build:

```bash
xcodegen generate
```

```bash
xcodebuild -project SplitConnect.xcodeproj -scheme SplitConnect -configuration Debug -derivedDataPath build/DerivedData build
```

Run the tests:

```bash
xcodebuild -project SplitConnect.xcodeproj -scheme SplitConnectTests -derivedDataPath build/DerivedData test
```

Build Release and install into Applications (a running SplitConnect is closed, the VPN disconnects):

```bash
Scripts/install-app.sh
```

Package a zip for other Macs (`build/SplitConnect-<version>.zip` with the app and `INSTALL.txt`):

```bash
Scripts/package-app.sh
```

Other scripts:

- `python3 Scripts/update-route-presets.py` — refresh the built-in hosting groups (Google Cloud from its official `cloud.json`, the others from RIPEstat announced prefixes).
- `swift Scripts/render-app-icon.swift Resources/AppIcon.icon Resources/Assets.xcassets/AppIcon.appiconset` — regenerate the Icon Composer icon and the legacy icon set.

## How it works

```
SplitConnect.app (user)                      SplitConnectHelper (root, launchd)
  profiles, Keychain, UI                       libopenconnect: CSTP/DTLS, utun, vpnc-script
  sign-in via libopenconnect ── cookie (XPC) ─► tunnel, status, statistics, log
```

- The password never leaves the app process: the helper receives only the session cookie, the connect URL and the server certificate fingerprint.
- The helper accepts XPC connections only from the app whose code signature was recorded at install time, and builds the openconnect parameters itself — no arbitrary flags or scripts can be passed.
- `vpnc-script` runs from `/Library/PrivilegedHelperTools/io.github.davidnum.splitconnect.helper` (owned by root), with the `networksetup` calls that rewrote the primary service's DNS removed.
- The script is invoked as `SplitConnectHelper --vpnc-script [--exclude <networks>]`. Before handing over to `vpnc-script`, the helper drops split-include routes that lie entirely inside the Mac's local networks or inside the profile's bypass networks. If that would drop every route, nothing is dropped, so the tunnel never silently turns into a full tunnel.

## Signing

The project is signed ad hoc (no Apple Developer team). After every rebuild the signature changes, so SplitConnect asks to reinstall the helper and macOS asks for Keychain access again. To avoid that, create a self-signed code-signing certificate in Keychain Access → Certificate Assistant and put its name into `CODE_SIGN_IDENTITY` in `project.yml`.

## Limitations

- SAML / SSO sign-in is not supported yet.
- A client key with a passphrase works for sign-in but not for the tunnel.
- Bypass networks and domains are IPv4 only.
- Domains are matched by name only: wildcards like `*.example.com` are not supported. A browser with its own DNS (DNS over HTTPS) may get different addresses than the system resolver; turn it off if some requests still go through the tunnel.

## Troubleshooting

App log: `~/Library/Logs/SplitConnect`. Helper log: `/Library/Logs/SplitConnectHelper.log`.

## License

SplitConnect is released under the [MIT License](LICENSE).

Release builds statically link [OpenConnect](https://www.infradead.org/openconnect/) (LGPL-2.1), [GnuTLS](https://gnutls.org) (LGPL-2.1+), [nettle](https://www.lysator.liu.se/~nisse/nettle/) and [GMP](https://gmplib.org) (LGPL-3.0+ / GPL-2.0+), [libtasn1](https://www.gnu.org/software/libtasn1/) (LGPL-2.1+), [stoken](https://github.com/stoken-dev/stoken) (LGPL-2.1+) and [LibTomCrypt / LibTomMath](https://www.libtom.net) (public domain). `Scripts/build-openconnect.sh` rebuilds them from source, so you can relink the app against modified versions. `Resources/vpnc-script` comes from [vpnc-scripts](https://gitlab.com/openconnect/vpnc-scripts) and is licensed under GPL-2.0-or-later.
