// =============================================================================
// BenchStubs.swift — What the app's Protocol.swift needs from files the bench
// does not compile (screens-bench control compiles the app's input code)
// =============================================================================

import Foundation

/// The bench never pairs: only the two rights Protocol.swift reads
struct DevicePermissions {
    var control = true
    var clipboard = true
}

/// The handshake's key size (Security/SecureChannel.swift; the bench never connects)
enum KeySchedule {
    static let publicKeySize = 65
}
