import Foundation

private enum TestFailure: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case .failed(let message): return message
        }
    }
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure.failed(message) }
}

@main
struct CoreTests {
    static func main() throws {
        try testButtonsReport()
        try testStatusReport()
        try testAccelerationReport()
        try testReadMemoryAndOutputBuilders()
        try testExtensionDecoders()
        try testStandaloneGamepadMapping()
        try testNunchukGamepadMapping()
        try testClassicControllerGamepadMapping()
        try testThirdPartyDeviceMatching()
        print("All WiiMacMote core tests passed.")
    }

    private static func testButtonsReport() throws {
        let packet = WiimoteReportParser.parse(Data([0x30, 0x09, 0x0C]))
        guard case .input(let input) = packet else {
            throw TestFailure.failed("0x30 report was not parsed as input")
        }
        try expect(input.buttons.contains(.dpadLeft), "Left should be pressed")
        try expect(input.buttons.contains(.dpadUp), "Up should be pressed")
        try expect(input.buttons.contains(.a), "A should be pressed")
        try expect(input.buttons.contains(.b), "B should be pressed")
    }

    private static func testStatusReport() throws {
        let packet = WiimoteReportParser.parse(Data([0x20, 0x08, 0x08, 0x92, 0x00, 0x00, 0x80]))
        guard case .status(let status) = packet else {
            throw TestFailure.failed("0x20 report was not parsed as status")
        }
        try expect(status.extensionConnected, "Extension flag should be set")
        try expect(status.batteryPercent == 50, "0x80 battery should round to 50%")
    }

    private static func testAccelerationReport() throws {
        let packet = WiimoteReportParser.parse(Data([0x31, 0x60, 0x60, 0x80, 0x81, 0x7F]))
        guard case .input(let input) = packet, let accel = input.acceleration else {
            throw TestFailure.failed("0x31 report was not parsed with acceleration")
        }
        try expect(accel.rawX == 515 && accel.rawY == 518 && accel.rawZ == 510, "Accelerometer bit decode mismatch")
        try expect(input.buttons.isEmpty, "Accelerometer precision bits must not leak into buttons")
    }

    private static func testReadMemoryAndOutputBuilders() throws {
        let write = WiimoteOutputReports.writeMemory(addressSpace: .register, address: 0xA4_00_F0, bytes: [0x55])
        try expect(write?.reportID == 0x16, "Write-memory report ID should be 0x16")
        try expect(write?.payload.count == 21, "Write-memory payload must be 21 bytes")
        try expect(Array(write?.payload.prefix(6) ?? []) == [0x04, 0xA4, 0x00, 0xF0, 0x01, 0x55], "Write-memory header mismatch")

        let read = WiimoteReportParser.parse(Data([0x21, 0x00, 0x00, 0x50, 0x00, 0xFA, 0x00, 0x00, 0xA4, 0x20, 0x00, 0x00] + Array(repeating: 0, count: 10)))
        guard case .readData(let payload) = read else {
            throw TestFailure.failed("0x21 report failed to parse")
        }
        try expect(payload.size == 6 && WiimoteExtensionKind(identifier: payload.data) == .nunchuk, "Nunchuk extension ID parse failed")
    }

    private static func testExtensionDecoders() throws {
        try expect(WiimoteExtensionKind(identifier: [0xFF, 0x00, 0xA4, 0x20, 0x00, 0x00]) == .nunchuk, "Third-party Nunchuk ID should be recognized")

        let nunchuk = WiimoteNunchukInput(bytes: [0xE0, 0x80, 0x80, 0x80, 0x80, 0xFC])
        try expect(nunchuk != nil, "Nunchuk bytes should decode")
        try expect(nunchuk!.cPressed && nunchuk!.zPressed, "Nunchuk C and Z are active-low")
        try expect(nunchuk!.normalizedX > 0.9, "Nunchuk stick right should normalize positive")
        try expect(abs(nunchuk!.normalizedY) < 0.01, "Centered Nunchuk Y should normalize to 0")
    }

