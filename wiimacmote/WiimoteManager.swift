//
//  WiimoteManager.swift
//  wiimacmote
//
//  Coordinates Classic Bluetooth discovery, multi-strategy pairing (official &
//  third-party Wii Remotes), multi-player HID controller sessions (P1-P4),
//  saved controllers/extensions, and persistent virtual controller testing.
//
//  Bluetooth discovery, pairing lifecycle, and saved controller persistence
//  adapted from the nabekhan/YJSoft wiimacmote fork.
//

import AppKit
import Combine
import CoreBluetooth
import Foundation
import GameController
import IOBluetooth

// MARK: - Diagnostic Log

final class DiagnosticLog: ObservableObject {
    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let time: Date
        let level: String
        let symbolName: String
        let message: String
    }

    @Published private(set) var entries: [Entry] = []

    func append(_ level: String, _ message: String) {
        let presentation = Self.presentation(for: level)
        let work = { [weak self] in
            guard let self else { return }
            self.entries.append(Entry(
                time: Date(),
                level: presentation.level,
                symbolName: presentation.symbolName,
                message: message
            ))
            if self.entries.count > 160 {
                self.entries.removeFirst(self.entries.count - 160)
            }
        }

        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
        print("[\(presentation.level)] \(message)")
    }

    func clear() {
        if Thread.isMainThread {
            entries.removeAll()
        } else {
            DispatchQueue.main.async { [weak self] in self?.entries.removeAll() }
        }
    }

    var plainText: String {
        let formatter = ISO8601DateFormatter()
        return entries
            .map { "\(formatter.string(from: $0.time)) [\($0.level)] \($0.message)" }
            .joined(separator: "\n")
    }

    private static func presentation(for level: String) -> (level: String, symbolName: String) {
        switch level.lowercased() {
        case "error": return ("Error", "xmark.circle.fill")
        case "warning": return ("Warning", "exclamationmark.triangle.fill")
        case "success": return ("Success", "checkmark.circle.fill")
        case "discovery": return ("Discovery", "dot.radiowaves.left.and.right")
        case "pairing": return ("Pairing", "link.circle.fill")
        case "removal": return ("Removal", "trash.circle.fill")
        case "connection": return ("Connection", "link.circle.fill")
        case "extension": return ("Extension", "puzzlepiece.extension.fill")
        default: return ("Info", "info.circle.fill")
        }
    }
}

// MARK: - Models

enum WiimoteAppPhase: Equatable {
    case starting
    case idle
    case scanning
    case pairing(name: String, attempt: Int)
    case waitingForHID(name: String)
    case connected(count: Int)
    case bluetoothOff
    case permissionDenied
    case error(String)

    var title: String {
        switch self {
        case .starting: return "Starting Bluetooth services…"
        case .idle: return "Ready"
        case .scanning: return "Scanning for Wii Remotes…"
        case .pairing(let name, let attempt): return "Pairing \(name) · attempt \(attempt)"
        case .waitingForHID(let name): return "Waiting for \(name) HID…"
        case .connected(let count): return "\(count) controller\(count == 1 ? "" : "s") connected"
        case .bluetoothOff: return "Bluetooth is turned off"
        case .permissionDenied: return "Bluetooth permission is denied"
        case .error(let message): return message
        }
    }
}

enum WiimotePINMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case automatic
    case hostAddress
    case deviceAddress
    case zeroes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Auto (Host → Remote → 0000)"
        case .hostAddress: return "SYNC / Host MAC (Standard)"
        case .deviceAddress: return "1+2 / Remote MAC"
        case .zeroes: return "0000 (Legacy Clone)"
        }
    }
}

struct NearbyBluetoothDevice: Identifiable, Equatable {
    let id: String
    let address: String
    let name: String
    let classOfDevice: UInt32
    let isLikelyGamepad: Bool
    let isKnownWiimote: Bool
    let isPaired: Bool
    let isTrustedThirdParty: Bool
    let lastSeen: Date

    var displayName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? address : name
    }
}

struct SavedWiimoteSnapshot: Identifiable, Equatable {
    let id: String
    let name: String
    let address: String
    let isConnected: Bool
    let isThirdParty: Bool
    let remoteKind: WiimoteRemoteKind
    let motionPlusCapability: WiimoteMotionPlusCapability
    let extensions: [SavedExtensionSnapshot]
}

struct SavedExtensionSnapshot: Identifiable, Equatable {
    let id: String
    let name: String
    let identifierHex: String
    let lastSeen: Date
}

// MARK: - Manager

final class WiimoteManager: NSObject, ObservableObject {
    @Published private(set) var phase: WiimoteAppPhase = .starting
    @Published private(set) var isScanning = false
    @Published private(set) var wiimotes: [ConnectedWiimoteSnapshot] = []
    @Published private(set) var savedWiimotes: [SavedWiimoteSnapshot] = []
    @Published private(set) var nearbyDevices: [NearbyBluetoothDevice] = []
    @Published private(set) var virtualTestActive = false
    @Published private(set) var virtualTestError: String?
    @Published private(set) var detectedGCControllers: [String] = []

    @Published var automaticScanning: Bool {
        didSet {
            defaults.set(automaticScanning, forKey: Keys.automaticScanning)
            if automaticScanning {
                startScanning()
            } else {
                stopScanning()
            }
        }
    }

