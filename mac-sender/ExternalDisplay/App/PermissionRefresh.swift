// =============================================================================
// PermissionRefresh.swift — After an update, macOS's permissions as good as new
// =============================================================================
// macOS remembers Accessibility and Screen Recording by the app's signature. A
// version signed another way (1.1.0 and older were signed ad hoc: a new
// signature with every build) stays listed in System Settings, switched on,
// but is no longer allowed: users had to remove the app there and add it
// again. When this app finds itself new (another code than at its last start)
// and a permission is not in effect, it resets that permission's entry of its
// own (tccutil, no password), so that macOS asks again and one switch allows
// it. Signed with one certificate from version to version
// (packaging/mac/make-app.sh), an update keeps both: nothing is reset then.
// Run from Xcode (no app bundle) it does nothing: tools/sign-dev-build.sh keeps
// those builds' signature the same instead.
// =============================================================================

import Foundation
import ApplicationServices
import CoreGraphics
import Security

enum PermissionRefresh {
    static let lastCodeKey = "lastLaunchedCode"

    /// The permissions (tccutil's names) whose entries to reset: the app's code
    /// changed since its last start (or was never noted: 1.1.0 and older), and
    /// that permission is not in effect. Pure.
    static func servicesToReset(lastCode: String?, code: String, accessibility: Bool, screenRecording: Bool) -> [String] {
        guard !code.isEmpty, lastCode != code else { return [] }
        return (accessibility ? [] : ["Accessibility"]) + (screenRecording ? [] : ["ScreenCapture"])
    }

    /// At launch, before anything asks for a permission
    static func afterUpdate() {
        guard let bundleID = Bundle.main.bundleIdentifier, Bundle.main.bundleURL.pathExtension == "app",
              let code = codeHash() else { return }
        let defaults = UserDefaults.standard
        let last = defaults.string(forKey: lastCodeKey)
        defaults.set(code, forKey: lastCodeKey)
        let services = servicesToReset(lastCode: last, code: code, accessibility: AXIsProcessTrusted(),
                                       screenRecording: CGPreflightScreenCaptureAccess())
        guard !services.isEmpty else { return }
        for service in services {
            let status = reset(service, of: bundleID)
            Log.info(.app, "This version is new to macOS: its \(service) entry, if any, was reset (tccutil \(status)); "
                     + "macOS asks for it again and one switch allows it")
        }
    }

    /// This app's code now: its signature's hash (another build, another hash)
    static func codeHash() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, [], &info) == errSecSuccess,
              let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
        return unique.map { String(format: "%02x", $0) }.joined()
    }

    /// `tccutil reset <service> <bundle ID>`: its exit status (0: done)
    private static func reset(_ service: String, of bundleID: String) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", service, bundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}
