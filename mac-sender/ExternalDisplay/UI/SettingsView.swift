// =============================================================================
// SettingsView.swift — The app's Settings window (⌘,)
// =============================================================================
// The everyday switches, as any Mac app keeps them: this Mac's name and
// password as PCs use them, other networks, the picture's quality, and how
// this Mac behaves while PCs are connected.
// =============================================================================

import SwiftUI

struct SettingsView: View {
    @ObservedObject var engine: ScreenCaptureEngine
    @AppStorage("diagnosticsLogging") private var diagnosticsLogging = false
    @State private var nameDraft = ""
    @State private var settingPassword = false
    @State private var removingPassword = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $nameDraft, prompt: Text(engine.identity.computerName))
                    .focused($nameFocused)
                    .onSubmit { engine.setMacName(nameDraft) }
                    .onChange(of: nameFocused) { focused in
                        if !focused { engine.setMacName(nameDraft) }   // leaving the field saves it too
                    }
                    .help("What PCs list this Mac as. Empty: the computer's name")
                LabeledContent("Password") {
                    HStack {
                        Text(verbatim: engine.password.setAt.map { "set " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "none")
                            .foregroundStyle(.secondary)
                        Button(engine.password.setAt == nil ? "Set…" : "Change…") { settingPassword = true }
                        if engine.password.setAt != nil {
                            Button("Remove…") { removingPassword = true }
                        }
                    }
                }
            } header: {
                Text("This Mac on your PCs")
            } footer: {
                note(engine.password.setAt == nil
                     ? "With a password, a new PC connects like to a Wi-Fi network: pick this Mac there, type the password. "
                       + "Without one, it pairs with a code shown here."
                     : "A new PC asks for the password once. PCs that are paired already connect without it. To rename a PC: "
                       + "the ⋯ beside its screen, or PCs → Paired PCs….")
            }

            Section {
                LabeledContent("Another Wi-Fi or the internet") {
                    if let address = LocalAddresses.tailnet() {
                        Text(verbatim: "ready · \(address)").foregroundStyle(.secondary).textSelection(.enabled)
                    } else if let app = LocalAddresses.tailscaleApp() {
                        Button("Open Tailscale…") { NSWorkspace.shared.open(app) }
                    } else {
                        Link("Get Tailscale…", destination: URL(string: "https://tailscale.com/download")!)
                    }
                }
            } header: {
                Text("From other networks")
            } footer: {
                note(LocalAddresses.tailnet() != nil
                     ? "PCs signed in to the same Tailscale account list this Mac by its name, wherever they are, and "
                       + "connect with its password."
                     : LocalAddresses.tailscaleApp() != nil
                     ? "Tailscale is installed but not connected: open it and sign in, with the same account as on the PC."
                     : "PCs on this Wi-Fi find this Mac by themselves. For any other network, install Tailscale (free for "
                       + "personal use) on this Mac and on the PC, and sign in to both with the same account: the PC then "
                       + "lists this Mac by its name wherever it is, and connects with its password.")
            }

            Section {
                Picker("Quality", selection: $engine.qualityPreset.later()) {
                    ForEach(QualityPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                .help("Adaptive quality follows the network, up to this preset's limit. 120 FPS needs a PC screen at 120 Hz")
                Toggle("Sharp text", isOn: $engine.sharpText.later())
                    .help("Each PC's screen is drawn as Retina and sent at the PC's own pixels, which it shows 1:1. "
                          + "The encoder then has the PC's pixels to do: on an M2 about 3 ms more a frame at 1920 × 1080. "
                          + "Off: one pixel a point, which the PC stretches")
                Toggle("Preview while streaming", isOn: $engine.previewWhileStreaming.later())
                    .help("The preview copies frames from the GPU; leave it off to save CPU and battery")
            } header: {
                Text("Picture")
            } footer: {
                note("\(engine.qualityPreset.rawValue): \(engine.qualityPreset.summary)."
                     + (engine.isCapturing && !engine.screens.isEmpty ? " Now \(engine.frameRateNote)." : "")
                     + (engine.sharpNote.isEmpty ? "" : " Sharp text waits: \(engine.sharpNote)."))
            }

            Section("While PCs are connected") {
                Picker("Several PCs", selection: $engine.screenForEachPC.later()) {
                    Text("A screen for each").tag(true)
                    Text("One at a time").tag(false)
                }
                .help("A screen for each: up to \(ScreenPlan.maxScreens) PCs at once. One at a time: the others wait (Enter "
                      + "on a PC moves the display there). Changing it reconnects the PCs.")
                if engine.availableDisplays.count > 1 {
                    Picker("Mirror this Mac's", selection: $engine.selectedDisplayIndex.later()) {
                        ForEach(Array(engine.availableDisplays.enumerated()), id: \.offset) { index, display in
                            Text("Display \(display.displayID) — \(display.width) × \(display.height)").tag(index)
                        }
                    }
                    .help("Which display a PC that mirrors this Mac shows")
                }
                Toggle("Share the clipboard", isOn: $engine.shareClipboard.later())
                    .help("Copy and paste between the Mac and the PC (text). Off: nothing is shared either way")
                Toggle("Keep this Mac awake", isOn: $engine.keepAwakeForPCs.later())   // SCREENS.md S5
                    .help("While a PC is connected, this Mac does not go to sleep when idle, also when the PCs only "
                          + "watch" + (KeepAwake.screensStopWhenDisplaySleeps ? ", and its own screen stays on while a PC "
                                       + "shows a screen (the PCs' screens stop while it sleeps). This Mac then does not lock "
                                       + "by itself: lock it (⌃⌘Q) when you leave it." : ".")
                          + " Closing the lid still puts a MacBook to sleep.")
            }

            Section {
                HStack {
                    Toggle("Detailed log", isOn: $diagnosticsLogging)
                        .onChange(of: diagnosticsLogging) { enabled in
                            Log.diagnosticsEnabled = enabled
                        }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Log.filePath)])
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { nameDraft = engine.identity.chosenName }
        .sheet(isPresented: $settingPassword) {
            PasswordSheet(isChange: engine.password.setAt != nil) { engine.setPassword($0) }
        }
        .confirmationDialog("Remove the password?", isPresented: $removingPassword) {
            Button("Remove", role: .destructive) { engine.removePassword() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("New PCs then need the code this Mac shows. PCs that are paired stay paired.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Password for new PCs": typed in sight, as a Wi-Fi network's is — it is
/// told to others anyway, and a slip would lock them out
struct PasswordSheet: View {
    var isChange = false
    let save: (String) -> Bool
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let problem = PasswordPairing.problem(with: text)
        VStack(alignment: .leading, spacing: 12) {
            Text(isChange ? "New password" : "Password for new PCs")
                .font(.headline)
            TextField("Password", text: $text)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .onSubmit { if problem == nil { finish() } }
            Text(text.isEmpty ? "At least \(PasswordPairing.minLength) characters. Whoever knows it can use this Mac from their "
                 + "PC, so choose one nobody would guess. This Mac cannot show it again."
                 : problem ?? "Type this password on the PC when it asks.")
                .font(.callout)
                .foregroundStyle(text.isEmpty || problem == nil ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { finish() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func finish() {
        if save(text) { dismiss() }
    }
}
