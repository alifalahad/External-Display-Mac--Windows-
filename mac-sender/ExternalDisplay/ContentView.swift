// =============================================================================
// ContentView.swift — Main UI for the Mac sender
// =============================================================================
// Start/stop sharing, the screens the PCs show (SCREENS.md S2: a screen for
// each PC, or one PC at a time), a preview, and real-time statistics.
// SCREENS.md S5: the list of screens is the hub — each screen's numbers, who
// has the mouse and keyboard, who watches, the encoder's load, and per screen
// Move the front window here, Give the mouse and keyboard, Show in Displays
// settings, Stop this screen; and whether the Mac stays awake for its PCs.
// =============================================================================

import SwiftUI
import ScreenCaptureKit

struct ContentView: View {
    @ObservedObject var engine: ScreenCaptureEngine         // owned by the app (D6: two windows)
    @Environment(\.openWindow) private var openWindow
    @AppStorage("diagnosticsLogging") private var diagnosticsLogging = false

    // The size of a PC's screen when its app does not say one (and of the
    // screen with one PC at a time)
    private let resolutionPresets: [(String, Int, Int)] = [
        ("1920×1080 (Full HD)", 1920, 1080),
        ("1536×864", 1536, 864),
        ("1366×768", 1366, 768),
        ("2560×1440 (QHD)", 2560, 1440),
        ("2560×1600", 2560, 1600),
        ("1920×1200", 1920, 1200),
    ]
    @State private var editingName = false     // "Name shown on PCs" (DEVICES.md D2)
    @State private var nameDraft = ""
    @State private var stopping: ScreenInfo?   // S5: "Stop this screen?" asked

