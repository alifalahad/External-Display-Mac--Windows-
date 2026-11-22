// =============================================================================
// Log.swift — Structured, leveled logging (Phase 19)
// =============================================================================
// Two sinks:
//   - Unified logging (os.Logger), subsystem "com.externaldisplay.sender":
//       log stream --predicate 'subsystem == "com.externaldisplay.sender"' --level debug
//   - ~/Library/Logs/ExternalDisplay/sender.log (5 MB at most, then it becomes
//     sender.log.1: also while the app runs, so nothing can fill the disk, D9)
//
//   Log.info(.net, "Connected to \(peer)")
//   Log.every(1, key: "udp-drop", .warning, .net, "dropping packets")   // hot paths
//
// Messages are built only when their level is enabled (@autoclosure).
// Never log secrets: no pairing keys, no verification codes, no clipboard text.
// =============================================================================

import Foundation
import os

enum LogLevel: Int, Comparable, CaseIterable {
    case trace, debug, info, warning, error, critical

    static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }

    var name: String {
        switch self {
        case .trace: return "TRACE"
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .warning: return "WARN"
        case .error: return "ERROR"
        case .critical: return "CRIT"
        }
    }

    var osLogType: OSLogType {
        switch self {
        case .trace, .debug: return .debug
        case .info: return .info
        case .warning: return .default
        case .error: return .error
        case .critical: return .fault
        }
    }
}

enum LogCategory: String, CaseIterable {
    case app = "App", capture = "Capture", encoder = "Encoder", net = "Net"
    case pairing = "Pairing", input = "Input", clipboard = "Clipboard"
    case display = "Display", quality = "Quality", perf = "Perf"
    case security = "Security"   // the lines of SecurityLog (D9)
}

enum Log {
    static let subsystem = "com.externaldisplay.sender"

    /// Diagnostics mode (persisted): DEBUG detail instead of INFO
    static var diagnosticsEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "diagnosticsLogging") }
        set {
            UserDefaults.standard.set(newValue, forKey: "diagnosticsLogging")
            minimumLevel = newValue ? .debug : .info
        }
    }

    private static let state = LogState()
    private(set) static var minimumLevel: LogLevel {
        get { state.level }
        set { state.level = newValue }
    }

    static var filePath: String { state.fileURL.path }

    static func isEnabled(_ level: LogLevel) -> Bool { level >= minimumLevel }

    static func trace(_ c: LogCategory, _ m: @autoclosure () -> String) { write(.trace, c, m) }
    static func debug(_ c: LogCategory, _ m: @autoclosure () -> String) { write(.debug, c, m) }
    static func info(_ c: LogCategory, _ m: @autoclosure () -> String) { write(.info, c, m) }
    static func warning(_ c: LogCategory, _ m: @autoclosure () -> String) { write(.warning, c, m) }
    static func error(_ c: LogCategory, _ m: @autoclosure () -> String) { write(.error, c, m) }
    static func critical(_ c: LogCategory, _ m: @autoclosure () -> String) { write(.critical, c, m) }

    /// At most one line per `seconds` for `key` (per-frame / per-packet paths)
    static func every(_ seconds: Double, key: String, _ level: LogLevel, _ c: LogCategory,
                      _ m: @autoclosure () -> String) {
        guard isEnabled(level), state.shouldLog(key: key, interval: seconds) else { return }
        write(level, c, m)
    }

    private static func write(_ level: LogLevel, _ category: LogCategory, _ message: () -> String) {
        guard isEnabled(level) else { return }
        let text = message()
        state.logger(for: category).log(level: level.osLogType, "\(text, privacy: .public)")
        state.appendToFile(level: level, category: category, text: text)
    }
}

/// Mutable logging state behind a lock (loggers, file, rate limits)
private final class LogState: @unchecked Sendable {
    static let maxFileBytes: UInt64 = 5 * 1024 * 1024
    /// Rate-limit keys kept at most (keys can name addresses: a flood from many
    /// addresses must not grow this without end, D9)
    static let maxKeys = 1024

    private let lock = NSLock()
    private var loggers: [LogCategory: Logger] = [:]
    private var lastLogged: [String: TimeInterval] = [:]
    private var _level: LogLevel
    private let fileQueue = DispatchQueue(label: "com.externaldisplay.log", qos: .utility)
    private let file: RotatingFile
    let fileURL: URL
    private let formatter: DateFormatter

    init() {
        _level = UserDefaults.standard.bool(forKey: "diagnosticsLogging") ? .debug : .info
        let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/ExternalDisplay", isDirectory: true)
        fileURL = logs.appendingPathComponent(AppInstance.logFileName)   // sender-2.log for a second copy
        formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        file = RotatingFile(url: fileURL, maxBytes: Self.maxFileBytes)
    }

    var level: LogLevel {
        get { lock.lock(); defer { lock.unlock() }; return _level }
        set { lock.lock(); _level = newValue; lock.unlock() }
    }

    func logger(for category: LogCategory) -> Logger {
        lock.lock()
        defer { lock.unlock() }
        if let existing = loggers[category] { return existing }
        let created = Logger(subsystem: Log.subsystem, category: category.rawValue)
        loggers[category] = created
        return created
    }

    func shouldLog(key: String, interval: TimeInterval) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        if let last = lastLogged[key], now - last < interval { return false }
        if lastLogged.count >= Self.maxKeys {
            lastLogged = lastLogged.filter { now - $0.value < 300 }   // no interval is longer
            if lastLogged.count >= Self.maxKeys { lastLogged.removeAll() }
        }
        lastLogged[key] = now
        return true
    }

    func appendToFile(level: LogLevel, category: LogCategory, text: String) {
        let line = "\(formatter.string(from: Date())) \(level.name.padding(toLength: 5, withPad: " ", startingAt: 0)) [\(category.rawValue)] \(text)\n"
        fileQueue.async { [file] in
            file.append(line)
        }
    }
}

/// A log file that never grows past maxBytes: it then becomes "<name>.1"
/// (replacing the one before) and a new one starts, also while the app runs.
/// Not thread-safe: one queue writes (DEVICES.md D9).
final class RotatingFile {
    let url: URL
    let maxBytes: UInt64
    private var handle: FileHandle?
    private var size: UInt64 = 0

    init(url: URL, maxBytes: UInt64) {
        self.url = url
        self.maxBytes = maxBytes
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64 ?? 0
        if existing > maxBytes { rotate() } else { open() }
    }

    deinit { try? handle?.close() }

    var previousURL: URL { url.appendingPathExtension("1") }

    /// A line that would take the file past maxBytes starts the next one
    /// (the newest lines are always in the file itself)
    func append(_ line: String) {
        let data = Data(line.utf8)
        if size > 0 && size + UInt64(data.count) > maxBytes { rotate() }
        guard let handle else { return }
        handle.write(data)
        size += UInt64(data.count)
    }

    private func open() {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        size = handle?.seekToEndOfFile() ?? 0
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: previousURL)
        try? FileManager.default.moveItem(at: url, to: previousURL)
        open()
    }
}
