// =============================================================================
// AppInstance.swift — This copy of the app: its data folder, port and log
// =============================================================================
// Normally one copy runs. For testing "two Macs" with one (DEVICES.md D2), a
// second copy starts with --instance=2 (tools/second-mac.sh). It gets its own
// ID and name (MacIdentity), its own pairings, TCP port and log file, so the
// PC sees and pairs with it as with another Mac.
//
//   copy   data folder                                        TCP port  log (and security events, D9)
//   1      ~/Library/Application Support/ExternalDisplay      9876      sender.log    security.log
//   2      …/ExternalDisplay/instance-2                       9886      sender-2.log  security-2.log
//   n      …/ExternalDisplay/instance-n                       9876+10·(n−1)
// =============================================================================

import Foundation

enum AppInstance {
    /// 1 unless started with --instance=n (2…9) or EXDP_INSTANCE=n
    static let number = number(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)

    static var dataDirectory: URL { dataDirectory(for: number) }
    static var tcpPort: UInt16 { tcpPort(for: number) }
    static var logFileName: String { logFileName(for: number) }
    static var securityLogFileName: String { securityLogFileName(for: number) }
    /// The computer's name; "… (copy 2)" for a second copy
    static var computerName: String { computerName(base: Host.current().localizedName ?? "Mac", for: number) }

    /// CFBundleShortVersionString of the packaged app; "dev" when run from Xcode
    static var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let clean = DeviceName.sanitized(version, maxBytes: HandshakeExtension.maxVersionBytes)
        return clean.isEmpty ? "dev" : clean
    }

    // ── For any copy (tests) ────────────────────────────────────────────────

    static func number(arguments: [String], environment: [String: String]) -> Int {
        let fromArgument = arguments.first { $0.hasPrefix("--instance=") }
            .flatMap { Int($0.dropFirst("--instance=".count)) }
        let n = fromArgument ?? environment["EXDP_INSTANCE"].flatMap { Int($0) } ?? 1
        return (1...9).contains(n) ? n : 1
    }

    static func dataDirectory(for n: Int) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ExternalDisplay", isDirectory: true)
        return n == 1 ? base : base.appendingPathComponent("instance-\(n)", isDirectory: true)
    }

    static func tcpPort(for n: Int) -> UInt16 { ProtocolConstants.tcpPort + UInt16((n - 1) * 10) }

    static func logFileName(for n: Int) -> String { n == 1 ? "sender.log" : "sender-\(n).log" }

    static func securityLogFileName(for n: Int) -> String { n == 1 ? "security.log" : "security-\(n).log" }

    static func computerName(base: String, for n: Int) -> String {
        let suffix = n == 1 ? "" : " (copy \(n))"
        let name = DeviceName.sanitized(base, maxBytes: HandshakeExtension.maxNameBytes - suffix.utf8.count)
        return (name.isEmpty ? "Mac" : name) + suffix
    }
}