    @Published var gamepadProfile: VirtualGamepadProfile {
        didSet {
            defaults.set(gamepadProfile.rawValue, forKey: Keys.gamepadProfile)
            pushHIDConfiguration()
            if virtualTestActive {
                restartVirtualTestController()
            }
        }
    }

    @Published var defaultStandaloneLayout: WiimoteStandaloneLayout {
        didSet {
            defaults.set(defaultStandaloneLayout.rawValue, forKey: Keys.defaultStandaloneLayout)
            pushHIDConfiguration()
        }
    }

    @Published var mirrorDpadToLeftStick: Bool {
        didSet {
            defaults.set(mirrorDpadToLeftStick, forKey: Keys.mirrorDpadToLeftStick)
            pushHIDConfiguration()
        }
    }

    @Published var autoDetectThirdParty: Bool {
        didSet {
            defaults.set(autoDetectThirdParty, forKey: Keys.autoDetectThirdParty)
            pushHIDConfiguration()
        }
    }

    @Published var pinMode: WiimotePINMode {
        didSet {
            defaults.set(pinMode.rawValue, forKey: Keys.pinMode)
        }
    }

    let diagnostics = DiagnosticLog()

    private enum Keys {
        static let automaticScanning = "automaticScanning"
        static let savedControllerRecords = "savedControllerRecords"
        static let trustedThirdPartyAddresses = "trustedThirdPartyAddresses"
        static let gamepadProfile = "gamepadProfile"
        static let defaultStandaloneLayout = "defaultStandaloneLayout"
        static let mirrorDpadToLeftStick = "mirrorDpadToLeftStick"
        static let autoDetectThirdParty = "autoDetectThirdParty"
        static let pinMode = "pinMode"
    }

    private struct SavedControllerRecord: Codable, Equatable {
        var remoteKind: WiimoteRemoteKind = .unknown
        var motionPlusCapability: WiimoteMotionPlusCapability = .unknown
        var extensions: [SavedExtensionRecord] = []
    }

    private struct SavedExtensionRecord: Codable, Equatable {
        var identifierHex: String
        var name: String
        var lastSeen: Date
    }

