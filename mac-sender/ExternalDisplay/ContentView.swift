// =============================================================================
// ContentView.swift — Main UI for the Mac sender
// =============================================================================
// Like any Mac app: a toolbar (Start/Stop, Paired PCs, Settings), the everyday
// switches in the Settings window (⌘,; SettingsView), and one status line at
// the bottom with Details on demand. Above them, only when there is something
// to say: pairing (with a little motion, Attention.swift), questions, who
// moved what. In the middle Extend or Mirror, the screens the PCs show and a
// preview. SCREENS.md S5: the list of screens is the hub — each screen's
// resolution and numbers, who has the mouse and keyboard, who watches, and per
// screen Move the front window here, Mirror this Mac's screen, Give the mouse
// and keyboard, Rename, Show in Displays settings, Stop this screen.
// =============================================================================

import SwiftUI
import ScreenCaptureKit

struct ContentView: View {
    @ObservedObject var engine: ScreenCaptureEngine         // owned by the app (D6: two windows)
    @Environment(\.openWindow) private var openWindow
    @State private var showDetails = false
    @State private var stopping: ScreenInfo?   // S5: "Stop this screen?" asked
    @State private var renaming: ScreenInfo?   // "Rename…" in a screen's menu
    @State private var nameDraft = ""

    var body: some View {
        VStack(spacing: 0) {
            events

            screensSection
                .padding(.horizontal, 20)
                .padding(.vertical, 14)

            Divider()

            preview
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            if showDetails {
                detailsPanel
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                Divider()
            }
            statusBar
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
        }
        .frame(minWidth: 720, minHeight: 520)
        .navigationTitle(AppInstance.number == 1 ? "External Display" : "External Display — copy \(AppInstance.number)")
        .toolbar { toolbarContent }
        .task {
            await engine.refreshDisplays()
        }
        .onAppear {
            // D8: a second start of the app shows this window, also after it was closed
            let open = openWindow
            SingleInstance.openMainWindow = { open(id: ExternalDisplayApp.mainWindowId) }
        }
    }

