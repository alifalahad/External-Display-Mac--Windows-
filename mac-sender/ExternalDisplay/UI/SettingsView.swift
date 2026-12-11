// =============================================================================
// SettingsView.swift — The app's Settings window (⌘,)
// =============================================================================
// The everyday switches, as any Mac app keeps them: the picture's quality,
// what is shared, how this Mac behaves while PCs are connected, and its name.
// =============================================================================

import SwiftUI

struct SettingsView: View {
    @ObservedObject var engine: ScreenCaptureEngine
    @AppStorage("diagnosticsLogging") private var diagnosticsLogging = false
    @State private var nameDraft = ""

    /// The size of a PC's screen when its app does not say one (and of the
    /// screen with one PC at a time)
    static let resolutionPresets: [(String, Int, Int)] = [
        ("1920 × 1080 (Full HD)", 1920, 1080),
        ("1536 × 864", 1536, 864),
        ("1366 × 768", 1366, 768),
        ("2560 × 1440 (QHD)", 2560, 1440),
        ("2560 × 1600", 2560, 1600),
        ("1920 × 1200", 1920, 1200),
    ]

    var body: some View {
        Form {
            Section {
                Picker("Quality", selection: $engine.qualityPreset) {
                    ForEach(QualityPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                .help("Adaptive quality follows the network, up to this preset's limit")
                Toggle("Preview while streaming", isOn: $engine.previewWhileStreaming)
                    .help("The preview copies frames from the GPU; leave it off to save CPU and battery")
            } header: {
                Text("Picture")
            } footer: {
                Text(verbatim: "\(engine.qualityPreset.rawValue): \(engine.qualityPreset.summary)."
                     + (engine.isCapturing ? " Now \(engine.frameRateNote)." : "")
                     + " 120 FPS needs a PC screen at 120 Hz and an encoder that keeps up.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("While PCs are connected") {
                Toggle("Share the clipboard", isOn: $engine.shareClipboard)
                    .help("Copy and paste between the Mac and the PC (text). Off: nothing is shared either way")
                Toggle("Keep this Mac awake", isOn: $engine.keepAwakeForPCs)   // SCREENS.md S5
                    .help("While a PC is connected, this Mac does not go to sleep when idle, also when the PCs only "
                          + "watch" + (KeepAwake.screensStopWhenDisplaySleeps ? ", and its own screen stays on while a PC "
                                       + "shows a screen (the PCs' screens stop while it sleeps). This Mac then does not lock "
                                       + "by itself: lock it (⌃⌘Q) when you leave it." : ".")
                          + " Closing the lid still puts a MacBook to sleep.")
            }

            Section("Screens") {
                if engine.availableDisplays.count > 1 {
                    Picker("Mirror this Mac's", selection: $engine.selectedDisplayIndex) {
                        ForEach(Array(engine.availableDisplays.enumerated()), id: \.offset) { index, display in
                            Text("Display \(display.displayID) — \(display.width) × \(display.height)").tag(index)
                        }
                    }
                    .help("Which display a PC that mirrors this Mac shows")
                }
                Picker("Size for older PC apps", selection: sizeSelection) {
                    ForEach(0..<Self.resolutionPresets.count, id: \.self) { i in
                        Text(Self.resolutionPresets[i].0).tag(i)
                    }
                }
                .help(engine.screenForEachPC ? "For a PC whose app does not say its screen's size. Others get their own size."
                                             : "The size of the screen the PCs show")
            }

            Section {
                TextField("Name shown on PCs", text: $nameDraft, prompt: Text(engine.identity.computerName))
                    .onSubmit { engine.setMacName(nameDraft) }
                Toggle("Detailed log", isOn: $diagnosticsLogging)
                    .onChange(of: diagnosticsLogging) { enabled in
                        Log.diagnosticsEnabled = enabled
                    }
                Button("Show Log in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Log.filePath)])
                }
            } header: {
                Text("This Mac")
            } footer: {
                Text(verbatim: "Press Return to use the name. Empty: the computer's name. PCs tell two Macs with one "
                     + "name apart by this Mac's ID, \(engine.identity.shortTag)….")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { nameDraft = engine.identity.chosenName }
    }

    private var sizeSelection: Binding<Int> {
        Binding(
            get: {
                Self.resolutionPresets.firstIndex { $0.1 == engine.defaultScreenWidth && $0.2 == engine.defaultScreenHeight } ?? 0
            },
            set: { index in
                engine.defaultScreenWidth = Self.resolutionPresets[index].1
                engine.defaultScreenHeight = Self.resolutionPresets[index].2
            })
    }
}
