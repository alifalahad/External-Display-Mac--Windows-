// =============================================================================
// PasswordPairing.swift — A new PC pairs with this Mac's password
// =============================================================================
// The Mac's user sets a password (Settings); a new PC then picks the Mac in
// its list and types it, as for a Wi-Fi network, with nothing to click on the
// Mac. The password never crosses the network, and nothing that does lets
// anyone test guesses: the two sides run CPace (a password-authenticated key
// exchange) inside the handshake of SecureChannel.swift:
//
//   w   = PBKDF2-SHA256(password, "EXDP/2 password" ‖ Mac ID)     the verifier
//   G   = a point made from w and the handshake's transcript TH   (P256Map)
//   Win → Mac  PASSWORD_SHARE  A = x(a·G)      a, b: random, new each time
//   Mac → Win  PASSWORD_SHARE  B = x(b·G)
//   K   = x(a·b·G)
//   TH' = SHA-256("EXDP/2 password" ‖ TH ‖ A ‖ B)
//   the session's keys from Z ‖ K with TH'; then PAIR_CONFIRM / PAIR_ACCEPT
//
// Someone who listens, pretends to be the Mac or pretends to be the PC learns
// at most whether one guess was right, once per attempt; the Mac counts wrong
// ones (PasswordGate). Both sides then hold a pairing key as after any
// pairing: the password is asked for once.
//
// The Mac keeps only the verifier (access-password.json, 0600, beside the
// pairings), never the password itself.
// =============================================================================

import Foundation
import CommonCrypto
import CryptoKit

enum PasswordPairing {
    static let iterations: UInt32 = 200_000
    static let shareSize = 32
    static let minLength = 6
    static let maxLength = 64
    private static let label = Data("EXDP/2 password".utf8)
    private static let dst = Data("EXDP/2-password-P256_XMD:SHA-256_SSWU_NU_".utf8)

    /// As both sides use it: no spaces around, one form of every letter (é)
    static func normalized(_ password: String) -> String {
        password.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    /// Why a password will not do, for the window; nil: it will
    static func problem(with password: String) -> String? {
        let count = normalized(password).count
        if count < minLength { return "At least \(minLength) characters." }
        if count > maxLength { return "At most \(maxLength) characters." }
        return nil
    }

    /// w: what the Mac keeps (200,000 rounds: a tenth of a second)
    static func verifier(password: String, macId: Data) -> Data {
        let text = Array(normalized(password).utf8CString.dropLast())   // CChar, without the final 0
        let salt = [UInt8](label + macId)
        var out = [UInt8](repeating: 0, count: 32)
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), text, text.count, salt, salt.count,
                             CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &out, out.count)
        return Data(out)
    }

    /// G for one handshake: 65 bytes
    static func generator(verifier: Data, transcriptHash: Data) -> Data {
        P256Map.point(verifier + transcriptHash, dst: dst)
    }

    /// One side's share: x(secret · G)
    static func share(_ secret: P256.KeyAgreement.PrivateKey, generator: Data) throws -> Data {
        try KeySchedule.sharedSecret(privateKey: secret, peerPublicKey: generator)
    }

    /// K: x(secret · the other side's point). Throws when `peerShare` is no point of the curve.
    static func agree(_ secret: P256.KeyAgreement.PrivateKey, peerShare: Data) throws -> Data {
        guard peerShare.count == shareSize,
              let point = try? P256.KeyAgreement.PublicKey(compressedRepresentation: Data([2]) + peerShare) else {
            throw SecureChannelError.badPublicKey   // either y: the result's x is the same
        }
        let secret = try secret.sharedSecretFromKeyAgreement(with: point)
        return secret.withUnsafeBytes { Data($0) }
    }

    static func transcriptHash(_ transcript: Data, pcShare: Data, macShare: Data) -> Data {
        var hasher = SHA256()
        hasher.update(data: label)
        hasher.update(data: transcript)
        hasher.update(data: pcShare)
        hasher.update(data: macShare)
        return Data(hasher.finalize())
    }

    /// The session's keys: only a side that used the right password derives the same ones
    static func keys(sharedSecret: Data, agreed: Data, transcript: Data, pcShare: Data, macShare: Data) -> SessionKeys {
        KeySchedule.derive(sharedSecret: sharedSecret, pairingKey: agreed,
                           transcriptHash: transcriptHash(transcript, pcShare: pcShare, macShare: macShare))
    }
}

