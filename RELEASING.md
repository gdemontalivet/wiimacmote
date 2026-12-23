# Building & Releasing WiiMacMote

## Running Core Tests

```bash
bash Scripts/test-core.sh
```

## Local Development in Xcode

Open `wiimacmote.xcodeproj` in Xcode and build the `wiimacmote` scheme.

Publishing the system-wide virtual HID controller requires Apple's restricted `com.apple.developer.hid.virtual.device` capability enabled on the App ID (`co.moonreef.wiimacmote`) and included in the signing provisioning profile.

## Automated Signed & Notarized GitHub Releases

The workflow at `.github/workflows/release.yml` builds a universal (`arm64` + `x86_64`) app, signs it with a **Developer ID Application** certificate and **HID Virtual Device** provisioning profile, notarizes and staples both the `.app` and `.dmg`, and publishes a GitHub Release on `v*` tags (or manual Workflow Dispatch).

### Required Repository Secrets

Configure these under **Settings > Secrets and variables > Actions > Repository secrets**:

| Secret | Description |
|---|---|
| `APPLE_CERTIFICATE_P12_BASE64` | Base64-encoded Developer ID Application `.p12` (cert + private key) |
| `APPLE_CERTIFICATE_PASSWORD` | Password used when exporting the `.p12` |
| `APPLE_PROVISIONING_PROFILE_BASE64` | Base64-encoded Developer ID macOS provisioning profile for `co.moonreef.wiimacmote` with `com.apple.developer.hid.virtual.device` enabled |
| `APPLE_TEAM_ID` | 10-character Apple Developer Team ID |
| `APPLE_ID` | Apple ID email for notarization |
| `APPLE_APP_SPECIFIC_PASSWORD` | App-specific password generated at [account.apple.com](https://account.apple.com) |

### Creating a Release

```bash
git tag v2.0.0
git push origin v2.0.0
```
