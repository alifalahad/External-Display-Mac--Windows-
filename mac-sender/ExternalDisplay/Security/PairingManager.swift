// =============================================================================
// PairingManager.swift — Paired receivers and pairing approval (protocol v2)
// =============================================================================
// Pairing (see SecureChannel.swift):
//   1. While pairing is open ("Pair a new PC…", DEVICES.md D5) an unknown
//      receiver connects → a request appears in the app with the 6-digit
//      verification code both sides derived from the handshake.
//   2. The user types the code on Windows. Windows refuses a wrong code; a
//      right one is confirmed to the Mac (HMAC over the handshake).
//   3. The user clicks "Pair" here. Only now is the receiver trusted.
// The pairing key is derived on both sides — it never crosses the network.
//
// Per PC (DEVICES.md D6): a name chosen on the Mac, the last connection, and
// what it may do (DevicePermissions). Pairings from before D6 load with
// today's behaviour: mouse, keyboard and clipboard allowed, it connects on its
// own. An older app reading the file ignores the new fields.
//
// Storage: ~/Library/Application Support/ExternalDisplay/pairings-v2.json,
// owner-only (0600). The Keychain would be the choice for a signed release
// build; ad-hoc signed development builds get a Keychain prompt after every
// rebuild (see docs/SECURITY.md). Version 1 pairings are deleted: their keys
// were sent over the network in plaintext.
// =============================================================================

import Foundation

/// What a paired PC may do (DEVICES.md D6). The defaults are the behaviour
/// before D6, also for pairings stored then.
struct DevicePermissions: Codable, Equatable {
    var control = true                 // its mouse and keyboard reach the Mac; off: view only
    var clipboard = true               // clipboard text, both ways
    var connectsOnItsOwn = true        // off: the Mac asks each time it connects
    var askBeforeTakingDisplay = false // the Mac asks before the display moves to it (D4)
    var showsMacScreen = false         // it shows this Mac's own screen, not one of its own (SCREENS.md S2)
    var askBeforeTakingControl = false // F9 on it: the Mac asks before the mouse and keyboard move to it (SCREENS.md S3)
    var watchesOthers = false          // it may watch the other PCs' screens and this Mac's own (SCREENS.md S4)

    init(control: Bool = true, clipboard: Bool = true, connectsOnItsOwn: Bool = true,
         askBeforeTakingDisplay: Bool = false, showsMacScreen: Bool = false, askBeforeTakingControl: Bool = false,
         watchesOthers: Bool = false) {
        self.control = control
        self.clipboard = clipboard
        self.connectsOnItsOwn = connectsOnItsOwn
        self.askBeforeTakingDisplay = askBeforeTakingDisplay
        self.showsMacScreen = showsMacScreen
        self.askBeforeTakingControl = askBeforeTakingControl
        self.watchesOthers = watchesOthers
    }

    /// A key a later version adds is missing in this one's file: its default
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DevicePermissions()
        control = try c.decodeIfPresent(Bool.self, forKey: .control) ?? defaults.control
        clipboard = try c.decodeIfPresent(Bool.self, forKey: .clipboard) ?? defaults.clipboard
        connectsOnItsOwn = try c.decodeIfPresent(Bool.self, forKey: .connectsOnItsOwn) ?? defaults.connectsOnItsOwn
        askBeforeTakingDisplay = try c.decodeIfPresent(Bool.self, forKey: .askBeforeTakingDisplay)
            ?? defaults.askBeforeTakingDisplay
        showsMacScreen = try c.decodeIfPresent(Bool.self, forKey: .showsMacScreen) ?? defaults.showsMacScreen
        askBeforeTakingControl = try c.decodeIfPresent(Bool.self, forKey: .askBeforeTakingControl)
            ?? defaults.askBeforeTakingControl
        watchesOthers = try c.decodeIfPresent(Bool.self, forKey: .watchesOthers) ?? defaults.watchesOthers
    }

    /// "mouse and keyboard, clipboard" / "view only" — for notices and the log
    var summary: String {
        var parts: [String] = [!control ? "view only"
                               : askBeforeTakingControl ? "mouse and keyboard (F9 asks first)" : "mouse and keyboard"]
        if clipboard { parts.append("clipboard") }
        if watchesOthers { parts.append("may watch other screens") }
        return parts.joined(separator: ", ")
    }
}