// ── Wrong passwords ─────────────────────────────────────────────────────────

/// How many wrong passwords this Mac takes, from all PCs together (a device
/// may change its address). Pure, unit-tested. Each wrong one is one guess:
/// five, then none is taken for a minute, then five again, then five minutes,
/// and so on up to an hour. A right one, or a day's peace, starts afresh.
struct PasswordGate: Equatable {
    static let tries = 5
    static let pauses: [Double] = [60, 300, 900, 3600]

    private(set) var wrong = 0            // since the last pause
    private(set) var round = 0            // pauses so far
    private(set) var closedUntil: Double?
    private var lastWrong: Double = -.infinity

    /// Seconds until passwords are taken again; 0: now
    func wait(now: Double) -> Double { max(0, (closedUntil ?? now) - now) }

    /// A wrong password. True when this one closed the gate.
    mutating func failed(now: Double) -> Bool {
        if now - lastWrong > 86_400 { self = PasswordGate() }
        lastWrong = now
        wrong += 1
        guard wrong >= Self.tries else { return false }
        closedUntil = now + Self.pauses[min(round, Self.pauses.count - 1)]
        round += 1
        wrong = 0
        return true
    }

    /// A right one, or a new password set
    mutating func reset() { self = PasswordGate() }
}

// ── The password of this Mac ────────────────────────────────────────────────

final class AccessPassword: ObservableObject {
    /// When it was set; nil: none is (main thread)
    @Published private(set) var setAt: Date?

    private struct Stored: Codable {
        var version = 1
        var verifier: Data
        var setAt: Date
    }

    private let fileURL: URL
    private let macId: Data
    private let lock = NSLock()
    private var stored: Stored?

    init(directory: URL, macId: Data) {
        self.macId = macId
        fileURL = directory.appendingPathComponent("access-password.json")
        if let data = try? Data(contentsOf: fileURL), let stored = try? JSONDecoder().decode(Stored.self, from: data),
           stored.version == 1, stored.verifier.count == 32 {
            self.stored = stored
            setAt = stored.setAt
        }
    }

    /// What a PC's password is checked with; nil: no password, new PCs need the code (any thread)
    var verifier: Data? {
        lock.lock()
        defer { lock.unlock() }
        return stored?.verifier
    }

    /// Main thread. False: too short or too long (PasswordPairing.problem).
    @discardableResult
    func set(_ password: String) -> Bool {
        guard PasswordPairing.problem(with: password) == nil else { return false }
        let new = Stored(verifier: PasswordPairing.verifier(password: password, macId: macId), setAt: Date())
        lock.lock()
        stored = new
        lock.unlock()
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(new)
            FileManager.default.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            Log.error(.pairing, "Saving the password failed: \(error.localizedDescription)")
        }
        setAt = new.setAt
        Log.info(.pairing, "A password is set: new PCs pair with it")
        SecurityLog.record("Password set on the Mac: new PCs may pair with it")
        return true
    }

    /// Main thread. New PCs need the code and a click on the Mac again; paired ones stay paired.
    func remove() {
        lock.lock()
        let had = stored != nil
        stored = nil
        lock.unlock()
        guard had else { return }
        try? FileManager.default.removeItem(at: fileURL)
        setAt = nil
        Log.info(.pairing, "The password is removed: new PCs need the code")
        SecurityLog.record("Password removed on the Mac: new PCs need the code")
    }
}
