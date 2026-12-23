//
//  VirtualGamepad.swift
//  wiimacmote
//
//  Publishes a system-wide virtual HID game controller via IOHIDUserDevice
//  using the com.apple.developer.hid.virtual.device entitlement.
//
//  Supports two output profiles:
//    1. macOS Native Game Controller (Xbox Wireless Controller BLE profile,
//       VID 0x045E / PID 0x0B13) — recognized natively by Apple's GCController,
//       System Settings > Game Controllers, Apple Arcade, Steam, browsers, and SDL.
//       Xbox Series X BLE HID descriptor and GIP compatibility notes adapted from
//       WaveBird (MIT License, Copyright (c) 2026 Joshua Murphy).
//    2. Generic HID Gamepad — standards-based HID gamepad without Pointer usage
//       (so pointer utilities do not mistake it for a mouse).
//

import Foundation
import IOKit
import IOKit.hid
import Security

enum VirtualGamepadProfile: String, CaseIterable, Codable, Identifiable, Sendable {
    case xboxWireless
    case genericHID

    var id: String { rawValue }

    var title: String {
        switch self {
        case .xboxWireless: return "macOS Game Controller (Xbox)"
        case .genericHID: return "Generic HID Gamepad"
        }
    }

    var shortTitle: String {
        switch self {
        case .xboxWireless: return "Xbox / GCController"
        case .genericHID: return "Generic HID"
        }
    }

    var subtitle: String {
        switch self {
        case .xboxWireless:
            return "Recognized in System Settings > Game Controllers, native Mac games, Steam, browsers, and emulators."
        case .genericHID:
            return "Standards-based generic HID gamepad for SDL, emulators, and browsers."
        }
    }
}

final class VirtualGamepad {

    // MARK: - Properties

    let playerIndex: Int
    let profile: VirtualGamepadProfile
    private(set) var isActive: Bool = false
    private(set) static var lastFailureReason: String?

    /// Invoked on the device dispatch queue whenever a host game requests rumble on/off.
    var onRumbleChanged: ((Bool) -> Void)?

    private let queue: DispatchQueue
    private var device: IOHIDUserDevice?
    private var cancelled = false
    private var lastHomePressed = false
    private var currentState = VirtualGamepadState.neutral

    // MARK: - Initialization

    init?(
        playerIndex: Int,
        profile: VirtualGamepadProfile = .xboxWireless,
        onRumbleChanged: ((Bool) -> Void)? = nil
    ) {
        self.playerIndex = playerIndex
        self.profile = profile
        self.onRumbleChanged = onRumbleChanged
        self.queue = DispatchQueue(
            label: "co.moonreef.wiimacmote.virtualgamepad.p\(playerIndex)",
            qos: .userInteractive
        )

        guard Self.hasVirtualHIDEntitlement else {
            Self.lastFailureReason = "The signing profile does not contain com.apple.developer.hid.virtual.device"
            print("❌ \(Self.lastFailureReason!)")
            return nil
        }

        let properties = Self.deviceProperties(playerIndex: playerIndex, profile: profile)
        guard let dev = IOHIDUserDeviceCreateWithProperties(
            kCFAllocatorDefault,
            properties as CFDictionary,
            0
        ) else {
            Self.lastFailureReason = "macOS refused virtual HID creation. Grant Accessibility / Input Monitoring permission in System Settings > Privacy & Security, then reopen WiiMacMote."
            print("❌ IOHIDUserDeviceCreateWithProperties returned nil")
            return nil
        }

        self.device = dev

        IOHIDUserDeviceRegisterSetReportBlock(dev) { [weak self] type, reportID, reportPtr, length in
            guard let self, length > 0 else { return kIOReturnSuccess }
            let data = Data(bytes: reportPtr, count: Int(length))
            self.handleSetReport(type: type, reportID: reportID, data: data)
            return kIOReturnSuccess
        }

        IOHIDUserDeviceRegisterGetReportBlock(dev) { _, _, _, reportLength in
            reportLength.pointee = 0
            return kIOReturnUnsupported
        }

        IOHIDUserDeviceSetDispatchQueue(dev, queue)
        IOHIDUserDeviceSetCancelHandler(dev) {
            // Keeps the device alive until IOKit finishes draining callbacks.
            _ = dev
        }
        IOHIDUserDeviceActivate(dev)

        self.isActive = true
        Self.lastFailureReason = nil
        print("✅ Virtual gamepad activated for P\(playerIndex) (\(profile.shortTitle))")

        // Emit an initial neutral report so consumers immediately see centered axes.
        sendState(.neutral)
    }

