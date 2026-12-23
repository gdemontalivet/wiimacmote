# WiiMacMote

Connect up to **4 Nintendo or third-party Wii Remotes** (with or without **Nunchuk** or **Classic Controller**) to macOS and expose each one as a native macOS Game Controller.

## Features

- **Native macOS Game Controller (`GCController`) + SDL/Steam/Browser support:** Publishes a virtual HID controller using Apple's `com.apple.developer.hid.virtual.device` entitlement so it appears in **System Settings > Game Controllers**, native Mac games, Apple Arcade, Steam, browsers, RetroArch, OpenEmu, and Dolphin — with bidirectional game rumble!
- **Works with and without Nunchuk (hot-plug):**
  - **Standalone (no Nunchuk):** Sideways (NES-style, default) or Upright layout, with optional D-pad → Left Stick mirroring.
  - **Nunchuk attached:** Automatically switches to Nunchuk Analog Stick → Left Stick, Upright Wiimote D-pad → D-pad, `A → A`, `B → B`, `1 → X`, `2 → Y`, `C → LB`, `Z → LT`, `+ → Menu`, `− → View`, `Home → Guide`. Unplugging the Nunchuk seamlessly switches back.
  - **Classic Controller / Classic Controller Pro:** Automatically maps dual analog sticks, triggers, D-pad, and all face/shoulder buttons.
- **Multi-player (up to 4 simultaneous controllers, P1–P4):** Scanning continues automatically until 4 controllers are connected; each player gets its own LED indicator, virtual controller, layout, and rumble channel.
- **Third-party / non-Nintendo Wii Remote support:**
  - Auto-detects common third-party Wii Remote clone names.
  - Includes a **Nearby Bluetooth Devices** picker in the **Bluetooth & 3rd-Party** tab so you can trust & pair *any* clone regardless of its Bluetooth name or VID/PID.
  - **Automatic PIN fallback:** tries the standard SYNC PIN (reversed Mac MAC), then reversed remote MAC (1+2 / clones), then `0000` (legacy clones).
- **Modern macOS pairing fixes:** Incorporates the Objective-C runtime-checked `WMPairingBridge` and `WMDeviceRemovalBridge` fixes from the community fork for reliable pairing and unpairing on macOS Sequoia / Tahoe.

## Installation

1. **Download the latest release** from [GitHub Releases](https://github.com/gdemontalivet/wiimacmote/releases/latest) (`WiiMacMote-*.dmg`).
2. Open the `.dmg` and drag **WiiMacMote** into `/Applications`.
3. Open **WiiMacMote** from `/Applications` — releases are Developer ID signed and notarized by Apple, so it opens directly without any Gatekeeper bypass.

## Permissions Required

1. **Bluetooth:** Grant access in **System Settings > Privacy & Security > Bluetooth**.
2. **Accessibility / Input Monitoring (for Virtual Gamepad):** When publishing the virtual controller for the first time, macOS will prompt you to approve **WiiMacMote** in **System Settings > Privacy & Security > Accessibility** (reopen the app once enabled).

## Local Development & Testing

```bash
# Run core protocol, extension, mapper, and third-party matching tests
bash Scripts/test-core.sh
```

Build and run `wiimacmote.xcodeproj` in Xcode signed with a provisioning profile for `co.moonreef.wiimacmote` that has the **HID Virtual Device** (`com.apple.developer.hid.virtual.device`) capability enabled.

Use **Start Test Controller** in the app's **Controllers** tab to verify macOS Game Controller recognition even without a physical Wii Remote on hand.

## Automated Signed & Notarized GitHub Releases

The workflow at `.github/workflows/release.yml` automatically builds a universal (`arm64` + `x86_64`) app, signs it with your **Developer ID Application** certificate and **HID Virtual Device** provisioning profile, notarizes and staples both the `.app` and `.dmg`, and publishes a GitHub Release when you push a `v*` tag (or trigger it manually via **Actions > Release > Run workflow**).

### One-time GitHub Secrets setup

In your GitHub repository (**Settings > Secrets and variables > Actions**), add these 6 secrets:

| Secret | How to obtain |
|---|---|
| `APPLE_CERTIFICATE_P12_BASE64` | Export your **Developer ID Application** cert + private key from Keychain Access as `.p12`, then run `base64 -i cert.p12 \| pbcopy` |
| `APPLE_CERTIFICATE_PASSWORD` | The password you chose when exporting `cert.p12` |
| `APPLE_PROVISIONING_PROFILE_BASE64` | In Apple Developer Portal, create a **Developer ID** provisioning profile for `co.moonreef.wiimacmote` (with **HID Virtual Device** enabled), download it, and run `base64 -i profile.provisionprofile \| pbcopy` |
| `APPLE_TEAM_ID` | Your 10-character Apple Team ID (`5683LA3D9H`) |
| `APPLE_ID` | Your Apple Developer account email |
| `APPLE_APP_SPECIFIC_PASSWORD` | Generate an app-specific password at [account.apple.com](https://account.apple.com) |

### Creating a release

```bash
git tag v2.0.0
git push origin v2.0.0
```