    private let defaults: UserDefaults
    private lazy var hidController = WiimoteHIDController()
    private var centralManager: CBCentralManager?
    private var inquiry: IOBluetoothDeviceInquiry?
    private var pairingBridge: WMPairingBridge?
    private var activePairingToken: UUID?
    private var pairingAttempts: [String: Int] = [:]
    private var pairingCooldowns: [String: Date] = [:]
    private var connectionCooldowns: [String: Date] = [:]
    private var retryWorkItem: DispatchWorkItem?
    private var hidWaitWorkItem: DispatchWorkItem?
    private var hidWaitRecoveryWorkItem: DispatchWorkItem?
    private var inquiryStopReason: String?
    private var suppressInquiryCompletionUntil: Date?
    private var hasStarted = false
    private var savedControllerRecords: [String: SavedControllerRecord] = [:]
    private var trustedThirdPartyAddresses: Set<String> = []
    private var discoveredBluetoothDevices: [String: IOBluetoothDevice] = [:]
    private var virtualTestGamepad: VirtualGamepad?
    private var gcObservers: [NSObjectProtocol] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.automaticScanning = defaults.object(forKey: Keys.automaticScanning) as? Bool ?? true
        self.gamepadProfile = (defaults.string(forKey: Keys.gamepadProfile).flatMap(VirtualGamepadProfile.init)) ?? .xboxWireless
        self.defaultStandaloneLayout = (defaults.string(forKey: Keys.defaultStandaloneLayout).flatMap(WiimoteStandaloneLayout.init)) ?? .sideways
        self.mirrorDpadToLeftStick = defaults.object(forKey: Keys.mirrorDpadToLeftStick) as? Bool ?? true
        self.autoDetectThirdParty = defaults.object(forKey: Keys.autoDetectThirdParty) as? Bool ?? true
        self.pinMode = (defaults.string(forKey: Keys.pinMode).flatMap(WiimotePINMode.init)) ?? .automatic
        super.init()
        self.savedControllerRecords = loadSavedControllerRecords()
        self.trustedThirdPartyAddresses = Set(
            (defaults.stringArray(forKey: Keys.trustedThirdPartyAddresses) ?? [])
                .map(WiimoteDeviceMatcher.normalizedBluetoothAddress)
        )
        configureHIDCallbacks()
        observeGameControllers()
    }

    deinit {
        for token in gcObservers {
            NotificationCenter.default.removeObserver(token)
        }
        virtualTestGamepad?.close()
        cancelPairingWork()
        stopInquiry(reason: "manager teardown")
        centralManager?.delegate = nil
        hidController.stop()
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        pushHIDConfiguration()
        hidController.start()
        refreshSavedWiimotes()
        refreshDetectedGCControllers()

        centralManager = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
    }

    // MARK: - Scanning & Pairing

    func startScanning() {
        guard hasStarted else {
            start()
            return
        }
        guard let state = centralManager?.state else { return }
        guard state == .poweredOn else {
            if automaticScanning {
                resumeScanning(after: 1)
            }
            return
        }
        guard pairingBridge == nil, activePairingToken == nil else { return }
        guard retryWorkItem == nil, hidWaitWorkItem == nil, hidWaitRecoveryWorkItem == nil else { return }
        guard wiimotes.count < 4 else { return }
        guard !isScanning else { return }

        let inquiry: IOBluetoothDeviceInquiry
        if let existing = self.inquiry {
            inquiry = existing
        } else {
            inquiry = IOBluetoothDeviceInquiry(delegate: self)
            inquiry.searchType = kIOBluetoothDeviceSearchClassic.rawValue
            inquiry.updateNewDeviceNames = true
            self.inquiry = inquiry
        }

        inquiryStopReason = nil
        if let deadline = suppressInquiryCompletionUntil, deadline <= Date() {
            suppressInquiryCompletionUntil = nil
        }
        inquiry.clearFoundDevices()
        let result = inquiry.start()
        guard result == kIOReturnSuccess else {
            phase = .error("Bluetooth scan could not start (\(hex(result))).")
            diagnostics.append("error", "Classic Bluetooth inquiry failed to start: \(hex(result)).")
            resetInquiryIfNeeded(inquiry)
            if automaticScanning {
                resumeScanning(after: 0.75)
            }
            return
        }

        isScanning = true
        if wiimotes.isEmpty {
            phase = .scanning
        }
    }

    func stopScanning() {
        stopInquiry(reason: "manual stop")
        isScanning = false
        if wiimotes.isEmpty {
            phase = .idle
        }
    }

    /// Manually trust and pair any discovered Bluetooth device (e.g. a third-party Wii Remote clone).
    func pairNearbyDevice(address: String) {
        let normalized = WiimoteDeviceMatcher.normalizedBluetoothAddress(address)
        guard let device = discoveredBluetoothDevices[normalized] ?? IOBluetoothDevice(addressString: address) else {
            diagnostics.append("warning", "Device \(address) is no longer available to Bluetooth.")
            return
        }

        if trustedThirdPartyAddresses.insert(normalized).inserted {
            saveTrustedThirdPartyAddresses()
            pushHIDConfiguration()
        }

        let name = device.name ?? address
        diagnostics.append("pairing", "Trusted \(name) (\(address)) as a third-party Wii Remote.")

        if device.isPaired() {
            connectPairedDevice(device, name: name, address: address)
        } else {
            cancelPairingWork()
            pairingAttempts[address] = nil
            pairingCooldowns[address] = nil
            beginPairing(device: device, name: name, address: address, isThirdParty: true)
        }
        refreshNearbyDevicesList()
        refreshSavedWiimotes()
    }

    func setStandaloneLayout(_ layout: WiimoteStandaloneLayout, for id: UInt64) {
        hidController.setStandaloneLayout(layout, for: id)
    }

    func setRumble(id: UInt64, enabled: Bool) {
        hidController.setRumble(id: id, enabled: enabled)
    }

    func testVirtualGamepad(id: UInt64) {
        hidController.testVirtualGamepad(id: id)
    }

    func retryVirtualGamepad(id: UInt64) {
        hidController.retryVirtualGamepad(id: id)
    }

    // MARK: - Persistent Virtual Test Controller

    func toggleVirtualTestController() {
        if virtualTestActive {
            stopVirtualTestController()
        } else {
            startVirtualTestController()
        }
    }

    func startVirtualTestController() {
        guard virtualTestGamepad == nil else { return }
        guard let probe = VirtualGamepad(playerIndex: 0, profile: gamepadProfile) else {
            let reason = VirtualGamepad.lastFailureReason ?? "macOS refused to publish the virtual gamepad."
            virtualTestError = reason
            virtualTestActive = false
            diagnostics.append("error", "Virtual test controller failed: \(reason)")
            return
        }
        virtualTestGamepad = probe
        virtualTestActive = true
        virtualTestError = nil
        diagnostics.append("success", "Virtual test controller active (\(gamepadProfile.shortTitle)). Check System Settings > Game Controllers or any game.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refreshDetectedGCControllers()
        }
    }

    func stopVirtualTestController() {
        virtualTestGamepad?.close()
        virtualTestGamepad = nil
        virtualTestActive = false
        diagnostics.append("info", "Virtual test controller stopped.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refreshDetectedGCControllers()
        }
    }

    private func restartVirtualTestController() {
        stopVirtualTestController()
        startVirtualTestController()
    }

    func pulseVirtualTestController() {
        if !virtualTestActive {
            startVirtualTestController()
        }
        guard let probe = virtualTestGamepad, probe.isActive else { return }
        diagnostics.append("info", "Pulsing A, B, X, Y, D-pad, and Left Stick on the virtual test controller…")

        let steps: [(TimeInterval, VirtualGamepadState)] = [
            (0.05, VirtualGamepadState(buttons: [.a])),
            (0.45, VirtualGamepadState(leftStickX: 1.0, leftStickY: 0.0)),
            (0.85, VirtualGamepadState(leftStickX: 0.0, leftStickY: 1.0)),
            (1.25, VirtualGamepadState(buttons: [.b])),
            (1.65, VirtualGamepadState(dpadUp: true)),
            (2.05, VirtualGamepadState(buttons: [.menu])),
            (2.45, .neutral)
        ]

        for (delay, state) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak probe] in
                probe?.sendState(state)
            }
        }
    }

    // MARK: - Disconnect & Removal

    func disconnectWiimote(id: UInt64) {
        if let address = wiimotes.first(where: { $0.id == id })?.address {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.disconnectSavedWiimote(address: address)
            }
        }
        hidController.disconnect(id: id)
    }

    func disconnectAll() {
        for wiimote in wiimotes {
            disconnectWiimote(id: wiimote.id)
        }
    }

    func disconnectSavedWiimote(address: String) {
        guard let device = IOBluetoothDevice(addressString: address) else {
            diagnostics.append("warning", "Saved remote \(address) is no longer available to Bluetooth.")
            refreshSavedWiimotes()
            return
        }

        if device.isConnected() {
            let result = device.closeConnection()
            if result != kIOReturnSuccess {
                diagnostics.append("warning", "Disconnect returned \(hex(result)) for \(address).")
            } else {
                diagnostics.append("connection", "Disconnect requested for \(device.name ?? address).")
            }
        }
        refreshSavedWiimotes()
    }

    func removeSavedWiimote(address: String) {
        guard let device = IOBluetoothDevice(addressString: address) else {
            diagnostics.append("warning", "Saved remote \(address) is no longer available to Bluetooth.")
            refreshSavedWiimotes()
            return
        }

        let name = device.name ?? address
        let normalized = WiimoteDeviceMatcher.normalizedBluetoothAddress(address)
        stopInquiry(reason: "removing saved remote")
        cancelPairingWork()
        if device.isConnected() {
            _ = device.closeConnection()
        }

        diagnostics.append("removal", "Removing \(name) from macOS Bluetooth saved devices.")
        WMDeviceRemovalBridge.removePairing(for: device) { [weak self] result, detail in
            guard let self else { return }
            if result == kIOReturnSuccess {
                self.connectionCooldowns[address] = nil
                self.pairingCooldowns[address] = nil
                self.pairingAttempts[address] = nil
                self.savedControllerRecords[normalized] = nil
                self.trustedThirdPartyAddresses.remove(normalized)
                self.saveSavedControllerRecords()
                self.saveTrustedThirdPartyAddresses()
                self.pushHIDConfiguration()
                let method = detail?.isEmpty == false ? " via \(detail!)" : ""
                self.diagnostics.append("success", "Removed \(name) from macOS Bluetooth saved devices\(method).")
            } else {
                let explanation = detail?.isEmpty == false ? detail! : self.machErrorDescription(result)
                self.diagnostics.append("error", "Could not remove \(name): \(self.hex(result)) \(explanation)")
            }
            self.refreshSavedWiimotes()
            self.refreshNearbyDevicesList()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
                self?.refreshSavedWiimotes()
            }
        }
    }

    func removeSavedExtension(remoteAddress: String, identifierHex: String) {
        let address = WiimoteDeviceMatcher.normalizedBluetoothAddress(remoteAddress)
        guard var record = savedControllerRecords[address] else {
            refreshSavedWiimotes()
            return
        }

        let originalCount = record.extensions.count
        record.extensions.removeAll {
            $0.identifierHex.caseInsensitiveCompare(identifierHex) == .orderedSame
        }
        guard record.extensions.count != originalCount else {
            refreshSavedWiimotes()
            return
        }

        savedControllerRecords[address] = record
        saveSavedControllerRecords()
        refreshSavedWiimotes()
        diagnostics.append("removal", "Removed saved extension \(identifierHex).")
    }

    func retryNow() {
        cancelPairingWork()
        pairingCooldowns.removeAll()
        connectionCooldowns.removeAll()
        pairingAttempts.removeAll()
        startScanning()
    }

    func openBluetoothSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Bluetooth") else { return }
        NSWorkspace.shared.open(url)
    }

    func openBluetoothPrivacySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    func openGameControllerSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Game-Controller-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Internal Configuration & Observers

    private func pushHIDConfiguration() {
        hidController.updateConfiguration(
            profile: gamepadProfile,
            defaultStandaloneLayout: defaultStandaloneLayout,
            mirrorDpadToLeftStick: mirrorDpadToLeftStick,
            autoDetectThirdParty: autoDetectThirdParty,
            trustedThirdPartyAddresses: trustedThirdPartyAddresses
        )
    }

    private func observeGameControllers() {
        let connectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshDetectedGCControllers()
        }
        let disconnectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshDetectedGCControllers()
        }
        gcObservers = [connectObserver, disconnectObserver]
    }

    private func refreshDetectedGCControllers() {
        detectedGCControllers = GCController.controllers().map {
            $0.vendorName ?? $0.productCategory
        }
    }

    private func configureHIDCallbacks() {
        hidController.logHandler = { [weak self] level, message in
            self?.appendHIDLog(level: level, message: message)
        }
        hidController.onSnapshotsChanged = { [weak self] snapshots in
            self?.wiimotes = snapshots
            self?.persistObservedControllerRecords(from: snapshots)
            self?.refreshSavedWiimotes()
        }
        hidController.onConnectionCountChanged = { [weak self] count in
            self?.handleConnectionCountChanged(count)
        }
    }

    private func handleConnectionCountChanged(_ count: Int) {
        refreshDetectedGCControllers()
        if count > 0 {
            phase = .connected(count: count)
            cancelPairingWork()
            refreshSavedWiimotes()

            // Keep scanning automatically so Players 2, 3, and 4 can join anytime.
            if automaticScanning, count < 4 {
                resumeScanning(after: 1.0)
            }
        } else if automaticScanning {
            phase = .scanning
            refreshSavedWiimotes()
            resumeScanning(after: 0.5)
        } else {
            phase = .idle
            refreshSavedWiimotes()
        }
    }

    private func appendHIDLog(level: String, message: String) {
        if level == "info", message == "HID service is ready on its dedicated dispatch queue." {
            return
        }
        diagnostics.append(level, message)
    }

    // MARK: - Persistence

    private func loadSavedControllerRecords() -> [String: SavedControllerRecord] {
        guard let data = defaults.data(forKey: Keys.savedControllerRecords) else { return [:] }
        let decoded = (try? JSONDecoder().decode([String: SavedControllerRecord].self, from: data)) ?? [:]
        var normalized: [String: SavedControllerRecord] = [:]
        for (address, record) in decoded {
            let key = WiimoteDeviceMatcher.normalizedBluetoothAddress(address)
            normalized[key] = mergedControllerRecord(normalized[key], with: record)
        }
        return normalized
    }

    private func saveSavedControllerRecords() {
        guard let data = try? JSONEncoder().encode(savedControllerRecords) else { return }
        defaults.set(data, forKey: Keys.savedControllerRecords)
    }

    private func saveTrustedThirdPartyAddresses() {
        defaults.set(Array(trustedThirdPartyAddresses).sorted(), forKey: Keys.trustedThirdPartyAddresses)
    }

    private func mergedControllerRecord(
        _ existing: SavedControllerRecord?,
        with incoming: SavedControllerRecord
    ) -> SavedControllerRecord {
        var result = existing ?? SavedControllerRecord()
        if incoming.remoteKind != .unknown {
            result.remoteKind = incoming.remoteKind
        }
        if incoming.motionPlusCapability != .unknown {
            result.motionPlusCapability = incoming.motionPlusCapability
        }
        for extensionRecord in incoming.extensions {
            if let index = result.extensions.firstIndex(where: { $0.identifierHex == extensionRecord.identifierHex }) {
                if extensionRecord.lastSeen > result.extensions[index].lastSeen {
                    result.extensions[index] = extensionRecord
                }
            } else {
                result.extensions.append(extensionRecord)
            }
        }
        return result
    }

    private func persistObservedControllerRecords(from snapshots: [ConnectedWiimoteSnapshot]) {
        var changed = false

        for snapshot in snapshots {
            guard let normalizedAddress = persistenceAddress(for: snapshot) else { continue }
            var record = savedControllerRecords[normalizedAddress] ?? SavedControllerRecord()

            if snapshot.remoteKind != .unknown, record.remoteKind != snapshot.remoteKind {
                record.remoteKind = snapshot.remoteKind
                changed = true
            }
            if snapshot.motionPlusCapability != .unknown,
               record.motionPlusCapability != snapshot.motionPlusCapability {
                record.motionPlusCapability = snapshot.motionPlusCapability
                changed = true
            }

            if snapshot.remoteKind != .balanceBoard,
               let identifierHex = snapshot.extensionIdentifierHex,
               let extensionName = snapshot.extensionName,
               !identifierHex.isEmpty {
                let now = Date()
                if let index = record.extensions.firstIndex(where: { $0.identifierHex == identifierHex }) {
                    if record.extensions[index].name != extensionName ||
                        now.timeIntervalSince(record.extensions[index].lastSeen) > 60 {
                        record.extensions[index] = SavedExtensionRecord(
                            identifierHex: identifierHex,
                            name: extensionName,
                            lastSeen: now
                        )
                        changed = true
                    }
                } else {
                    record.extensions.append(SavedExtensionRecord(
                        identifierHex: identifierHex,
                        name: extensionName,
                        lastSeen: now
                    ))
                    changed = true
                }
            }

            savedControllerRecords[normalizedAddress] = record
        }

        if changed {
            saveSavedControllerRecords()
        }
    }

    private func persistenceAddress(for snapshot: ConnectedWiimoteSnapshot) -> String? {
        if let address = snapshot.address, !address.isEmpty {
            return WiimoteDeviceMatcher.normalizedBluetoothAddress(address)
        }
        let connectedSavedRemotes = savedWiimotes.filter(\.isConnected)
        if connectedSavedRemotes.count == 1 {
            return WiimoteDeviceMatcher.normalizedBluetoothAddress(connectedSavedRemotes[0].address)
        }
        return nil
    }

    private func refreshSavedWiimotes() {
        let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let connectedByAddress = Dictionary(uniqueKeysWithValues: wiimotes.compactMap { snapshot in
            snapshot.address.map { (WiimoteDeviceMatcher.normalizedBluetoothAddress($0), snapshot) }
        })
        let connectedAddresses = Set(connectedByAddress.keys)

        savedWiimotes = devices.compactMap { device in
            guard let address = device.addressString else { return nil }
            let name = device.name ?? address
            let normalizedAddress = WiimoteDeviceMatcher.normalizedBluetoothAddress(address)
            let isTrustedCustom = trustedThirdPartyAddresses.contains(normalizedAddress)
            let isRecognizedName = WiimoteDeviceMatcher.isKnownWiimoteName(
                name,
                includeThirdPartyHeuristics: autoDetectThirdParty
            )
            guard isRecognizedName || isTrustedCustom else { return nil }

            let record = savedControllerRecords[normalizedAddress]
            let isConnected = device.isConnected() || connectedAddresses.contains(normalizedAddress)
            let connectedSnapshot = connectedSnapshot(
                for: normalizedAddress,
                name: name,
                isConnected: isConnected,
                connectedByAddress: connectedByAddress
            )
            let remoteKind = connectedSnapshot?.remoteKind ??
                record?.remoteKind ??
                WiimoteRemoteKind(name: name, productID: nil, isTrustedCustom: isTrustedCustom)
            let motionPlusCapability = connectedSnapshot?.motionPlusCapability ??
                record?.motionPlusCapability ??
                WiimoteMotionPlusCapability(remoteKind: remoteKind)
            let extensions = remoteKind == .balanceBoard ? [] : savedExtensionSnapshots(
                address: normalizedAddress,
                record: record,
                connectedSnapshot: connectedSnapshot
            )
            return SavedWiimoteSnapshot(
                id: address,
                name: name,
                address: address,
                isConnected: isConnected,
                isThirdParty: isTrustedCustom || remoteKind == .thirdParty,
                remoteKind: remoteKind,
                motionPlusCapability: motionPlusCapability,
                extensions: extensions
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func connectedSnapshot(
        for normalizedAddress: String,
        name: String,
        isConnected: Bool,
        connectedByAddress: [String: ConnectedWiimoteSnapshot]
    ) -> ConnectedWiimoteSnapshot? {
        if let snapshot = connectedByAddress[normalizedAddress] {
            return snapshot
        }
        guard isConnected else { return nil }
        let addresslessSnapshots = wiimotes.filter { $0.address?.isEmpty ?? true }
        if addresslessSnapshots.count == 1 {
            return addresslessSnapshots[0]
        }
        return wiimotes.first { $0.name == name }
    }

    private func savedExtensionSnapshots(
        address: String,
        record: SavedControllerRecord?,
        connectedSnapshot: ConnectedWiimoteSnapshot?
    ) -> [SavedExtensionSnapshot] {
        var extensions = record?.extensions ?? []
        if let identifierHex = connectedSnapshot?.extensionIdentifierHex,
           let name = connectedSnapshot?.extensionName,
           !identifierHex.isEmpty {
            let liveRecord = SavedExtensionRecord(identifierHex: identifierHex, name: name, lastSeen: Date())
            if let index = extensions.firstIndex(where: { $0.identifierHex == identifierHex }) {
                extensions[index] = liveRecord
            } else {
                extensions.append(liveRecord)
            }
        }

        return extensions
            .sorted { $0.lastSeen > $1.lastSeen }
            .map {
                SavedExtensionSnapshot(
                    id: address + ":" + $0.identifierHex,
                    name: $0.name,
                    identifierHex: $0.identifierHex,
                    lastSeen: $0.lastSeen
                )
            }
    }

    // MARK: - Discovery & Pairing Flow

    private func handleDiscoveredDevice(_ device: IOBluetoothDevice) {
        guard let address = device.addressString, !address.isEmpty else { return }
        let normalizedAddress = WiimoteDeviceMatcher.normalizedBluetoothAddress(address)
        let name = device.name ?? ""
        let cod = UInt32(device.classOfDevice)
        let isTrustedCustom = trustedThirdPartyAddresses.contains(normalizedAddress)
        let isKnownWiimote = WiimoteDeviceMatcher.isKnownWiimoteName(
            name,
            includeThirdPartyHeuristics: autoDetectThirdParty
        )
        let isLikelyGamepad = WiimoteDeviceMatcher.isLikelyBluetoothGamepadCoD(cod)

        discoveredBluetoothDevices[normalizedAddress] = device
        upsertNearbyDevice(
            NearbyBluetoothDevice(
                id: normalizedAddress,
                address: address,
                name: name,
                classOfDevice: cod,
                isLikelyGamepad: isLikelyGamepad,
                isKnownWiimote: isKnownWiimote,
                isPaired: device.isPaired(),
                isTrustedThirdParty: isTrustedCustom,
                lastSeen: Date()
            )
        )

        guard isKnownWiimote || isTrustedCustom else { return }

        if device.isPaired() {
            connectPairedDevice(device, name: name.isEmpty ? address : name, address: address)
            return
        }

        if let cooldown = pairingCooldowns[address], cooldown > Date() {
            return
        }
        guard pairingBridge == nil else { return }
        beginPairing(
            device: device,
            name: name.isEmpty ? address : name,
            address: address,
            isThirdParty: isTrustedCustom || !WiimoteDeviceMatcher.isOfficialWiimoteName(name)
        )
    }

    private func upsertNearbyDevice(_ item: NearbyBluetoothDevice) {
        if let index = nearbyDevices.firstIndex(where: { $0.id == item.id }) {
            nearbyDevices[index] = item
        } else {
            nearbyDevices.append(item)
        }
        sortNearbyDevices()
    }

    private func refreshNearbyDevicesList() {
        nearbyDevices = nearbyDevices.map { item in
            let bt = discoveredBluetoothDevices[item.id] ?? IOBluetoothDevice(addressString: item.address)
            return NearbyBluetoothDevice(
                id: item.id,
                address: item.address,
                name: bt?.name ?? item.name,
                classOfDevice: item.classOfDevice,
                isLikelyGamepad: item.isLikelyGamepad,
                isKnownWiimote: item.isKnownWiimote,
                isPaired: bt?.isPaired() ?? item.isPaired,
                isTrustedThirdParty: trustedThirdPartyAddresses.contains(item.id),
                lastSeen: item.lastSeen
            )
        }
        sortNearbyDevices()
    }

    private func sortNearbyDevices() {
        nearbyDevices.sort { lhs, rhs in
            if lhs.isKnownWiimote != rhs.isKnownWiimote { return lhs.isKnownWiimote }
            if lhs.isLikelyGamepad != rhs.isLikelyGamepad { return lhs.isLikelyGamepad }
            return lhs.lastSeen > rhs.lastSeen
        }
    }

    private func connectPairedDevice(_ device: IOBluetoothDevice, name: String, address: String) {
        let now = Date()
        if let cooldown = connectionCooldowns[address], cooldown > now {
            return
        }
        connectionCooldowns[address] = now.addingTimeInterval(5)
        stopInquiry(reason: "paired remote found")
        isScanning = false
        diagnostics.append("discovery", "Connecting saved controller \(name).")
        if !device.isConnected() {
            let result = device.openConnection()
            if result != kIOReturnSuccess {
                diagnostics.append("warning", "Open connection returned \(hex(result)).")
            }
        }
        phase = .waitingForHID(name: name)
        scheduleHIDWaitTimeout(name: name, address: address)
        refreshSavedWiimotes()
    }

    private func pinStrategyForAttempt(_ attempt: Int, isThirdParty: Bool) -> WMPairingPINStrategy {
        switch pinMode {
        case .hostAddress:
            return .hostAddress
        case .deviceAddress:
            return .deviceAddress
        case .zeroes:
            return .zeroes
        case .automatic:
            if attempt == 1 { return .hostAddress }
            if attempt == 2 { return .deviceAddress }
            return isThirdParty ? .zeroes : .hostAddress
        }
    }

    private func beginPairing(
        device: IOBluetoothDevice,
        name: String,
        address: String,
        isThirdParty: Bool
    ) {
        stopInquiry(reason: "pairing started")
        isScanning = false
        retryWorkItem?.cancel()
        retryWorkItem = nil

        let attempt = (pairingAttempts[address] ?? 0) + 1
        pairingAttempts[address] = attempt
        let strategy = pinStrategyForAttempt(attempt, isThirdParty: isThirdParty)
        phase = .pairing(name: name, attempt: attempt)
        diagnostics.append("pairing", "Pairing \(name) (attempt \(attempt)).")

        let token = UUID()
        activePairingToken = token
        let bridge = WMPairingBridge(
            device: device,
            pinStrategy: strategy,
            logHandler: { [weak self] message in
                self?.diagnostics.append("pairing", message)
            },
            completion: { [weak self] result, detail in
                self?.finishPairing(
                    token: token,
                    device: device,
                    name: name,
                    address: address,
                    isThirdParty: isThirdParty,
                    result: result,
                    detail: detail
                )
            }
        )
        pairingBridge = bridge

        let startResult = bridge.start()
        if startResult != kIOReturnSuccess {
            finishPairing(
                token: token,
                device: device,
                name: name,
                address: address,
                isThirdParty: isThirdParty,
                result: startResult,
                detail: nil
            )
        }
    }

    private func finishPairing(
        token: UUID,
        device: IOBluetoothDevice,
        name: String,
        address: String,
        isThirdParty: Bool,
        result: IOReturn,
        detail: String?
    ) {
        guard activePairingToken == token else { return }
        activePairingToken = nil
        pairingBridge?.cancel()
        pairingBridge = nil

        if result == kIOReturnSuccess {
            retryWorkItem?.cancel()
            retryWorkItem = nil
            pairingAttempts[address] = nil
            pairingCooldowns[address] = nil
            phase = .waitingForHID(name: name)
            diagnostics.append("success", "Pairing succeeded; waiting for the HID service.")

            if !device.isConnected() {
                let openResult = device.openConnection()
                if openResult != kIOReturnSuccess {
                    diagnostics.append("warning", "Post-pair connection returned \(hex(openResult)).")
                }
            }
            scheduleHIDWaitTimeout(name: name, address: address)
            refreshSavedWiimotes()
            refreshNearbyDevicesList()
            return
        }

        let attempt = pairingAttempts[address] ?? 1
        let maxAttempts = (pinMode == .automatic && isThirdParty) ? 3 : 2
        let explanation = detail?.isEmpty == false ? detail! : hex(result)
        diagnostics.append("error", "Pairing attempt \(attempt) failed: \(explanation).")

        if attempt < maxAttempts {
            pairingCooldowns[address] = Date().addingTimeInterval(2)
            phase = .error("Pairing attempt \(attempt) failed; trying fallback PIN strategy…")

            let retry = DispatchWorkItem { [weak self, weak device] in
                guard let self, let device else { return }
                self.retryWorkItem = nil
                guard self.centralManager?.state == .poweredOn else { return }
                self.beginPairing(device: device, name: name, address: address, isThirdParty: isThirdParty)
            }
            retryWorkItem = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: retry)
        } else {
            retryWorkItem = nil
            pairingAttempts[address] = nil
            pairingCooldowns[address] = Date().addingTimeInterval(25)
            phase = .error("Pairing failed for \(name). Press red SYNC and try again.")
            resumeScanning(after: 3)
        }
    }

    private func cancelPairingWork() {
        retryWorkItem?.cancel()
        retryWorkItem = nil
        hidWaitWorkItem?.cancel()
        hidWaitWorkItem = nil
        hidWaitRecoveryWorkItem?.cancel()
        hidWaitRecoveryWorkItem = nil
        pairingBridge?.cancel()
        pairingBridge = nil
        activePairingToken = nil
    }

    private func scheduleHIDWaitTimeout(name: String, address: String?) {
        hidWaitWorkItem?.cancel()
        hidWaitRecoveryWorkItem?.cancel()
        let countBefore = wiimotes.count
        if let address {
            let recovery = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.hidWaitRecoveryWorkItem = nil
                guard self.wiimotes.count == countBefore else { return }

                let disconnect = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.hidWaitRecoveryWorkItem = nil
                    self.hidWaitWorkItem?.cancel()
                    self.hidWaitWorkItem = nil
                    guard self.wiimotes.count == countBefore else { return }

                    self.sendUnreadyBluetoothDisconnect(name: name, address: address)
                    self.phase = self.wiimotes.isEmpty ? (self.automaticScanning ? .scanning : .idle) : .connected(count: self.wiimotes.count)
                    self.refreshSavedWiimotes()
                    self.resumeScanning(after: 0.75)
                }
                self.hidWaitRecoveryWorkItem = disconnect
                DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: disconnect)
            }
            hidWaitRecoveryWorkItem = recovery
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: recovery)
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hidWaitWorkItem = nil
            self.hidWaitRecoveryWorkItem?.cancel()
            self.hidWaitRecoveryWorkItem = nil
            guard self.wiimotes.count == countBefore else { return }
            self.phase = .error("\(name) paired, but its HID connection did not appear.")
            self.diagnostics.append("warning", "HID service did not appear for \(name) within 10 seconds.")
            self.resumeScanning(after: 1)
        }
        hidWaitWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }

    private func sendUnreadyBluetoothDisconnect(name: String, address: String) {
        guard let device = IOBluetoothDevice(addressString: address) else { return }
        if device.isConnected() {
            let closeResult = device.closeConnection()
            if closeResult == kIOReturnSuccess {
                diagnostics.append("connection", "Closed Bluetooth connection for \(name) after HID timeout.")
            }
        }
    }

    private func resumeScanning(after delay: TimeInterval) {
        guard automaticScanning else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.startScanning()
        }
    }

    private func stopInquiry(reason: String) {
        guard let inquiry else { return }
        inquiryStopReason = reason
        suppressInquiryCompletionUntil = Date().addingTimeInterval(0.75)
        inquiry.stop()
    }

    private func resetInquiryIfNeeded(_ completedInquiry: IOBluetoothDeviceInquiry) {
        if inquiry === completedInquiry {
            inquiry = nil
            isScanning = false
        }
    }

    private func machErrorDescription(_ value: IOReturn) -> String {
        guard let message = mach_error_string(value) else { return "" }
        return String(cString: message)
    }

    private func hex(_ value: IOReturn) -> String {
        String(format: "0x%08X", UInt32(bitPattern: value))
    }
}