/// A pairing waiting for the user (UI state)
struct PairingRequest: Equatable {
    let deviceId: String
    let deviceName: String
    let deviceAddress: String        // where the request comes from (DEVICES.md D2)
    let verificationCode: String     // shown to the user only, never logged
    var windowsConfirmed: Bool       // Windows entered the right code
    var nameTaken = false            // D8: a paired PC already has this name
}

final class PairingManager: ObservableObject {

    // ── Published state (main thread) ───────────────────────────────────────

    /// The pairing the user is asked to approve (nil when none)
    @Published private(set) var request: PairingRequest?

    /// Paired receivers, for the UI (name, id, date)
    @Published private(set) var pairedDevices: [PairedDeviceInfo] = []

    struct PairedDeviceInfo: Identifiable, Equatable {
        let id: String
        let name: String                     // shown: the name chosen on the Mac, else the PC's own
        let pcName: String                   // what the PC calls itself
        let pairedAt: Date
        var lastConnected: Date?
        var permissions: DevicePermissions
        /// The name, with a short tag from the ID when two PCs share it
        var label: String = ""

        init(id: String, name: String, pairedAt: Date, pcName: String? = nil, lastConnected: Date? = nil,
             permissions: DevicePermissions = DevicePermissions(), label: String = "") {
            self.id = id
            self.name = name
            self.pcName = pcName ?? name
            self.pairedAt = pairedAt
            self.lastConnected = lastConnected
            self.permissions = permissions
            self.label = label
        }
    }

    /// Called on the main thread when the user approves or rejects `request`
    var onDecision: ((_ deviceId: String, _ approved: Bool) -> Void)?

    // ── Storage ─────────────────────────────────────────────────────────────

    private struct StoredDevice: Codable {
        var name: String                     // what the PC calls itself (kept up to date)
        let pairingKey: Data                 // 32 bytes, derived during pairing
        let pairedAt: Date
        var localName: String?               // D6: chosen on the Mac
        var lastConnected: Date?             // D6
        var permissions = DevicePermissions()   // D6

        init(name: String, pairingKey: Data, pairedAt: Date, localName: String? = nil,
             lastConnected: Date? = nil, permissions: DevicePermissions = DevicePermissions()) {
            self.name = name
            self.pairingKey = pairingKey
            self.pairedAt = pairedAt
            self.localName = localName
            self.lastConnected = lastConnected
            self.permissions = permissions
        }

        /// Pairings stored before D6 have only name, key and date
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            pairingKey = try c.decode(Data.self, forKey: .pairingKey)
            pairedAt = try c.decode(Date.self, forKey: .pairedAt)
            localName = try c.decodeIfPresent(String.self, forKey: .localName)
            lastConnected = try c.decodeIfPresent(Date.self, forKey: .lastConnected)
            permissions = try c.decodeIfPresent(DevicePermissions.self, forKey: .permissions) ?? DevicePermissions()
        }