    var body: some View {
        VStack(spacing: 0) {
            // ── Toolbar ─────────────────────────────────────────────────────
            toolbar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)

            Divider()

            // ── The screens the PCs show (SCREENS.md S2) ────────────────────
            screensBar
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // ── Preview ─────────────────────────────────────────────────────
            preview
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // ── Quality, privacy and diagnostics controls ───────────────────
            controlsBar
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // ── Stats Bar ───────────────────────────────────────────────────
            statsBar
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial)
        }
        .frame(minWidth: 800, minHeight: 600)
        .task {
            await engine.refreshDisplays()
        }
        .onAppear {
            // D8: a second start of the app shows this window, also after it was closed
            let open = openWindow
            SingleInstance.openMainWindow = { open(id: ExternalDisplayApp.mainWindowId) }
        }
    }

    // ── Controls (Phase 18) ─────────────────────────────────────────────────

    /// Two rows: the quality, then sharing and devices. In one row, at the
    /// window's minimum width SwiftUI squeezed the texts to a letter per line.
    private var controlsBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            qualityRow
            devicesRow
        }
    }

    private var qualityRow: some View {
        HStack(spacing: 14) {
            Text("Quality")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Quality", selection: $engine.qualityPreset) {
                ForEach(QualityPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 320)
            .help("Adaptive quality follows the network, up to this preset's limit")
            Text(engine.qualityPreset.summary)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if engine.isCapturing {
                // What runs now, and why (docs/SMOOTHNESS.md, step 7)
                Text("now " + engine.frameRateNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("120 FPS needs the High preset, a PC screen at 120 Hz or more, and an encoder that keeps up at this size")
            }

            Spacer(minLength: 0)
        }
    }

    private var devicesRow: some View {
        HStack(spacing: 14) {
            Toggle("Share clipboard", isOn: $engine.shareClipboard)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption)
                .fixedSize()
                .help("Copy and paste between the Mac and the PC (text). Off: nothing is shared either way")

            Toggle("Preview while streaming", isOn: $engine.previewWhileStreaming)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption)
                .fixedSize()
                .help("The preview copies frames from the GPU; leave it off to save CPU and battery")

            Toggle("Keep the Mac awake for its PCs", isOn: $engine.keepAwakeForPCs)   // SCREENS.md S5
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption)
                .fixedSize()
                .help("While a PC is connected, this Mac does not go to sleep when idle, also when the PCs only "
                      + "watch" + (KeepAwake.screensStopWhenDisplaySleeps ? ", and its own screen stays on while a PC "
                                   + "shows a screen (the PCs' screens stop while it sleeps). This Mac then does not lock "
                                   + "by itself: lock it (⌃⌘Q) when you leave it." : ".")
                      + " Closing the lid still puts a MacBook to sleep.")

            Spacer(minLength: 8)

            Button {
                nameDraft = engine.identity.chosenName.isEmpty ? engine.identity.computerName
                                                               : engine.identity.chosenName
                editingName = true
            } label: {
                Label(engine.identity.name, systemImage: "laptopcomputer")
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.borderless)
            .frame(maxWidth: 220, alignment: .trailing)   // a long name gives way, never the other controls
            .help("The name PCs show for this Mac. Click to change it.")
            .popover(isPresented: $editingName, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Name shown on PCs")
                        .font(.headline)
                    TextField(engine.identity.computerName, text: $nameDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 280)
                        .onSubmit {
                            engine.setMacName(nameDraft)
                            editingName = false
                        }
                    Text("Empty: the computer's name. PCs tell two Macs with the same name apart by "
                         + "this Mac's ID, \(engine.identity.shortTag)….")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 280, alignment: .leading)
                    HStack {
                        Spacer()
                        Button("Cancel") { editingName = false }
                        Button("Save") {
                            engine.setMacName(nameDraft)
                            editingName = false
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(14)
            }

            // DEVICES.md D5: unknown PCs pair only after this
            Button {
                if engine.sender.pairingStatus.open {
                    engine.sender.closePairing()
                } else {
                    engine.sender.openPairing()
                }
            } label: {
                if engine.sender.pairingStatus.open {
                    Label("Pairing open", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.caption)
                } else {
                    Label("Pair a new PC…", systemImage: "plus.circle")
                        .font(.caption)
                }
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .help(engine.sender.pairingStatus.open
                  ? "A new PC may pair now. Click to close pairing."
                  : "Let a new PC pair: open for 2 minutes, or until one PC is paired")

            Menu {
                Button("Paired PCs…") { openWindow(id: PairedPCsView.windowId) }
                Button("Pair a new PC…") { engine.sender.openPairing() }
                Divider()
                Button("Security Events…") { SecurityLog.show() }
            } label: {
                Label("Paired PCs (\(engine.pairingManager.pairedDevices.count))", systemImage: "lock.laptopcomputer")
                    .font(.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Receivers that may connect without a new pairing, and what each may do")

            Menu {
                Toggle("Diagnostics logging (more detail)", isOn: $diagnosticsLogging)
                Button("Show Log in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Log.filePath)])
                }
                Button("Show Security Events") { SecurityLog.show() }
            } label: {
                Image(systemName: "doc.text.magnifyingglass")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Logs: \(Log.filePath)")
            .onChange(of: diagnosticsLogging) { enabled in
                Log.diagnosticsEnabled = enabled
            }
        }
    }

    // ── Screens (SCREENS.md S2) ─────────────────────────────────────────────

    private var screensBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Image(systemName: engine.screens.isEmpty ? "rectangle.on.rectangle" : "display.2")
                    .font(.title3)
                    .foregroundStyle(engine.screens.isEmpty ? .secondary : Color.green)
                Picker("Screens", selection: $engine.screenForEachPC) {
                    Text("A screen for each PC").tag(true)
                    Text("One PC at a time").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 330)
                .help("A screen for each PC: every PC that connects gets a screen of its own, up to "
                      + "\(ScreenPlan.maxScreens). One PC at a time: the others wait (Enter on a PC moves the "
                      + "display there). Changing it reconnects the PCs.")
                Spacer(minLength: 8)
                Picker("Size:", selection: sizeSelection) {
                    ForEach(0..<resolutionPresets.count, id: \.self) { i in
                        Text(resolutionPresets[i].0).tag(i)
                    }
                }
                .frame(maxWidth: 260)
                .help(engine.screenForEachPC
                      ? "For a PC whose app does not say its screen's size. A PC that says it gets its own size."
                      : "The size of the screen the PCs show")
            }
            if engine.screens.isEmpty {
                Text(verbatim: engine.isCapturing
                     ? "No PC shows a screen yet. On a PC, start the receiver and choose ‘\(engine.identity.name)’."
                     : "Press Start: then every PC that connects gets "
                       + (engine.screenForEachPC ? "a screen of its own." : "the screen, one PC at a time."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                hubSummary   // S5
                ForEach(engine.screens) { screen in
                    ScreenRowView(screen: screen,
                                  moveHere: { engine.moveFrontWindow(to: screen) },
                                  giveControl: { engine.giveControl(to: screen) },
                                  showSettings: { engine.showDisplaySettings() },
                                  stop: { stopping = screen })
                }
                if let move = engine.lastWindowMove { windowMoveLine(move) }
                Text("Arrange the screens in System Settings → Displays. One PC uses the mouse and keyboard; "
                     + "the others watch, and F9 on one of them asks for them. F6 on a PC that may watch other "
                     + "screens (Paired PCs) shows another PC's screen or this Mac's. Each screen's ⋯ menu, and "
                     + "this app's menu in the menu bar, move the front window there.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .confirmationDialog(stopping.map { $0.id == WatchPolicy.macScreenKey ? "Stop showing this Mac's screen?"
                                                                             : "Stop ‘\($0.name)’'s screen?" } ?? "",
                            isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } })) {
            Button("Stop", role: .destructive) {
                if let screen = stopping { engine.stopScreen(screen) }
                stopping = nil
            }
            Button("Cancel", role: .cancel) { stopping = nil }
        } message: {
            Text(stopping?.id == WatchPolicy.macScreenKey
                 ? "The PCs that watch it show their own screens again."
                 : "Its windows come to this Mac's screen, and the PC is disconnected until its user connects again (Enter).")
        }
    }

    /// S5: "2 of 4 screens · encoder up to 47 % · this Mac stays awake for its PCs"
    private var hubSummary: some View {
        let pcScreens = engine.screens.filter { $0.id != WatchPolicy.macScreenKey }.count
        let load = ScreenPlan.load(screens: engine.screens.map { ($0.width, $0.height, $0.fps) })
        var parts = ["\(pcScreens) of \(engine.screenForEachPC ? ScreenPlan.maxScreens : 1) screen"
                     + (engine.screenForEachPC && ScreenPlan.maxScreens != 1 ? "s" : ""),
                     "encoder up to \(Int((load * 100).rounded())) %"]
        if engine.keepingAwake.display {
            parts.append("this Mac and its screen stay awake for its PCs")
        } else if engine.keepingAwake.system {
            parts.append("this Mac stays awake for its PCs")
        } else if !engine.keepAwakeForPCs {
            parts.append("this Mac may sleep when idle (Keep awake is off)")
        }
        return HStack(spacing: 6) {
            Text(verbatim: parts.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(load > 1 ? Color.orange : .secondary)
                .help("The encoder carries every screen at its frame rate: up to 100 % without slowing down (measured on "
                      + "an M2). Keep the Mac awake: while a PC is connected the Mac does not sleep when idle.")
            if engine.onBattery && engine.keepingAwake.system {
                Label("On battery: staying awake drains it", systemImage: "battery.25")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    /// S5: what the last "Move the front window" did
    private func windowMoveLine(_ move: ScreenCaptureEngine.WindowMoveNote) -> some View {
        let text: String
        switch move.outcome {
        case .moved(let app): text = "Moved \(app)'s front window to ‘\(move.screen)’."
        case .noWindow: text = "No window to move: click the window you want first, then choose Move again."
        case .notAllowed: text = "Moving windows needs Accessibility for this app (System Settings → Privacy & Security)."
        case .refused(let app): text = "\(app) did not let its window move (a full-screen window, or a fixed one)."
        }
        let moved: Bool
        if case .moved = move.outcome { moved = true } else { moved = false }
        return Label(text, systemImage: moved ? "macwindow.on.rectangle" : "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(moved ? Color.secondary : Color.orange)
            .id(move.id)
    }

    /// The size picker shows the engine's default size
    private var sizeSelection: Binding<Int> {
        Binding(
            get: {
                resolutionPresets.firstIndex { $0.1 == engine.defaultScreenWidth && $0.2 == engine.defaultScreenHeight } ?? 0
            },
            set: { index in
                engine.defaultScreenWidth = resolutionPresets[index].1
                engine.defaultScreenHeight = resolutionPresets[index].2
            })
    }

    // ── Toolbar ─────────────────────────────────────────────────────────────

    private var toolbar: some View {
        HStack(spacing: 12) {
            // App icon
            Image(systemName: "display")
                .font(.title2)
                .foregroundStyle(.secondary)

            Text(AppInstance.number == 1 ? "External Display" : "External Display — copy \(AppInstance.number)")
                .font(.headline)

            Spacer()

            // This Mac's own display, for a PC set to show it (Paired PCs)
            if engine.availableDisplays.isEmpty {
                Text(engine.errorMessage != nil ? "No permission" : "Loading displays…")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            } else {
                Picker("This Mac's screen:", selection: $engine.selectedDisplayIndex) {
                    ForEach(
                        Array(engine.availableDisplays.enumerated()),
                        id: \.offset
                    ) { index, display in
                        Text("Display \(display.displayID) — \(display.width)×\(display.height)")
                            .tag(index)
                    }
                }
                .frame(maxWidth: 320)
                .help("What a PC set to show this Mac's screen shows (Paired PCs)")
            }

            // Refresh displays
            Button {
                Task { await engine.refreshDisplays() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(engine.isCapturing)
            .help("Refresh available displays")

            Divider()
                .frame(height: 20)

            // Start / Stop — disabled when no displays found
            Button {
                Task {
                    if engine.isCapturing {
                        engine.stopCapture()
                    } else {
                        await engine.startCapture()
                    }
                }
            } label: {
                Label(
                    engine.isCapturing ? "Stop" : "Start",
                    systemImage: engine.isCapturing ? "stop.circle.fill" : "play.circle.fill"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(engine.isCapturing ? .red : .accentColor)
            .disabled(!engine.isCapturing && engine.availableDisplays.isEmpty)
            .help(engine.isCapturing ? "Stop sharing: the PCs disconnect and their screens go"
                                     : "Share this Mac: PCs connect, pair, and get screens")
        }
    }

    // ── Preview ─────────────────────────────────────────────────────────────

    private var preview: some View {
        GeometryReader { geometry in
            if let frame = engine.capturedFrame {
                Image(decorative: frame, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(
                        width: geometry.size.width,
                        height: geometry.size.height
                    )
            } else {
                Color(nsColor: .windowBackgroundColor)
                    .overlay {
                        VStack(spacing: 16) {
                            if engine.availableDisplays.isEmpty && engine.errorMessage != nil {
                                // Permission denied state
                                Image(systemName: "lock.shield")
                                    .font(.system(size: 48))
                                    .foregroundStyle(.orange)

                                Text("Screen Recording Permission Required")
                                    .font(.headline)

                                Text("Open System Settings → Privacy & Security → Screen Recording\nand enable access for this app, then click ↺ Refresh.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 420)

                                Button("Open Privacy Settings") {
                                    NSWorkspace.shared.open(
                                        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
                                    )
                                }
                                .buttonStyle(.borderedProminent)

                            } else if engine.availableDisplays.isEmpty {
                                Image(systemName: "display")
                                    .font(.system(size: 48))
                                    .foregroundStyle(.tertiary)
                                Text("Looking for displays…")
                                    .foregroundStyle(.secondary)

                            } else if engine.previewPaused {
                                Image(systemName: "leaf")
                                    .font(.system(size: 48))
                                    .foregroundStyle(.green.opacity(0.6))
                                Text("Preview paused while streaming — saves battery")
                                    .foregroundStyle(.secondary)
                                Text("The picture is on the Windows display. Turn on “Preview while streaming” to see it here.")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)

                            } else if engine.isCapturing && !engine.screens.isEmpty {
                                ProgressView()
                                Text("Waiting for frames…")
                                    .foregroundStyle(.secondary)

                            } else if engine.isCapturing {
                                Image(systemName: "display.2")
                                    .font(.system(size: 48))
                                    .foregroundStyle(.green.opacity(0.6))
                                Text(verbatim: "Waiting for PCs — on a PC, start the receiver and choose ‘\(engine.identity.name)’")
                                    .foregroundStyle(.secondary)
                                Text("Each PC that connects gets a screen; arrange them in System Settings → Displays")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)

                            } else {
                                Image(systemName: "display.2")
                                    .font(.system(size: 48))
                                    .foregroundStyle(.tertiary)
                                Text("Press Start to share this Mac with your PCs")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
            }
        }
    }

    // ── Stats Bar ───────────────────────────────────────────────────────────

    private var statsBar: some View {
        VStack(spacing: 4) {
            // Row 1: Capture stats (refreshed once per second)
            HStack(spacing: 16) {
                if engine.isCapturing {
                    Circle()
                        .fill(.red)
                        .frame(width: 8, height: 8)

                    statItem("Capture", String(format: "%.1f FPS", engine.stats.fps))
                    statItem("Latency", latencyText(engine.stats.latency))
                    statItem("Resolution",
                        "\(Int(engine.stats.resolution.width))×\(Int(engine.stats.resolution.height))")
                    statItem("Frames", "\(engine.stats.totalFrames)")
                    statItem("Uptime", String(format: "%.0fs", engine.stats.uptime))
                } else {
                    Text("Idle")
                        .foregroundStyle(.secondary)
                        .font(.system(.caption, design: .monospaced))
                }
                Spacer()
            }

            // Row 2: Encoder stats (when encoding)
            if engine.isEncoding {
                HStack(spacing: 16) {
                    Image(systemName: "cpu")
                        .foregroundStyle(engine.encoderStats.isHardwareAccelerated ? .green : .orange)
                        .font(.caption)

                    statItem("H.264",
                        engine.encoderStats.isHardwareAccelerated ? "HW" : "SW")
                    statItem("Encode", String(format: "%.1f FPS", engine.encoderStats.encodedFps))
                    statItem("Latency", latencyText(engine.encoderStats.latency))
                    statItem("Bitrate",
                        String(format: "%.1f / %.0f Mbps", engine.encoderStats.outputBitrateMbps,
                               engine.encoderStats.targetBitrateMbps))
                    statItem("Keyframes", "\(engine.encoderStats.keyframes)")

                    Spacer()
                }
            }

            // Row 3: Network status
            if engine.isCapturing {
                HStack(spacing: 16) {
                    let senderState = engine.sender.state
                    Image(systemName: senderState.isStreaming ? "wifi" : "wifi.slash")
                        .foregroundStyle(senderState.isStreaming ? .green : .secondary)
                        .font(.caption)

                    statItem("Net", senderState.displayText)
                    if activeIsViewOnly {   // D6
                        Text("view only")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .help("This PC may not use the mouse and keyboard (Paired PCs)")
                    }

                    if senderState.isStreaming {
                        let ns = engine.networkStats
                        statItem("Send", String(format: "%.1f Mbps", ns.sendMbps))
                        statItem("RTT", ns.receiverRttMs.map { String(format: "%.0f ms", $0) } ?? "–")
                        statItem("End-to-end",
                                 ns.receiverLatencyMs.map { String(format: "%.1f ms", $0) } ?? "–")
                        statItem("Loss", String(format: "%.2f%%", ns.receiverLossPercent))
                    }

                    Spacer()
                }
            }

            // Row 3a: what a PC can type when discovery is blocked (DEVICES.md D7)
            if engine.isCapturing {
                HStack(spacing: 8) {
                    Image(systemName: "network")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    Text(verbatim: "If the PC cannot find this Mac, press A on the PC and type: "
                         + LocalAddresses.whatToType(port: engine.sender.listeningPort))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Spacer()
                }
            }

            // Row 3a′: the usual port is held by another program (DEVICES.md D8)
            if let note = engine.sender.portNote {
                statusLine(icon: "exclamationmark.triangle", tint: .orange, text: note) { EmptyView() }
            }

            // Row 3a″: the PC that showed the display lost its connection (D8)
            if let kept = engine.sender.displayKeptFor {
                statusLine(icon: "arrow.triangle.2.circlepath", tint: .secondary,
                           text: "‘\(kept)’ lost its connection. The display is kept for it for up to "
                                 + "\(Int(ConnectionPolicy.keepForSeconds)) s, so that it comes back there.") { EmptyView() }
            }

            // Row 3b: this process
            if engine.isCapturing {
                HStack(spacing: 16) {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    statItem("CPU", String(format: "%.1f%% of all cores", engine.processUsage.cpuPercent))
                    statItem("Memory", String(format: "%.0f MB", engine.processUsage.memoryMB))
                    Spacer()
                }
            }

            // Row 4: Pairing request (protocol v2)
            if let request = engine.pairingManager.request {
                PairingRequestView(request: request,
                                   onPair: { engine.pairingManager.approve() },
                                   onNotMine: { engine.pairingManager.reject() })
                .padding(.vertical, 6)
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(.yellow.opacity(0.1))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(.yellow.opacity(0.3), lineWidth: 1)
                        )
                )
            }

            // Row 4b: pairing open, closed after failures, or an unknown PC (DEVICES.md D5)
            pairingStatusRow

            // Row 4c: may this PC connect / take the display; who connected (DEVICES.md D6)
            if let question = engine.sender.question {
                questionRow(question)
            }
            if let notice = engine.sender.deviceNotice {
                statusLine(icon: "person.crop.circle.badge.checkmark", tint: .secondary,
                           text: notice.text + " " + notice.at.formatted(date: .omitted, time: .shortened)) {
                    Button("Paired PCs…") { openWindow(id: PairedPCsView.windowId) }
                    Button {
                        engine.sender.dismissDeviceNotice()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Hide this line")
                }
            }

            // Row 5: the display moved to another PC (DEVICES.md D4)
            if let handoff = engine.sender.handoff {
                handoffNotice(handoff)
            }
            // Row 6: the mouse and keyboard moved to another PC (SCREENS.md S3)
            if let notice = engine.sender.controlNotice {
                controlNotice(notice)
            }
        }
    }

    /// While pairing is open: how long, and what to do on the PC. While it is
    /// closed: the last unknown PC that tried (a quiet line, no dialog), or
    /// why it closed when that matters (failed attempts).
    @ViewBuilder
    private var pairingStatusRow: some View {
        let status = engine.sender.pairingStatus
        if status.open {
            if engine.pairingManager.request == nil {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    statusLine(icon: "antenna.radiowaves.left.and.right", tint: .blue,
                               text: pairingOpenText(status, now: context.date)) {
                        Button("Close pairing") { engine.sender.closePairing() }
                    }
                }
            }
        } else if let attempt = engine.sender.unknownAttempt {
            statusLine(icon: "questionmark.circle", tint: .secondary,
                       text: "An unknown PC (‘\(attempt.name)’ at \(attempt.address)) tried to connect at "
                             + attempt.at.formatted(date: .omitted, time: .shortened)
                             + (attempt.count > 1 ? ", \(attempt.count) times" : "") + ". Pairing is closed.") {
                Button("Pair a new PC…") { engine.sender.openPairing() }
                Button {
                    engine.sender.dismissUnknownAttempt()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Hide this line")
            }
        } else if status.closed == .failures, let closedAt = status.closedAt, Date().timeIntervalSince(closedAt) < 600 {
            statusLine(icon: "exclamationmark.triangle", tint: .orange,
                       text: "Pairing closed after \(PairingWindow.maxFailures) failed attempts. If that was not you, "
                             + "someone nearby may be trying codes.") {
                Button("Pair a new PC…") { engine.sender.openPairing() }
            }
        }
    }

    /// The PC that shows the display may only watch (D6)
    private var activeIsViewOnly: Bool {
        guard let id = engine.sender.connectedDevices.first(where: { $0.value.showsDisplay })?.key,
              let device = engine.pairingManager.pairedDevices.first(where: { $0.id == id }) else { return false }
        return !device.permissions.control
    }

    /// A PC that must be allowed first (D6): to connect, or to take the display
    private func questionRow(_ question: DeviceQuestion) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "questionmark.diamond.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            switch question.kind {
            case .connect:
                Text(verbatim: "‘\(question.name)’ (\(question.address)) wants to connect.")
                    .font(.callout)
                Spacer()
                Button("Not now") { engine.sender.answerConnection(peerId: question.peerId, allow: false) }
                Button("Allow") { engine.sender.answerConnection(peerId: question.peerId, allow: true) }
                    .buttonStyle(.borderedProminent)
            case .takeDisplay(let from):
                Text(verbatim: "‘\(question.name)’ wants to show this Mac's display"
                               + (from.isEmpty ? "." : " (now on ‘\(from)’)."))
                    .font(.callout)
                Spacer()
                Button(from.isEmpty ? "Not now" : "Keep it") {
                    engine.sender.answerDisplay(peerId: question.peerId, allow: false)
                }
                Button("Move it") { engine.sender.answerDisplay(peerId: question.peerId, allow: true) }
                    .buttonStyle(.borderedProminent)
            case .takeControl(let from):   // S3: F9 on that PC
                Text(verbatim: "‘\(question.name)’ wants the mouse and keyboard"
                               + (from.isEmpty ? "." : " (‘\(from)’ has them)."))
                    .font(.callout)
                Spacer()
                Button(from.isEmpty ? "Not now" : "Keep them") {
                    engine.sender.answerControl(peerId: question.peerId, allow: false)
                }
                Button("Give them") { engine.sender.answerControl(peerId: question.peerId, allow: true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(.orange.opacity(0.08))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.orange.opacity(0.3), lineWidth: 1))
        )
    }

    private func pairingOpenText(_ status: PairingStatus, now: Date) -> String {
        let todo = "On the PC, start the receiver and choose ‘\(engine.identity.name)’."
        guard let until = status.until else { return "Pairing is open until a PC is paired. " + todo }
        let left = max(0, Int(until.timeIntervalSince(now).rounded()))
        return String(format: "Pairing is open for %d:%02d. ", left / 60, left % 60) + todo
    }

    /// One quiet line with buttons. The text may hold names from the network:
    /// shown verbatim.
    private func statusLine<Buttons: View>(icon: String, tint: Color, text: String,
                                           @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(verbatim: text)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            buttons()
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 12)
    }

    /// "The display moved from 'A' to 'B'." with Move back while A waits.
    /// Names come from the PCs: shown verbatim, never as Markdown.
    private func handoffNotice(_ notice: HandoffNotice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.left.arrow.right")
                .foregroundStyle(.blue)
            Text(verbatim: "The display moved from ‘\(notice.from)’ to ‘\(notice.to)’.")
                .font(.callout)
                .lineLimit(2)
            Spacer()
            if notice.canMoveBack {
                Button {
                    engine.sender.moveDisplayBack()
                } label: {
                    Text(verbatim: "Move back to ‘\(notice.from)’")
                }
            }
            Button {
                engine.sender.dismissHandoff()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Hide this notice")
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(.blue.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.blue.opacity(0.25), lineWidth: 1)
                )
        )
    }

    /// "‘B’ has the mouse and keyboard now (from ‘A’; F9 on that PC)." with
    /// Give back while A still shows (SCREENS.md S3). Names verbatim.
    private func controlNotice(_ notice: ControlNotice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "cursorarrow.rays")
                .foregroundStyle(.blue)
            Text(verbatim: "‘\(notice.to)’ has the mouse and keyboard now (from ‘\(notice.from)’"
                           + (notice.why.isEmpty ? ")." : "; \(notice.why)."))
                .font(.callout)
                .lineLimit(2)
            Spacer()
            if notice.canGiveBack {
                Button {
                    engine.sender.giveControlBack()
                } label: {
                    Text(verbatim: "Give back to ‘\(notice.from)’")
                }
            }
            Button {
                engine.sender.dismissControlNotice()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Hide this notice")
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(.blue.opacity(0.08))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.blue.opacity(0.25), lineWidth: 1))
        )
    }

    private func statItem(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text("\(label):")
                .foregroundStyle(.secondary)
                .font(.system(.caption, design: .monospaced))
            Text(value)
                .font(.system(.caption, design: .monospaced))
        }
    }

    /// "avg / p95 ms" — p95 shows the stutter an average hides
    private func latencyText(_ summary: LatencySummary) -> String {
        guard summary.samples > 0 else { return "–" }
        return String(format: "%.1f / %.1f ms", summary.avgMs, summary.p95Ms)
    }
}
