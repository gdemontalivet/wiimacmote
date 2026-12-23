# Third-Party Notices

WiiMacMote incorporates or adapts code and protocol knowledge from the following open-source projects:

1. **nabekhan / YJSoft `wiimacmote` fork**
   - Objective-C `WMPairingBridge` / `WMDeviceRemovalBridge` pairing and removal reliability fixes for modern macOS (including Tahoe), full Wii Remote protocol and extension decoders (Nunchuk, Classic Controller, Balance Board, MotionPlus, Guitar, TaTaCon), and the Settings-style SwiftUI controller layout and vector artwork.

2. **WaveBird** (`https://github.com/murphyjt/wavebird`) — MIT License, Copyright (c) 2026 Joshua Murphy
   - Xbox Series X BLE HID report descriptor (`VID 0x045E / PID 0x0B13`), SDL GIP compatibility workaround, mode-scoped `gamecontrollerd` serial numbering insight, and macOS Developer ID + notarization workflow patterns.

3. **Dolphin Emulator / WiimotePair**
   - Wii Remote Bluetooth binary PIN exchange protocol and extension register initialization sequence.
