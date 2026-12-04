// =============================================================================
// BenchLog.swift — The app's Log, for screens-bench
// =============================================================================
// screens-bench compiles the app's encoder (VideoEncoder.swift), which logs
// through `Log`. This stands in for App/Log.swift, so the bench never writes
// to the app's sender.log: warnings and errors go to stderr and into the
// results (BenchLog.take()), the rest is dropped.
// =============================================================================

import Foundation

enum LogLevel: Int, Comparable {
    case trace, debug, info, warning, error, critical
    static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }
}

enum LogCategory: String {
    case app = "App", capture = "Capture", encoder = "Encoder", net = "Net"
    case pairing = "Pairing", input = "Input", clipboard = "Clipboard"
    case display = "Display", quality = "Quality", perf = "Perf", security = "Security"
}

enum Log {
    static func trace(_ c: LogCategory, _ m: @autoclosure () -> String) {}
    static func debug(_ c: LogCategory, _ m: @autoclosure () -> String) {}
    static func info(_ c: LogCategory, _ m: @autoclosure () -> String) {}
    static func warning(_ c: LogCategory, _ m: @autoclosure () -> String) { BenchLog.add("WARN", c, m()) }
    static func error(_ c: LogCategory, _ m: @autoclosure () -> String) { BenchLog.add("ERROR", c, m()) }
    static func critical(_ c: LogCategory, _ m: @autoclosure () -> String) { BenchLog.add("CRITICAL", c, m()) }
    static func every(_ seconds: Double, key: String, _ level: LogLevel, _ c: LogCategory,
                      _ m: @autoclosure () -> String) {
        if level >= .warning { BenchLog.add(level == .warning ? "WARN" : "ERROR", c, m()) }
    }
}

/// The app's warnings and errors while the bench ran
enum BenchLog {
    private static let lock = NSLock()
    private static var lines: [String] = []

    static func add(_ level: String, _ c: LogCategory, _ text: String) {
        let line = "\(level) [\(c.rawValue)] \(text)"
        FileHandle.standardError.write(Data((line + "\n").utf8))
        lock.lock()
        if lines.count < 200 { lines.append(line) }
        lock.unlock()
    }

    /// Lines since the last call
    static func take() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let taken = lines
        lines = []
        return taken
    }
}
