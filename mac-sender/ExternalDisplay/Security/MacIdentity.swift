// =============================================================================
// MacIdentity.swift — This Mac as PCs see it (DEVICES.md D2)
// =============================================================================
// A random ID, created once, and the name chosen in the app ("Name shown on
// PCs"; the computer's name until then). Neither is secret: both are
// announced on the network (Bonjour TXT record) and sent in the handshake,
// where the transcript hash covers them. The ID lets a PC tell two Macs with
// the same name apart, and recognise this Mac after it was renamed.
//
// Stored next to the pairings (AppInstance.dataDirectory): identity.json.
// =============================================================================

import Foundation
import Security

final class MacIdentity: ObservableObject {
    /// 16 random bytes
    let id: Data
    /// The computer's name (or "… (copy 2)"): used while no name was chosen
    let computerName: String
    /// What the user typed; "" = the computer's name
    @Published private(set) var chosenName: String

    var name: String { chosenName.isEmpty ? computerName : chosenName }
    var idHex: String { id.map { String(format: "%02x", $0) }.joined() }
    /// For telling devices with the same name apart, e.g. "3f2a"
    var shortTag: String { String(idHex.prefix(4)) }

    private let fileURL: URL

    private struct Stored: Codable {
        var id: String
        var name: String
    }

    init(directory: URL, computerName: String) {
        self.computerName = computerName
        fileURL = directory.appendingPathComponent("identity.json")
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode(Stored.self, from: data),
           let id = Self.idFromHex(stored.id) {
            self.id = id
            chosenName = DeviceName.sanitized(stored.name)
        } else {
            var bytes = Data(count: HandshakeExtension.macIdSize)
            let status = bytes.withUnsafeMutableBytes {
                SecRandomCopyBytes(kSecRandomDefault, HandshakeExtension.macIdSize, $0.baseAddress!)
            }
            if status != errSecSuccess {
                bytes = Data((0..<HandshakeExtension.macIdSize).map { _ in UInt8.random(in: 0...255) })
            }
            id = bytes
            chosenName = ""
            if FileManager.default.fileExists(atPath: fileURL.path) {
                Log.warning(.pairing, "identity.json could not be read — this Mac gets a new ID")
            }
            save()
        }
        Log.info(.pairing, "This Mac is '\(name)' (ID \(shortTag)…)")
    }

    /// Main thread. Returns the name now in use (the computer's name for "").
    @discardableResult
    func setName(_ text: String) -> String {
        var clean = DeviceName.sanitized(text)
        if clean == computerName { clean = "" }   // follows the computer's name again
        guard clean != chosenName else { return name }
        chosenName = clean
        save()
        Log.info(.pairing, "This Mac is now shown on PCs as '\(name)'")
        return name
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Stored(id: idHex, name: chosenName))
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            Log.error(.pairing, "Saving identity.json failed: \(error.localizedDescription)")
        }
    }

    /// Exactly 32 hex digits
    static func idFromHex(_ hex: String) -> Data? {
        guard hex.count == HandshakeExtension.macIdSize * 2, hex.allSatisfy(\.isHexDigit) else { return nil }
        var bytes = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }
}