// MARK: - CBCentralManagerDelegate

extension WiimoteManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            diagnostics.append("success", "Bluetooth ready.")
            if automaticScanning {
                startScanning()
            } else {
                phase = wiimotes.isEmpty ? .idle : .connected(count: wiimotes.count)
            }
        case .poweredOff:
            stopScanning()
            cancelPairingWork()
            phase = .bluetoothOff
            diagnostics.append("warning", "Bluetooth is turned off.")
        case .unauthorized:
            stopScanning()
            cancelPairingWork()
            phase = .permissionDenied
            diagnostics.append("error", "Bluetooth permission was denied in Privacy & Security.")
        case .unsupported:
            stopScanning()
            cancelPairingWork()
            phase = .error("This Mac does not expose a supported Bluetooth controller.")
        case .resetting:
            stopScanning()
            cancelPairingWork()
            phase = .starting
            diagnostics.append("info", "Bluetooth is resetting.")
        case .unknown:
            phase = .starting
        @unknown default:
            phase = .error("Bluetooth entered an unknown state.")
        }
    }
}

// MARK: - IOBluetoothDeviceInquiryDelegate

extension WiimoteManager: IOBluetoothDeviceInquiryDelegate {
    func deviceInquiryStarted(_ sender: IOBluetoothDeviceInquiry!) {
        isScanning = true
    }

