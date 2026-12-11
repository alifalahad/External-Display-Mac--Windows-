// =============================================================================
// PairingRequestView.swift — Approve a new Windows receiver
// =============================================================================
// Shows the verification code both sides derived from the handshake, large,
// with the PC's name and address and what to do (DEVICES.md D5). The user
// types the code on that PC; "Pair" unlocks only after the PC confirmed it,
// so a device the user isn't pairing (or someone in the middle) can't get in.
// "Not my PC" turns the request down (and counts as a failed attempt).
// Names come from the network: shown verbatim, never as Markdown.
// =============================================================================

import SwiftUI

struct PairingRequestView: View {
    let request: PairingRequest
    let onPair: () -> Void
    let onNotMine: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            PulsingIcon(systemName: request.windowsConfirmed ? "checkmark.shield.fill" : "key.fill",
                        tint: request.windowsConfirmed ? .green : .accentColor, size: 44)

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Pair “\(request.deviceName)”?")
                    .font(.headline)
                Text(verbatim: "A PC at \(request.deviceAddress) wants to show this Mac's display.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if request.nameTaken {   // DEVICES.md D8
                    Text(verbatim: "A paired PC already has this name: this is another PC. "
                         + "Rename one of them on the PC (F7) to tell them apart.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text(request.windowsConfirmed
                     ? "That PC typed the right code. Click Pair if it is your PC."
                     : "Type this code on that PC, then click Pair here.")
                    .font(.callout)
                Text("Did not start this? Click Not my PC.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(Self.grouped(request.verificationCode))
                .font(.system(size: 40, weight: .bold, design: .monospaced))
                .foregroundStyle(request.windowsConfirmed ? .green : .primary)
                .accessibilityLabel("Verification code \(request.verificationCode)")
                .textSelection(.disabled)

            VStack(spacing: 6) {
                Button("Pair", action: onPair)
                    .buttonStyle(.borderedProminent)
                    .disabled(!request.windowsConfirmed)
                    .help(request.windowsConfirmed ? "Trust this PC" : "Waiting for the code on the PC")
                Button("Not my PC", role: .destructive, action: onNotMine)
                    .buttonStyle(.bordered)
                    .help("Turn this request down")
            }
            .frame(minWidth: 96)
        }
        .padding(.vertical, 4)
        .padding(.trailing, 14)
        .padding(.leading, 4)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill((request.windowsConfirmed ? Color.green : .accentColor).opacity(0.10)))
    }

    /// "123456" → "123 456" (easier to read and type)
    static func grouped(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }
}