    // ── Toolbar ─────────────────────────────────────────────────────────────

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task {
                    if engine.isCapturing {
                        engine.stopCapture()
                    } else {
                        await engine.startCapture()
                    }
                }
            } label: {
                Label(engine.isCapturing ? "Stop" : "Start",
                      systemImage: engine.isCapturing ? "stop.fill" : "play.fill")
                    .labelStyle(.titleAndIcon)
            }
            .disabled(!engine.isCapturing && engine.availableDisplays.isEmpty)
            .help(engine.isCapturing ? "Stop sharing: the PCs disconnect and their screens go"
                                     : "Share this Mac: PCs connect, pair, and get screens")
        }
        ToolbarItem(placement: .automatic) {
            // DEVICES.md D5: unknown PCs pair only after "Pair a new PC…"
            Menu {
                Button(engine.sender.pairingStatus.open ? "Close Pairing" : "Pair a New PC…") {
                    if engine.sender.pairingStatus.open {
                        engine.sender.closePairing()
                    } else {
                        engine.sender.openPairing()
                    }
                }
                Button("Paired PCs…") { openWindow(id: PairedPCsView.windowId) }
                Divider()
                Button("Security Events…") { SecurityLog.show() }
            } label: {
                Label("PCs (\(engine.pairingManager.pairedDevices.count))", systemImage: "laptopcomputer")
            }
            .help("The PCs that may connect, and what each may do")
        }
        ToolbarItem(placement: .automatic) {
            settingsButton
        }
    }

    /// A button that opens Settings
    @ViewBuilder private func openSettings(_ title: String) -> some View {
        if #available(macOS 14.0, *) {
            SettingsLink { Text(title) }
        } else {
            Button(title) { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
        }
    }

    /// ⌘, opens the same window
    @ViewBuilder private var settingsButton: some View {
        if #available(macOS 14.0, *) {
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Quality, clipboard, staying awake, this Mac's name")
        } else {
            Button {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Quality, clipboard, staying awake, this Mac's name")
        }
    }

    // ── What needs an answer or just happened ───────────────────────────────

    /// Nothing to say: nothing shown
    private var events: some View {
        VStack(spacing: 0) {
            // The usual port is held by another program (DEVICES.md D8)
            if let note = engine.sender.portNote {
                eventRow { statusLine(icon: "exclamationmark.triangle", tint: .orange, text: note) { EmptyView() } }
            }
            // The PCs' mouse and keyboard need Accessibility (a new version: macOS asks once more)
            if !engine.accessibilityAllowed {
                eventRow {
                    statusLine(icon: "hand.raised", tint: .orange,
                               text: "The PCs' mouse and keyboard need Accessibility: turn on External Display there. "
                                     + "Shown as on but not working? Remove it with −, and allow it when asked.") {
                        Button("Open Accessibility…") {
                            NSWorkspace.shared.open(
                                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                    }
                }
            }
            // The PC that showed the display lost its connection (D8)
            if let kept = engine.sender.displayKeptFor {
                eventRow {
                    statusLine(icon: "arrow.triangle.2.circlepath", tint: .secondary,
                               text: "‘\(kept)’ lost its connection. The display is kept for it for up to "
                                     + "\(Int(ConnectionPolicy.keepForSeconds)) s, so that it comes back there.") { EmptyView() }
                }
            }
            // A pairing request (protocol v2)
            if let request = engine.pairingManager.request {
                eventRow {
                    PairingRequestView(request: request,
                                       onPair: { engine.pairingManager.approve() },
                                       onNotMine: { engine.pairingManager.reject() })
                        .padding(.vertical, 6)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            // Pairing open, closed after failures, or an unknown PC (DEVICES.md D5)
            if hasPairingStatus {
                eventRow { pairingStatusRow }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            // May this PC connect / take the display; who connected (DEVICES.md D6)
            if let question = engine.sender.question {
                eventRow { questionRow(question) }
            }
            if let notice = engine.sender.deviceNotice {
                eventRow {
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
            }
            // The display moved to another PC (DEVICES.md D4)
            if let handoff = engine.sender.handoff {
                eventRow { handoffNotice(handoff) }
            }
            // The mouse and keyboard moved to another PC (SCREENS.md S3)
            if let notice = engine.sender.controlNotice {
                eventRow { controlNotice(notice) }
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.72), value: pairingOnScreen)
        .clipped()   // a line that slides in stays below the toolbar
    }

    /// What of pairing shows now: a change slides in
    private var pairingOnScreen: String {
        if let request = engine.pairingManager.request { return "code " + request.deviceId }
        if engine.sender.pairingStatus.open { return "open" }
        return engine.sender.unknownAttempt.map { "unknown " + $0.name + $0.address } ?? "none"
    }

    /// One message, with a line under it
    private func eventRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
            Divider()
        }
    }

    // ── Screens (SCREENS.md S2) ─────────────────────────────────────────────

    private var screensSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker("PCs show", selection: $engine.mirrorsMac.later()) {
                    Text("Extend").tag(false)
                    Text("Mirror").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Extend: each PC is one more screen for this Mac. Mirror: every PC shows the same as this Mac's "
                      + "screen. It changes at once, the PCs stay connected.")
                if engine.mirrorsMac || engine.screens.contains(where: { $0.mirror != .none }) {
                    optimizeForPicker
                } else {
                    Text("Each PC is one more screen for this Mac")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                Spacer(minLength: 12)
                if !engine.screens.isEmpty { hubSummary }   // S5
            }
            if !engine.screens.isEmpty {
                ForEach(engine.screens) { screen in
                    ScreenRowView(screen: screen,
                                  moveHere: { engine.moveFrontWindow(to: screen) },
                                  giveControl: { engine.giveControl(to: screen) },
                                  showSettings: { engine.showDisplaySettings() },
                                  mirror: engine.mirrorsMac ? nil : { engine.setMirror($0, for: screen) },
                                  setResolution: { engine.setResolution($0, for: screen) },
                                  setMacResolution: { engine.setMacResolution($0) },
                                  rename: {
                                      nameDraft = engine.pairingManager.shownName(for: ScreenKey.device(of: screen.id)) ?? ""
                                      renaming = screen
                                  },
                                  stop: { stopping = screen })
                }
                if let move = engine.lastWindowMove { windowMoveLine(move) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        .alert("Name of this PC", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $nameDraft)
            Button("Save") {
                if let screen = renaming { engine.renamePC(ScreenKey.device(of: screen.id), to: nameDraft) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("How this Mac shows it. Empty: the PC's own name.")
        }
    }

    /// Mirror: whose resolution the mirrored screens use, as System Settings →
    /// Displays → Optimize for (it shows the same choice, and the app follows it)
    private var optimizeForPicker: some View {
        let pcs = engine.screens.filter { $0.mirror != .none }
        let choice = Binding<String>(get: {
            if pcs.isEmpty { return engine.mirrorOptimizedFor == MirrorPlan.mac ? MirrorPlan.mac : MirrorPlan.anyPC }
            return pcs.first { $0.mirror == .leads }?.id ?? MirrorPlan.mac
        }, set: { value in
            DispatchQueue.main.async { engine.mirrorOptimizedFor = value }
        })
        return Picker("Optimize for", selection: choice) {
            Text("This Mac").tag(MirrorPlan.mac)
            if pcs.isEmpty {
                Text("The PC").tag(MirrorPlan.anyPC)
            } else {
                ForEach(pcs) { screen in
                    Text(verbatim: "‘\(screen.name)’").tag(screen.id)
                }
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .help("Whose resolution the mirrored screens use, as Optimize for in System Settings → Displays. This Mac: "
              + "the PCs show this Mac's picture, with bars when the shapes differ. A PC: its picture fills its screen, "
              + "and this Mac's screen shows it with bars.")
    }

    /// S5: "2 of 4" screens; the encoder's load and staying awake are in its help
    private var hubSummary: some View {
        let pcScreens = engine.screens.filter { $0.id != WatchPolicy.macScreenKey }.count
        let load = ScreenPlan.load(screens: engine.screens.map {   // R12: the pixels it encodes
            ($0.streamWidth > 0 ? $0.streamWidth : $0.width, $0.streamHeight > 0 ? $0.streamHeight : $0.height, $0.fps)
        })
        var about = "The encoder carries every screen at its frame rate: up to \(Int((load * 100).rounded())) % now (100 % "
            + "without slowing down, measured on an M2)."
        if engine.keepingAwake.display {
            about += " This Mac and its screen stay awake for its PCs."
        } else if engine.keepingAwake.system {
            about += " This Mac stays awake for its PCs."
        } else if !engine.keepAwakeForPCs {
            about += " This Mac may sleep when idle (Settings)."
        }
        return HStack(spacing: 6) {
            if engine.onBattery && engine.keepingAwake.system {
                Image(systemName: "battery.25")
                    .foregroundStyle(.orange)
                    .help("On battery: staying awake for the PCs drains it")
            }
            Text(verbatim: "\(pcScreens) of \(engine.screenForEachPC ? ScreenPlan.maxScreens : 1)"
                 + (load > 1 ? " · more than the encoder carries" : ""))
                .font(.callout)
                .foregroundStyle(load > 1 ? Color.orange : .secondary)
                .help(about)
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

    // ── Preview ─────────────────────────────────────────────────────────────

    private var preview: some View {
        GeometryReader { geometry in
            if let frame = engine.capturedFrame {
                Image(decorative: frame, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            } else {
                emptyState
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
    }

    /// What to do next, when there is no picture to preview
    @ViewBuilder private var emptyState: some View {
        VStack(spacing: 12) {
            if engine.availableDisplays.isEmpty && engine.errorMessage != nil {
                message("lock.shield", "Allow Screen Recording",
                        "System Settings → Privacy & Security → Screen & System Audio Recording: turn on External "
                        + "Display, then quit and reopen it. Shown as on but not working? Remove it with −, and allow "
                        + "it when asked.")
                HStack {
                    Button("Open Privacy Settings") {
                        NSWorkspace.shared.open(
                            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Check Again") { Task { await engine.refreshDisplays() } }
                }
            } else if engine.availableDisplays.isEmpty {
                ProgressView()
                Text("Looking for displays…").foregroundStyle(.secondary)
            } else if engine.isCapturing && engine.screens.isEmpty {
                message("display.2", "Waiting for PCs",
                        "On a PC, open External Display and choose ‘\(engine.identity.name)’."
                        + (engine.password.setAt != nil ? " A new PC asks for your password." : ""))
                if engine.password.setAt == nil {
                    openSettings("Set a Password…")
                    Text("New PCs then connect with it, like to a Wi-Fi network.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: "Not in the PC's list? Press A there and type "
                     + LocalAddresses.whatToType(port: engine.sender.listeningPort))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                    .padding(.top, 8)
                if LocalAddresses.tailnet() == nil {
                    Text("A PC on another network: Settings → From other networks.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            } else if engine.isCapturing && engine.previewPaused {
                message("display", "Showing on your PCs",
                        "Turn on “Preview while streaming” in Settings (⌘,) to see the picture here too.")
            } else if engine.isCapturing {
                ProgressView()
                Text("Waiting for the first picture…").foregroundStyle(.secondary)
            } else {
                message("display.2", "Press Start to share this Mac",
                        engine.mirrorsMac ? "Every PC that connects shows the same as this Mac's screen."
                            : engine.screenForEachPC ? "Every PC that connects becomes one more screen for this Mac."
                            : "The PC that connects becomes one more screen for this Mac, one PC at a time.")
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
    }

    private func message(_ icon: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.title3)
            Text(verbatim: text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 440)
        }
    }

    // ── The status line ─────────────────────────────────────────────────────

    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(verbatim: statusText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if activeIsViewOnly {   // D6
                Text("· view only")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .help("This PC may not use the mouse and keyboard (Paired PCs)")
            }
            Spacer(minLength: 12)
            Button(showDetails ? "Hide Details" : "Details") { showDetails.toggle() }
                .buttonStyle(.link)
                .help("What the capture, the encoder and the network do")
        }
    }

    private var statusText: String {
        if !engine.isCapturing { return "Not sharing" }
        if engine.screens.isEmpty { return "Sharing · waiting for PCs" }
        return engine.sender.state.displayText
    }

    private var statusColor: Color {
        if !engine.isCapturing { return .secondary.opacity(0.5) }
        return engine.sender.state.isStreaming ? .green : .blue
    }

    /// The numbers, for whoever asks: capture, encoder, network, this app
    private var detailsPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            if engine.isCapturing {
                HStack(spacing: 16) {
                    statItem("Capture", String(format: "%.1f FPS", engine.stats.fps))
                    statItem("Latency", latencyText(engine.stats.latency))
                    statItem("Resolution", "\(Int(engine.stats.resolution.width))×\(Int(engine.stats.resolution.height))")
                    statItem("Frames", "\(engine.stats.totalFrames)")
                    statItem("Uptime", String(format: "%.0fs", engine.stats.uptime))
                    statItem("Now", engine.frameRateNote)
                    Spacer(minLength: 0)
                }
            }
            if engine.isEncoding {
                HStack(spacing: 16) {
                    statItem("H.264", engine.encoderStats.isHardwareAccelerated ? "hardware" : "software")
                    statItem("Encode", String(format: "%.1f FPS", engine.encoderStats.encodedFps))
                    statItem("Latency", latencyText(engine.encoderStats.latency))
                    statItem("Bitrate", String(format: "%.1f / %.0f Mbps", engine.encoderStats.outputBitrateMbps,
                                               engine.encoderStats.targetBitrateMbps))
                    statItem("Keyframes", "\(engine.encoderStats.keyframes)")
                    Spacer(minLength: 0)
                }
            }
            if engine.isCapturing {
                HStack(spacing: 16) {
                    statItem("Network", engine.sender.state.displayText)
                    if engine.sender.state.isStreaming {
                        let ns = engine.networkStats
                        statItem("Send", String(format: "%.1f Mbps", ns.sendMbps))
                        statItem("RTT", ns.receiverRttMs.map { String(format: "%.0f ms", $0) } ?? "–")
                        statItem("End-to-end", ns.receiverLatencyMs.map { String(format: "%.1f ms", $0) } ?? "–")
                        statItem("Loss", String(format: "%.2f%%", ns.receiverLossPercent))
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 16) {
                    statItem("CPU", String(format: "%.1f%% of all cores", engine.processUsage.cpuPercent))
                    statItem("Memory", String(format: "%.0f MB", engine.processUsage.memoryMB))
                    Spacer(minLength: 0)
                }
            } else {
                Text("Nothing runs until you press Start.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// While pairing is open: how long, and what to do on the PC. While it is
    /// closed: the last unknown PC that tried (a quiet line, no dialog), or
    /// why it closed when that matters (failed attempts).
    /// Something to show in pairingStatusRow
    private var hasPairingStatus: Bool {
        let status = engine.sender.pairingStatus
        if status.open { return engine.pairingManager.request == nil }
        if engine.sender.unknownAttempt != nil { return true }
        return status.closed == .failures && (status.closedAt.map { Date().timeIntervalSince($0) < 600 } ?? false)
    }

    @ViewBuilder
    private var pairingStatusRow: some View {
        let status = engine.sender.pairingStatus
        if status.open {
            if engine.pairingManager.request == nil {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    AttentionBanner(icon: "antenna.radiowaves.left.and.right", title: pairingOpenTitle(status, now: context.date),
                                    text: "On the PC, open External Display and choose ‘\(engine.identity.name)’. "
                                          + "It then shows a code here.") {
                        Button("Cancel") { engine.sender.closePairing() }
                    }
                }
            }
        } else if let attempt = engine.sender.unknownAttempt {
            AttentionBanner(icon: "laptopcomputer", title: "‘\(attempt.name)’ wants to connect",
                            text: "Is it your PC? Click Pair, then choose this Mac on the PC again. (\(attempt.address), "
                                  + attempt.at.formatted(date: .omitted, time: .shortened)
                                  + (attempt.count > 1 ? ", \(attempt.count) times)" : ")")) {
                Button("Pair…") { engine.sender.openPairing() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Button {
                    engine.sender.dismissUnknownAttempt()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Not my PC: hide this")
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

    private func pairingOpenTitle(_ status: PairingStatus, now: Date) -> String {
        guard let until = status.until else { return "Ready to pair your first PC" }
        let left = max(0, Int(until.timeIntervalSince(now).rounded()))
        return String(format: "Ready to pair a PC · %d:%02d", left / 60, left % 60)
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