    private static func testStandaloneGamepadMapping() throws {
        // Sideways: Wiimote Right -> Up, Wiimote 2 -> A, Wiimote 1 -> B
        let sideways = WiimoteGamepadMapper.map(
            buttons: [.dpadRight, .two, .plus],
            extensionInput: nil,
            standaloneLayout: .sideways,
            mirrorDpadToLeftStickWhenNoExtension: true
        )
        try expect(sideways.dpadUp && !sideways.dpadRight, "Sideways D-pad rotation failed")
        try expect(sideways.leftStickY == 1.0 && sideways.leftStickX == 0.0, "D-pad to Left Stick mirror failed")
        try expect(sideways.buttons.contains(.a) && sideways.buttons.contains(.menu), "Sideways button mapping failed")

        // Upright: Wiimote Up -> Up, A -> A, B -> B
        let upright = WiimoteGamepadMapper.map(
            buttons: [.dpadUp, .a, .b],
            extensionInput: nil,
            standaloneLayout: .upright,
            mirrorDpadToLeftStickWhenNoExtension: false
        )
        try expect(upright.dpadUp && upright.leftStickY == 0.0, "Upright unmirrored D-pad failed")
        try expect(upright.buttons.contains(.a) && upright.buttons.contains(.b), "Upright button mapping failed")
    }

    private static func testNunchukGamepadMapping() throws {
        guard let nunchuk = WiimoteNunchukInput(bytes: [0xE0, 0xE0, 0x80, 0x80, 0x80, 0xFC]) else {
            throw TestFailure.failed("Failed to build Nunchuk input")
        }
        let state = WiimoteGamepadMapper.map(
            buttons: [.a, .dpadUp, .minus],
            extensionInput: .nunchuk(nunchuk),
            standaloneLayout: .sideways,
            mirrorDpadToLeftStickWhenNoExtension: true
        )
        try expect(state.leftStickX > 0.9 && state.leftStickY > 0.9, "Nunchuk stick should drive Left Stick")
        try expect(state.dpadUp && !state.dpadLeft, "Nunchuk mode must keep Wiimote D-pad upright")
        try expect(state.buttons.contains(.a), "Wiimote A should map to A")
        try expect(state.buttons.contains(.leftShoulder), "Nunchuk C should map to LB")
        try expect(state.leftTrigger == 1.0, "Nunchuk Z should map to LT")
        try expect(state.buttons.contains(.view), "Wiimote minus should map to View")
    }

    private static func testClassicControllerGamepadMapping() throws {
        // Active-low: clear bit 6 of byte5 (Classic B -> Xbox A) and bit 7 of byte5 (ZL -> LT)
        guard let classic = WiimoteClassicControllerInput(bytes: [0x3F, 0x20, 0x10, 0x00, 0xFF, 0x3F]) else {
            throw TestFailure.failed("Classic controller bytes failed to decode")
        }
        let state = WiimoteGamepadMapper.map(
            buttons: [],
            extensionInput: .classicController(classic),
            standaloneLayout: .sideways
        )
        try expect(state.leftStickX > 0.9, "Classic left stick X failed")
        try expect(state.buttons.contains(.a), "Classic B (south) should map to A")
        try expect(state.leftTrigger == 1.0, "Classic ZL should map to LT")
    }

    private static func testThirdPartyDeviceMatching() throws {
        try expect(WiimoteDeviceMatcher.isOfficialWiimoteName("Nintendo RVL-CNT-01"), "Official Wiimote name failed")
        try expect(WiimoteDeviceMatcher.isOfficialWiimoteName("Nintendo RVL-CNT-01-TR"), "Official Wiimote Plus name failed")
        try expect(WiimoteDeviceMatcher.isKnownWiimoteName("Motion 2in1 Remote", includeThirdPartyHeuristics: true), "Third-party clone name failed")
        try expect(!WiimoteDeviceMatcher.isKnownWiimoteName("AirPods Pro", includeThirdPartyHeuristics: true), "Non-Wiimote should not match")
        try expect(WiimoteDeviceMatcher.isLikelyBluetoothGamepadCoD(0x002504), "Wii CoD 0x002504 should be detected as gamepad/joystick")
        try expect(WiimoteDeviceMatcher.isLikelyBluetoothGamepadCoD(0x002508), "Gamepad CoD 0x002508 should be detected as gamepad")
        try expect(!WiimoteDeviceMatcher.isLikelyBluetoothGamepadCoD(0x240404), "Headphones CoD must not match gamepad")
        try expect(WiimoteRemoteKind(name: "GenericBT", productID: 0x1234, vendorID: 0x1234, isTrustedCustom: true) == .thirdParty, "Trusted custom device should classify as thirdParty")
    }
}