    deinit {
        close()
    }

    func close() {
        guard !cancelled else { return }
        cancelled = true
        isActive = false
        if let dev = device {
            // Release any held buttons/sticks before tearing down.
            dispatchReports(for: .neutral, to: dev)
            IOHIDUserDeviceCancel(dev)
            device = nil
        }
    }

    // MARK: - State Updates

    func sendState(_ state: VirtualGamepadState) {
        guard isActive, let dev = device else { return }
        currentState = state
        dispatchReports(for: state, to: dev)
    }

    func reset() {
        sendState(.neutral)
    }

    private func dispatchReports(for state: VirtualGamepadState, to dev: IOHIDUserDevice) {
        switch profile {
        case .xboxWireless:
            let primary = Self.buildXboxInputReport(state)
            sendRawReport(primary, to: dev)

            let gipInput = Self.buildXboxGIPReport(state)
            sendRawReport(gipInput, to: dev)

            let homePressed = state.buttons.contains(.home)
            if homePressed != lastHomePressed {
                lastHomePressed = homePressed
                // GIP_CMD_GUIDE_BUTTON (0x07) so SDL/Steam also see the Guide button edge.
                let guideReport: [UInt8] = [0x07, 0x20, 0x00, 0x02, homePressed ? 0x01 : 0x00, 0x5B]
                sendRawReport(guideReport, to: dev)
            }

        case .genericHID:
            let report = Self.buildGenericHIDReport(state)
            sendRawReport(report, to: dev)
        }
    }

    private func sendRawReport(_ bytes: [UInt8], to dev: IOHIDUserDevice) {
        bytes.withUnsafeBufferPointer { buffer in
            guard let ptr = buffer.baseAddress else { return }
            IOHIDUserDeviceHandleReportWithTimeStamp(
                dev,
                mach_absolute_time(),
                ptr,
                buffer.count
            )
        }
    }

    // MARK: - Rumble Output Handling

    private func handleSetReport(type: IOHIDReportType, reportID: UInt32, data: Data) {
        guard type == kIOHIDReportTypeOutput, profile == .xboxWireless else { return }
        guard let active = Self.parseXboxRumbleActive(reportID: reportID, data: data) else { return }
        onRumbleChanged?(active)
    }

    static func parseXboxRumbleActive(reportID: UInt32, data: Data) -> Bool? {
        // IOKit may include or omit the leading reportID byte depending on path.
        let bytes = Array(data)
        let offset = (bytes.first == UInt8(truncatingIfNeeded: reportID)) ? 1 : 0
        switch reportID {
        case 0x03:
            // macOS GCController.haptics PID rumble: [enableMask, LT, RT, L, R, duration, delay, loop]
            guard bytes.count >= offset + 5 else { return nil }
            let mask = bytes[offset]
            let maxAmp = max(
                max(bytes[offset + 1], bytes[offset + 2]),
                max(bytes[offset + 3], bytes[offset + 4])
            )
            return mask != 0 && maxAmp > 0
        case 0x09:
            // SDL Xbox HIDAPI GIP rumble: [0x00, 0x00, 0x09, 0x00, enableMask, LT, RT, L, R, ...]
            guard bytes.count >= offset + 9 else { return nil }
            let maxAmp = max(
                max(bytes[offset + 5], bytes[offset + 6]),
                max(bytes[offset + 7], bytes[offset + 8])
            )
            return maxAmp > 0
        default:
            return nil
        }
    }

    // MARK: - Report Builders

