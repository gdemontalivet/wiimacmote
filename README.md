# WiiMacMote

Use your **Nintendo Wii Remotes** (and third-party clones) as **native macOS Game Controllers** — with or without a **Nunchuk** or **Classic Controller**, for up to **4 players at once**.

WiiMacMote pairs your Wii Remotes over Bluetooth and exposes each one as a standard macOS Game Controller, so it works out of the box in **System Settings > Game Controllers**, native Mac games, Apple Arcade, Steam, web browsers, RetroArch, OpenEmu, and Dolphin — including **game rumble**.

## Download & Install

1. **[Download the latest `WiiMacMote.dmg`](https://github.com/gdemontalivet/wiimacmote/releases/latest)** (Universal app for Apple Silicon and Intel Macs, macOS 14+).
2. Open the `.dmg` and drag **WiiMacMote** into your **Applications** folder.
3. Open **WiiMacMote** from **Applications** — releases are Apple Developer ID signed and notarized, so it opens directly with no Gatekeeper workaround.

## Quick Start

1. **Grant macOS permissions when prompted:**
   - **Bluetooth** (to discover and pair your Wii Remotes)
   - **Accessibility** (required by macOS to publish a virtual game controller; reopen WiiMacMote once enabled)
2. **Connect your Wii Remote(s):**
   - Make sure **Scan** is active in WiiMacMote.
   - For a **new** Wii Remote, press the red **SYNC** button behind the battery cover.
   - For an **already paired** Wii Remote, press any face button (like **1** or **2**).
   - Repeat for up to **4 controllers (P1–P4)** — each remote lights up its player LED automatically.
3. **Play!** Your Mac will recognize each connected remote as a standard game controller.

## Controller Layouts

### Standalone Wii Remote (no extension)
- **Sideways (default, classic NES hold):**
  - D-Pad rotated 90° (mirrored to Left Stick as well so menus work effortlessly)
  - `2` → **A** · `1` → **B** · `A` → **X** · `B` → **Y** · `+` → **Menu/Start** · `−` → **View/Select** · `Home` → **Guide**
- **Upright:** Switch any player card between **Sideways** and **Upright** at any time.

### Wii Remote + Nunchuk (automatic hot-plug)
Plug a Nunchuk in at any time (even mid-game) and WiiMacMote switches automatically:
- **Nunchuk Stick** → Left Analog Stick
- **Wiimote D-Pad (upright)** → D-Pad
- `A` → **A** · `B` → **B** · `1` → **X** · `2` → **Y**
- `C` → **LB** · `Z` → **LT**
- `+` → **Menu/Start** · `−` → **View/Select** · `Home` → **Guide**

Unplugging the Nunchuk switches straight back to standalone mode.

### Classic Controller / Classic Controller Pro (automatic hot-plug)
Dual analog sticks, triggers (`ZL`/`ZR` + analog `L`/`R`), D-Pad, `A/B/X/Y`, `+`, `−`, and `Home` map automatically.

### Third-Party / Non-Nintendo Wii Remotes
- Many third-party Wii Remotes are detected and paired automatically.
- If a third-party remote uses an unusual Bluetooth name, open the **Bluetooth & 3rd-Party** tab while scanning, press **SYNC** on the remote, and click **Pair as Wiimote** next to it. WiiMacMote automatically tries standard SYNC, 1+2, and `0000` PIN fallbacks.

## Troubleshooting

- **Game doesn't see the controller?** Check the **Controllers** tab and confirm **macOS Game Controller (Xbox)** is selected (or try **Generic HID Gamepad** for older HID-only apps). You can also use **Start Test Controller** to verify macOS sees the virtual controller in **System Settings > Game Controllers**.
- **Pairing fails repeatedly?** Replace low batteries, make sure you press the red **SYNC** button (not just `1+2`), or try **Forget** on an old pairing in Saved Controllers and pair fresh.

## Building & Contributing

Interested in building from source or packaging signed releases? See [RELEASING.md](RELEASING.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