        var shownName: String { localName ?? name }
    }

    private var devices: [String: StoredDevice] = [:]   // keyed by device ID
    private let lock = NSLock()                          // devices: network queue + main
    private let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ExternalDisplay", isDirectory: true)
        removeLegacyPairings()
        load()
        Log.info(.pairing, "Loaded \(devices.count) paired receiver(s)")
    }

    // ── Queries (any thread) ────────────────────────────────────────────────

    func pairingKey(for deviceId: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return deviceId.isEmpty ? nil : devices[deviceId]?.pairingKey
    }

    /// How many PCs are paired now (the published list follows a moment later)
    var pairedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return devices.count
    }

    /// What this paired PC may do (D6); nil when it is not paired
    func permissions(for deviceId: String) -> DevicePermissions? {
        lock.lock()
        defer { lock.unlock() }
        return devices[deviceId]?.permissions
    }

    /// The name the Mac shows for it: chosen on the Mac, else its own
    func shownName(for deviceId: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return devices[deviceId]?.shownName
    }

    /// What the PC calls itself
    func pairedName(for deviceId: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return devices[deviceId]?.name
    }

    /// D8: the name the Mac shows for a PC, with the tag of the Paired PCs list
    /// when another paired PC has the same name ("Office PC · 3f2a"); a PC that
    /// is not paired yet keeps its own name, tagged when a paired PC has it.
    /// At most 63 bytes: it also goes to other PCs (DISPLAY_STATE).
    func label(for deviceId: String, name: String) -> String {
        lock.lock()
        let shown = devices[deviceId]?.shownName ?? name
        let clash = devices.contains { $0.key != deviceId && $0.value.shownName.lowercased() == shown.lowercased() }
        lock.unlock()
        return Self.tagged(shown, deviceId: deviceId, clash: clash)
    }

    // ── Pairing requests (network queue → main) ─────────────────────────────

    func beginRequest(deviceId: String, deviceName: String, address: String, verificationCode: String) {
        lock.lock()
        let taken = devices.contains { $0.key != deviceId && $0.value.shownName.lowercased() == deviceName.lowercased() }
        lock.unlock()
        let request = PairingRequest(deviceId: deviceId, deviceName: deviceName, deviceAddress: address,
                                     verificationCode: verificationCode, windowsConfirmed: false, nameTaken: taken)
        DispatchQueue.main.async { [weak self] in self?.request = request }
        Log.info(.pairing, "Pairing request from '\(deviceName)' at \(address) — waiting for the code on Windows")
    }

    func markWindowsConfirmed(deviceId: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, var current = self.request, current.deviceId == deviceId else { return }
            current.windowsConfirmed = true
            self.request = current
        }
        Log.info(.pairing, "Windows entered the correct verification code — waiting for approval")
    }

    func cancelRequest() {
        DispatchQueue.main.async { [weak self] in self?.request = nil }
    }

    // ── User decision (main thread) ─────────────────────────────────────────

    func approve() {
        guard let current = request, current.windowsConfirmed else { return }
        request = nil
        onDecision?(current.deviceId, true)
    }

    func reject() {
        guard let current = request else { return }
        request = nil
        onDecision?(current.deviceId, false)
    }

    // ── Storing pairings ────────────────────────────────────────────────────

    func savePairing(deviceId: String, deviceName: String, pairingKey: Data) {
        lock.lock()
        // Paired again under the same device ID: its name and permissions stay
        let before = devices[deviceId]
        devices[deviceId] = StoredDevice(name: deviceName, pairingKey: pairingKey, pairedAt: Date(),
                                         localName: before?.localName, lastConnected: Date(),
                                         permissions: before?.permissions ?? DevicePermissions())
        lock.unlock()
        save()
        Log.info(.pairing, "Paired with '\(deviceName)'")
    }

    /// A paired PC connected with another name (only after it authenticated)
    func updateName(deviceId: String, name: String) {
        lock.lock()
        guard let stored = devices[deviceId], stored.name != name, !name.isEmpty else {
            lock.unlock()
            return
        }
        var renamed = stored
        renamed.name = name
        devices[deviceId] = renamed
        lock.unlock()
        save()
        Log.info(.pairing, "'\(stored.name)' now calls itself '\(name)'")
    }

    // ── What each PC may do (DEVICES.md D6) ─────────────────────────────────

    /// Any thread; saved at once
    func setPermissions(_ permissions: DevicePermissions, for deviceId: String) {
        lock.lock()
        guard var stored = devices[deviceId], stored.permissions != permissions else {
            lock.unlock()
            return
        }
        stored.permissions = permissions
        devices[deviceId] = stored
        lock.unlock()
        save()
        let what = permissions.summary + (permissions.connectsOnItsOwn ? "" : "; asked each time it connects")
            + (permissions.askBeforeTakingDisplay ? "; asked before it takes the display" : "")
        Log.info(.pairing, "'\(stored.shownName)' may now use: \(what)")
        SecurityLog.record("Permissions changed: ‘\(stored.shownName)’ may use \(what)")
    }

    /// The name the Mac shows for this PC. Empty: the PC's own name again.
    func rename(deviceId: String, to name: String) {
        let chosen = DeviceName.sanitized(name)
        lock.lock()
        guard var stored = devices[deviceId] else {
            lock.unlock()
            return
        }
        stored.localName = chosen.isEmpty || chosen == stored.name ? nil : chosen
        devices[deviceId] = stored
        lock.unlock()
        save()
        Log.info(.pairing, "'\(stored.name)' is shown as '\(stored.shownName)'")
    }

    /// It connected (authenticated and allowed) just now
    func markConnected(deviceId: String) {
        lock.lock()
        guard var stored = devices[deviceId] else {
            lock.unlock()
            return
        }
        stored.lastConnected = Date()
        devices[deviceId] = stored
        lock.unlock()
        save()
    }

    /// Forget a receiver: it must pair again
    /// why: for the security record (D9), e.g. "on the Mac"
    func unpair(deviceId: String, why: String = "on the Mac") {
        lock.lock()
        let removed = devices.removeValue(forKey: deviceId)
        lock.unlock()
        if let removed {
            save()
            Log.info(.pairing, "Forgot '\(removed.shownName)'")
            SecurityLog.record("Forgotten \(why): ‘\(removed.shownName)’")
        }
    }

    // ── Persistence ─────────────────────────────────────────────────────────

    private var storeURL: URL { directory.appendingPathComponent("pairings-v2.json") }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([String: StoredDevice].self, from: data) else {
            publishDeviceList()
            return
        }
        lock.lock()
        devices = decoded.filter { $0.value.pairingKey.count == 32 }
        lock.unlock()
        publishDeviceList()
    }

    private func save() {
        lock.lock()
        let snapshot = devices
        lock.unlock()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            // Created owner-only before any key is written into it
            FileManager.default.createFile(atPath: storeURL.path, contents: nil,
                                           attributes: [.posixPermissions: 0o600])
            try data.write(to: storeURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storeURL.path)
        } catch {
            Log.error(.pairing, "Saving pairings failed: \(error.localizedDescription)")
        }
        publishDeviceList()
    }

    private func publishDeviceList() {
        lock.lock()
        let list = Self.labelled(devices.map {
            PairedDeviceInfo(id: $0.key, name: $0.value.shownName, pairedAt: $0.value.pairedAt, pcName: $0.value.name,
                             lastConnected: $0.value.lastConnected, permissions: $0.value.permissions)
        }).sorted { $0.pairedAt > $1.pairedAt }
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.pairedDevices = list }
    }

    /// Two PCs with the same name get the first characters of their IDs
    /// ("Office PC · 3f2a"), so the right one can be forgotten
    static func labelled(_ list: [PairedDeviceInfo]) -> [PairedDeviceInfo] {
        var count: [String: Int] = [:]
        for device in list { count[device.name.lowercased(), default: 0] += 1 }
        return list.map { device in
            var labelled = device
            labelled.label = tagged(device.name, deviceId: device.id, clash: count[device.name.lowercased(), default: 0] > 1)
            return labelled
        }
    }

    /// "Office PC · 3f2a": the start of the device ID, when the name is not enough
    static func tagged(_ name: String, deviceId: String, clash: Bool) -> String {
        let tag = String(deviceId.filter { $0.isHexDigit }.prefix(4)).lowercased()
        guard clash, !tag.isEmpty else { return name }
        let suffix = " · \(tag)"
        return DeviceName.sanitized(name, maxBytes: HandshakeExtension.maxNameBytes - suffix.utf8.count) + suffix
    }

    private func removeLegacyPairings() {
        let legacy = directory.appendingPathComponent("paired_devices.json")
        if FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.removeItem(at: legacy)
            Log.warning(.pairing, "Removed protocol v1 pairings (their keys were sent unencrypted) — pair again")
        }
    }
}
