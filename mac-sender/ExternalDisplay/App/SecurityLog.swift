// =============================================================================
// SecurityLog.swift — The short record of security events (DEVICES.md D9)
// =============================================================================
// ~/Library/Logs/ExternalDisplay/security.log (security-2.log for a second
// copy): one line per event, 256 KB at most (then security.log.1). 🔍 → Show
// Security Events opens it. sender.log has its own line for each (mirror: the
// line goes there too, as [Security], where sender.log had none).
//
//   pairing opened and closed · paired · a pairing turned down or failed ·
//   refused (an unknown PC while pairing is closed, a PC that did not prove
//   its key, a connection that broke the protocol, an address that failed too
//   often) · connected · asked, allowed, not now · forgotten · permissions ·
//   the display moved, kept, back
//
// Names and addresses only: never keys, codes, clipboard text or keystrokes.
// What a stranger can repeat as often as it likes (refusals) is written at
// most once a minute per address, with the number held back meanwhile.
// =============================================================================

import AppKit

enum SecurityLog {
    static let maxFileBytes: UInt64 = 256 * 1024

    static var filePath: String { state.file.url.path }

    /// One event
    static func record(_ text: String, mirror: Bool = false) {
        state.write(text, mirror: mirror)
    }

    /// An event a stranger could repeat endlessly: at most once per `seconds` for `key`
    static func record(every seconds: Double, key: String, _ text: String, mirror: Bool = false) {
        guard let held = state.allow(key: key, interval: seconds) else { return }
        state.write(held > 0 ? "\(text) (and \(held) more like it before)" : text, mirror: mirror)
    }

    /// Waits until every line so far is in the file (tests, the loopback report)
    static func flush() {
        state.queue.sync {}
    }

    /// Opens the record in the app that shows logs (Console)
    static func show() {
        flush()
        NSWorkspace.shared.open(URL(fileURLWithPath: filePath))
    }

    private static let state = SecurityLogState(
        url: URL(fileURLWithPath: Log.filePath).deletingLastPathComponent()
            .appendingPathComponent(AppInstance.securityLogFileName),
        maxBytes: maxFileBytes)
}

/// The file and the rate limits (one queue writes; tests make their own)
final class SecurityLogState: @unchecked Sendable {
    static let maxKeys = 256

    let file: RotatingFile
    let queue = DispatchQueue(label: "com.externaldisplay.security-log", qos: .utility)
    private let lock = NSLock()
    private var limits: [String: (last: TimeInterval, held: Int)] = [:]
    private let formatter: DateFormatter
    private let clock: () -> TimeInterval

    init(url: URL, maxBytes: UInt64, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        file = RotatingFile(url: url, maxBytes: maxBytes)
        formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        self.clock = clock
    }

    func write(_ text: String, mirror: Bool = false) {
        let clean = text.replacingOccurrences(of: "\n", with: " ")
        if mirror { Log.info(.security, clean) }
        let line = "\(formatter.string(from: Date()))  \(clean)\n"
        queue.async { [file] in file.append(line) }
    }

    /// nil: held back (counted); otherwise how many were held back since the last one
    func allow(key: String, interval: TimeInterval) -> Int? {
        let now = clock()
        lock.lock()
        defer { lock.unlock() }
        if let entry = limits[key], now - entry.last < interval {
            limits[key] = (entry.last, entry.held + 1)
            return nil
        }
        if limits.count >= Self.maxKeys {   // a flood from many addresses: forget the old ones
            limits = limits.filter { now - $0.value.last < interval }
            if limits.count >= Self.maxKeys { limits.removeAll() }
        }
        let held = limits[key]?.held ?? 0
        limits[key] = (now, 0)
        return held
    }

    var trackedKeys: Int {
        lock.lock()
        defer { lock.unlock() }
        return limits.count
    }
}