    /// Builds a 17-byte Xbox Series X BLE Input Report (ID 0x01).
    static func buildXboxInputReport(_ state: VirtualGamepadState) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 17)
        bytes[0] = 0x01

        func axis16(_ value: Double) -> UInt16 {
            let clamped = min(max(value, -1.0), 1.0)
            let scaled = Int((clamped * 32767.0).rounded())
            return UInt16(clamping: 0x8000 + scaled)
        }

        let lx = axis16(state.leftStickX)
        let ly = axis16(state.leftStickY)
        let rx = axis16(state.rightStickX)
        let ry = axis16(state.rightStickY)

        // Clear bit 7 of byte 1 so SDL's GIP parser never misinterprets report 0x01
        // as a fragmented GIP packet (prevents SDL/Dolphin crash; <0.2% LX precision cost).
        bytes[1] = UInt8(lx & 0xFF) & 0x7F
        bytes[2] = UInt8(lx >> 8)
        bytes[3] = UInt8(ly & 0xFF)
        bytes[4] = UInt8(ly >> 8)
        bytes[5] = UInt8(rx & 0xFF)
        bytes[6] = UInt8(rx >> 8)
        bytes[7] = UInt8(ry & 0xFF)
        bytes[8] = UInt8(ry >> 8)

        let lt = UInt16((min(max(state.leftTrigger, 0.0), 1.0) * 1023.0).rounded())
        let rt = UInt16((min(max(state.rightTrigger, 0.0), 1.0) * 1023.0).rounded())
        bytes[9] = UInt8(lt & 0xFF)
        bytes[10] = UInt8((lt >> 8) & 0x03)
        bytes[11] = UInt8(rt & 0xFF)
        bytes[12] = UInt8((rt >> 8) & 0x03)

        // Xbox Hat: 1=N, 2=NE, 3=E, 4=SE, 5=S, 6=SW, 7=W, 8=NW, 0=Neutral.
        bytes[13] = xboxHat(
            up: state.dpadUp,
            right: state.dpadRight,
            down: state.dpadDown,
            left: state.dpadLeft
        ) & 0x0F

        let b = state.buttons
        var b14: UInt8 = 0
        if b.contains(.a)             { b14 |= 0x01 } // Button 1 = A
        if b.contains(.b)             { b14 |= 0x02 } // Button 2 = B
        if b.contains(.x)             { b14 |= 0x08 } // Button 4 = X
        if b.contains(.y)             { b14 |= 0x10 } // Button 5 = Y
        if b.contains(.leftShoulder)  { b14 |= 0x40 } // Button 7 = LB
        if b.contains(.rightShoulder) { b14 |= 0x80 } // Button 8 = RB
        bytes[14] = b14

        var b15: UInt8 = 0
        if b.contains(.view)       { b15 |= 0x04 } // Button 11 = View
        if b.contains(.menu)       { b15 |= 0x08 } // Button 12 = Menu
        if b.contains(.home)       { b15 |= 0x10 } // Button 13 = Guide
        if b.contains(.leftThumb)  { b15 |= 0x20 } // Button 14 = L3
        if b.contains(.rightThumb) { b15 |= 0x40 } // Button 15 = R3
        bytes[15] = b15

        bytes[16] = 0
        return bytes
    }

    /// Builds a 19-byte Xbox GIP Input Report (ID 0x20) for SDL/HIDAPI consumers.
    static func buildXboxGIPReport(_ state: VirtualGamepadState) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 19)
        bytes[0] = 0x20
        bytes[1] = 0x00
        bytes[2] = 0x00
        bytes[3] = 0x0F

        let b = state.buttons
        var b0: UInt8 = 0
        if b.contains(.menu) { b0 |= 0x04 }
        if b.contains(.view) { b0 |= 0x08 }
        if b.contains(.a)    { b0 |= 0x10 }
        if b.contains(.b)    { b0 |= 0x20 }
        if b.contains(.x)    { b0 |= 0x40 }
        if b.contains(.y)    { b0 |= 0x80 }
        bytes[4] = b0

        var b1: UInt8 = 0
        if state.dpadUp               { b1 |= 0x01 }
        if state.dpadDown             { b1 |= 0x02 }
        if state.dpadLeft             { b1 |= 0x04 }
        if state.dpadRight            { b1 |= 0x08 }
        if b.contains(.leftShoulder)  { b1 |= 0x10 }
        if b.contains(.rightShoulder) { b1 |= 0x20 }
        if b.contains(.leftThumb)     { b1 |= 0x40 }
        if b.contains(.rightThumb)    { b1 |= 0x80 }
        bytes[5] = b1

        let lt = UInt16((min(max(state.leftTrigger, 0.0), 1.0) * 1023.0).rounded())
        let rt = UInt16((min(max(state.rightTrigger, 0.0), 1.0) * 1023.0).rounded())
        bytes[6] = UInt8(lt & 0xFF)
        bytes[7] = UInt8(lt >> 8)
        bytes[8] = UInt8(rt & 0xFF)
        bytes[9] = UInt8(rt >> 8)

        func gipAxis(_ value: Double) -> UInt16 {
            let clamped = min(max(value, -1.0), 1.0)
            return UInt16(bitPattern: Int16(clamping: Int((clamped * 32767.0).rounded())))
        }

        // SDL GIP inverts Y (~y), so send down = positive.
        let lx = gipAxis(state.leftStickX)
        let ly = gipAxis(-state.leftStickY)
        let rx = gipAxis(state.rightStickX)
        let ry = gipAxis(-state.rightStickY)
        bytes[10] = UInt8(lx & 0xFF)
        bytes[11] = UInt8(lx >> 8)
        bytes[12] = UInt8(ly & 0xFF)
        bytes[13] = UInt8(ly >> 8)
        bytes[14] = UInt8(rx & 0xFF)
        bytes[15] = UInt8(rx >> 8)
        bytes[16] = UInt8(ry & 0xFF)
        bytes[17] = UInt8(ry >> 8)
        bytes[18] = 0
        return bytes
    }

    /// Builds a 10-byte standards-based Generic HID Gamepad report.
    static func buildGenericHIDReport(_ state: VirtualGamepadState) -> [UInt8] {
        func axis8(_ value: Double) -> UInt8 {
            let clamped = min(max(value, -1.0), 1.0)
            return UInt8(bitPattern: Int8(clamping: Int((clamped * 127.0).rounded())))
        }
        func trigger8(_ value: Double) -> UInt8 {
            UInt8(clamping: Int((min(max(value, 0.0), 1.0) * 255.0).rounded()))
        }

        var report = [UInt8](repeating: 0, count: 10)
        report[0] = axis8(state.leftStickX)
        report[1] = axis8(-state.leftStickY) // Standard USB HID Y: down = positive
        report[2] = axis8(state.rightStickX)
        report[3] = axis8(-state.rightStickY)
        report[4] = trigger8(state.leftTrigger)
        report[5] = trigger8(state.rightTrigger)

        let hat = genericHat(
            up: state.dpadUp,
            right: state.dpadRight,
            down: state.dpadDown,
            left: state.dpadLeft
        ) & 0x0F

        let b = state.buttons
        var mask: UInt16 = 0
        if b.contains(.a)             { mask |= 1 << 0 }
        if b.contains(.b)             { mask |= 1 << 1 }
        if b.contains(.x)             { mask |= 1 << 2 }
        if b.contains(.y)             { mask |= 1 << 3 }
        if b.contains(.leftShoulder)  { mask |= 1 << 4 }
        if b.contains(.rightShoulder) { mask |= 1 << 5 }
        if state.leftTrigger > 0.5    { mask |= 1 << 6 }
        if state.rightTrigger > 0.5   { mask |= 1 << 7 }
        if b.contains(.view)          { mask |= 1 << 8 }
        if b.contains(.menu)          { mask |= 1 << 9 }
        if b.contains(.leftThumb)     { mask |= 1 << 10 }
        if b.contains(.rightThumb)    { mask |= 1 << 11 }
        if b.contains(.home)          { mask |= 1 << 12 }

        report[6] = hat | (UInt8(mask & 0x0F) << 4)
        report[7] = UInt8((mask >> 4) & 0xFF)
        report[8] = UInt8((mask >> 12) & 0x0F)
        report[9] = 0
        return report
    }

    private static func xboxHat(up: Bool, right: Bool, down: Bool, left: Bool) -> UInt8 {
        switch (up, right, down, left) {
        case (true,  false, false, false): return 1
        case (true,  true,  false, false): return 2
        case (false, true,  false, false): return 3
        case (false, true,  true,  false): return 4
        case (false, false, true,  false): return 5
        case (false, false, true,  true):  return 6
        case (false, false, false, true):  return 7
        case (true,  false, false, true):  return 8
        default: return 0
        }
    }

    private static func genericHat(up: Bool, right: Bool, down: Bool, left: Bool) -> UInt8 {
        switch (up, right, down, left) {
        case (true,  false, false, false): return 0
        case (true,  true,  false, false): return 1
        case (false, true,  false, false): return 2
        case (false, true,  true,  false): return 3
        case (false, false, true,  false): return 4
        case (false, false, true,  true):  return 5
        case (false, false, false, true):  return 6
        case (true,  false, false, true):  return 7
        default: return 8
        }
    }

    // MARK: - Device Properties & Descriptors

    private static func deviceProperties(
        playerIndex: Int,
        profile: VirtualGamepadProfile
    ) -> [String: Any] {
        switch profile {
        case .xboxWireless:
            // Mode-scoped serial number ensures gamecontrollerd tracks each player
            // and output profile as a distinct logical controller record.
            return [
                kIOHIDReportDescriptorKey as String: Data(xboxSeriesDescriptor),
                kIOHIDProductKey as String: "Xbox Wireless Controller",
                kIOHIDManufacturerKey as String: "Microsoft",
                kIOHIDVendorIDKey as String: NSNumber(value: 0x045E),
                kIOHIDProductIDKey as String: NSNumber(value: 0x0B13),
                kIOHIDVersionNumberKey as String: NSNumber(value: 0x050F),
                kIOHIDSerialNumberKey as String: "WiiMacMote-P\(playerIndex)-xbox",
                kIOHIDLocationIDKey as String: NSNumber(value: 0x574D1000 + playerIndex),
                kIOHIDTransportKey as String: "BluetoothLowEnergy",
                kIOHIDPrimaryUsagePageKey as String: 0x01,
                kIOHIDPrimaryUsageKey as String: 0x05
            ]

        case .genericHID:
            return [
                kIOHIDReportDescriptorKey as String: Data(genericHIDDescriptor),
                kIOHIDProductKey as String: "WiiMacMote Gamepad P\(playerIndex)",
                kIOHIDManufacturerKey as String: "WiiMacMote",
                kIOHIDVendorIDKey as String: NSNumber(value: 0xFFFF),
                kIOHIDProductIDKey as String: NSNumber(value: 0x574D),
                kIOHIDVersionNumberKey as String: NSNumber(value: 0x0003),
                kIOHIDSerialNumberKey as String: "WiiMacMote-P\(playerIndex)-hid",
                kIOHIDLocationIDKey as String: NSNumber(value: 0x574D0000 + playerIndex),
                kIOHIDTransportKey as String: "Virtual",
                kIOHIDPrimaryUsagePageKey as String: 0x01,
                kIOHIDPrimaryUsageKey as String: 0x05
            ]
        }
    }

    /// Xbox Series X BLE HID report descriptor (283 bytes) + vendor GIP input reports (0x07/0x20).
    /// Adapted from WaveBird (MIT License, Copyright (c) 2026 Joshua Murphy).
    private static let xboxSeriesDescriptor: [UInt8] = [
        0x05, 0x01,             // Usage Page (Generic Desktop)
        0x09, 0x05,             // Usage (Game Pad)
        0xA1, 0x01,             // Collection (Application)
        0x85, 0x01,             //   Report ID (1)

        0x09, 0x01,             //   Usage (Pointer)
        0xA1, 0x00,             //   Collection (Physical)
        0x09, 0x30, 0x09, 0x31, //     Usage (X), Usage (Y)
        0x15, 0x00,
        0x27, 0xFF, 0xFF, 0x00, 0x00,
        0x95, 0x02,
        0x75, 0x10,
        0x81, 0x02,
        0xC0,                   //   End Collection

        0x09, 0x01,             //   Usage (Pointer)
        0xA1, 0x00,             //   Collection (Physical)
        0x09, 0x32, 0x09, 0x35, //     Usage (Z), Usage (Rz) — right stick
        0x15, 0x00,
        0x27, 0xFF, 0xFF, 0x00, 0x00,
        0x95, 0x02,
        0x75, 0x10,
        0x81, 0x02,
        0xC0,                   //   End Collection

        0x05, 0x02,             //   Usage Page (Simulation Controls)
        0x09, 0xC5,             //   Usage (Brake) — LT
        0x15, 0x00,
        0x26, 0xFF, 0x03,
        0x95, 0x01,
        0x75, 0x0A,
        0x81, 0x02,
        0x15, 0x00,
        0x25, 0x00,
        0x75, 0x06,
        0x95, 0x01,
        0x81, 0x03,

        0x05, 0x02,             //   Usage Page (Simulation Controls)
        0x09, 0xC4,             //   Usage (Accelerator) — RT
        0x15, 0x00,
        0x26, 0xFF, 0x03,
        0x95, 0x01,
        0x75, 0x0A,
        0x81, 0x02,
        0x15, 0x00,
        0x25, 0x00,
        0x75, 0x06,
        0x95, 0x01,
        0x81, 0x03,

        0x05, 0x01,             //   Usage Page (Generic Desktop)
        0x09, 0x39,             //   Usage (Hat switch)
        0x15, 0x01,
        0x25, 0x08,
        0x35, 0x00,
        0x46, 0x3B, 0x01,
        0x66, 0x14, 0x00,
        0x75, 0x04,
        0x95, 0x01,
        0x81, 0x42,
        0x75, 0x04,
        0x95, 0x01,
        0x15, 0x00,
        0x25, 0x00,
        0x35, 0x00,
        0x45, 0x00,
        0x65, 0x00,
        0x81, 0x03,

        0x05, 0x09,             //   Usage Page (Button)
        0x19, 0x01,             //   Usage Minimum (1)
        0x29, 0x0F,             //   Usage Maximum (15)
        0x15, 0x00,
        0x25, 0x01,
        0x75, 0x01,
        0x95, 0x0F,
        0x81, 0x02,
        0x15, 0x00,
        0x25, 0x00,
        0x75, 0x01,
        0x95, 0x01,
        0x81, 0x03,

        0x05, 0x0C,             //   Usage Page (Consumer)
        0x0A, 0xB2, 0x00,       //   Usage (Record, 0x0B2) — Share
        0x15, 0x00,
        0x25, 0x01,
        0x95, 0x01,
        0x75, 0x01,
        0x81, 0x02,
        0x15, 0x00,
        0x25, 0x00,
        0x75, 0x07,
        0x95, 0x01,
        0x81, 0x03,

        0x05, 0x0F,             //   Usage Page (PID)
        0x09, 0x21,
        0x85, 0x03,             //   Report ID (3) — rumble output
        0xA1, 0x02,
        0x09, 0x97,
        0x15, 0x00,
        0x25, 0x01,
        0x75, 0x04,
        0x95, 0x01,
        0x91, 0x02,
        0x15, 0x00,
        0x25, 0x00,
        0x75, 0x04,
        0x95, 0x01,
        0x91, 0x03,
        0x09, 0x70,
        0x15, 0x00,
        0x25, 0x64,
        0x75, 0x08,
        0x95, 0x04,
        0x91, 0x02,
        0x09, 0x50,
        0x66, 0x01, 0x10,
        0x55, 0x0E,
        0x15, 0x00,
        0x26, 0xFF, 0x00,
        0x75, 0x08,
        0x95, 0x01,
        0x91, 0x02,
        0x09, 0xA7,
        0x15, 0x00,
        0x26, 0xFF, 0x00,
        0x75, 0x08,
        0x95, 0x01,
        0x91, 0x02,
        0x65, 0x00,
        0x55, 0x00,
        0x09, 0x7C,
        0x15, 0x00,
        0x26, 0xFF, 0x00,
        0x75, 0x08,
        0x95, 0x01,
        0x91, 0x02,
        0xC0,                   //   End Collection (PID)

        // Vendor GIP input reports for SDL/HIDAPI (Dolphin, Steam, etc.).
        0x06, 0x00, 0xFF,       //   Usage Page (Vendor 0xFF00)
        0x15, 0x00,
        0x26, 0xFF, 0x00,       //   Logical Maximum (255)
        0x75, 0x08,             //   Report Size (8)
        0x85, 0x07,             //   Report ID (7) — GIP Guide virtual-key
        0x09, 0x07,
        0x95, 0x05,             //   Report Count (5)
        0x81, 0x02,             //   Input
        0x85, 0x20,             //   Report ID (0x20) — GIP_CMD_INPUT
        0x09, 0x20,
        0x95, 0x12,             //   Report Count (18)
        0x81, 0x02,             //   Input
        0xC0                    // End Collection (Application)
    ]

    /// Clean standards-based Generic Desktop/Game Pad descriptor (10-byte report).
    /// Intentionally omits Usage(Pointer) so macOS pointer filters ignore it.
    private static let genericHIDDescriptor: [UInt8] = [
        0x05, 0x01,        // Usage Page (Generic Desktop)
        0x09, 0x05,        // Usage (Gamepad)
        0xA1, 0x01,        // Collection (Application)

        // --- Sticks (X, Y, Z, Rz) ---
        0x09, 0x30,        //   Usage (X)
        0x09, 0x31,        //   Usage (Y)
        0x09, 0x32,        //   Usage (Z)
        0x09, 0x35,        //   Usage (Rz)
        0x15, 0x81,        //   Logical Min (-127)
        0x25, 0x7F,        //   Logical Max (127)
        0x75, 0x08,        //   Report Size (8)
        0x95, 0x04,        //   Report Count (4)
        0x81, 0x02,        //   Input (Data, Var, Abs)

        // --- Analog Triggers (Brake / Accelerator) ---
        0x05, 0x02,        //   Usage Page (Simulation Controls)
        0x09, 0xC5,        //   Usage (Brake)
        0x09, 0xC4,        //   Usage (Accelerator)
        0x15, 0x00,        //   Logical Min (0)
        0x26, 0xFF, 0x00,  //   Logical Max (255)
        0x75, 0x08,        //   Report Size (8)
        0x95, 0x02,        //   Report Count (2)
        0x81, 0x02,        //   Input (Data, Var, Abs)

        // --- Hat Switch (D-pad) ---
        0x05, 0x01,        //   Usage Page (Generic Desktop)
        0x09, 0x39,        //   Usage (Hat Switch)
        0x15, 0x00,        //   Logical Min (0)
        0x25, 0x07,        //   Logical Max (7)
        0x35, 0x00,        //   Physical Min (0)
        0x46, 0x3B, 0x01,  //   Physical Max (315)
        0x65, 0x14,        //   Unit (Degrees)
        0x75, 0x04,        //   Report Size (4)
        0x95, 0x01,        //   Report Count (1)
        0x81, 0x42,        //   Input (Data, Var, Abs, Null)

        // --- Buttons (16) ---
        0x05, 0x09,        //   Usage Page (Button)
        0x19, 0x01,        //   Usage Min (1)
        0x29, 0x10,        //   Usage Max (16)
        0x15, 0x00,        //   Logical Min (0)
        0x25, 0x01,        //   Logical Max (1)
        0x75, 0x01,        //   Report Size (1)
        0x95, 0x10,        //   Report Count (16)
        0x81, 0x02,        //   Input (Data, Var, Abs)

        // --- Padding (12 bits -> total 80 bits = 10 bytes) ---
        0x75, 0x01,        //   Report Size (1)
        0x95, 0x0C,        //   Report Count (12)
        0x81, 0x03,        //   Input (Const, Var, Abs)

        0xC0               // End Collection
    ]

    // MARK: - Entitlement Check

    static var hasVirtualHIDEntitlement: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.hid.virtual.device" as CFString,
            nil
        )
        return value as? Bool == true
    }
}