    func deviceInquiryDeviceFound(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) {
        guard let device else { return }
        handleDiscoveredDevice(device)
    }

    func deviceInquiryDeviceNameUpdated(
        _ sender: IOBluetoothDeviceInquiry!,
        device: IOBluetoothDevice!,
        devicesRemaining: UInt32
    ) {
        guard let device else { return }
        handleDiscoveredDevice(device)
    }

    func deviceInquiryComplete(_ sender: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) {
        let now = Date()
        let stopReason = inquiryStopReason
        inquiryStopReason = nil
        let wasRecentlyStopped = suppressInquiryCompletionUntil.map { $0 > now } ?? false
        if let deadline = suppressInquiryCompletionUntil, deadline <= now {
            suppressInquiryCompletionUntil = nil
        }
        isScanning = false

        let benignInvalidAddressCompletion = error == IOReturn(1)
        if error != kIOReturnSuccess,
           !aborted,
           stopReason == nil,
           !wasRecentlyStopped,
           !benignInvalidAddressCompletion {
            diagnostics.append("warning", "Bluetooth inquiry completed with \(hex(error)).")
        }

        if stopReason == nil, (aborted || error != kIOReturnSuccess) {
            resetInquiryIfNeeded(sender)
        }

        guard stopReason == nil,
              automaticScanning,
              pairingBridge == nil,
              wiimotes.count < 4 else {
            return
        }
        sender.clearFoundDevices()
        let resumeDelay: TimeInterval = aborted || wasRecentlyStopped ? 0.75 : 1
        resumeScanning(after: resumeDelay)
    }
}
