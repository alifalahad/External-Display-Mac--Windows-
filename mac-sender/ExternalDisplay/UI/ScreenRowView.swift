// =============================================================================
// ScreenRowView.swift — One screen in the Mac's list (SCREENS.md S2–S5)
// =============================================================================
// Two lines, so that nothing is squeezed at the window's minimum width (a row
// in one line squeezed its texts to a letter per line once): who and what,
// its resolution (a menu: ScreenPlan.resolutions), who has the mouse and
// keyboard and the ⋯ menu; then the live numbers — what the encoder sends,
// Mirrored, its resolution is the one of the screen that leads the mirror
// set ("Optimize for"): this Mac's display's (the menu sets that), its own,
// or another PC's (then only shown).
// its PC's delay, round trip and loss — and who watches.
// Its own view, so that a test can draw it (HubTests). Names come from the
// network: shown verbatim.
// =============================================================================

import SwiftUI

struct ScreenRowView: View {
    let screen: ScreenInfo
    var moveHere: () -> Void = {}
    var giveControl: () -> Void = {}
    var showSettings: () -> Void = {}
    var mirror: ((Bool) -> Void)?          // nil: every PC mirrors already (Mirror)
    var setResolution: (ScreenSize?) -> Void = { _ in }
    var setMacResolution: (ScreenSize) -> Void = { _ in }
    var rename: () -> Void = {}
    var stop: () -> Void = {}

    /// Two lines, so that nothing is squeezed at the window's minimum width: who
    /// and what (and the ⋯ menu), then the live numbers and who watches (S5)
    var body: some View {
        let macOwn = screen.id == WatchPolicy.macScreenKey   // S4: this Mac's own screen, while watched
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: macOwn ? "laptopcomputer" : screen.controls ? "cursorarrow.rays" : "eye")
                    .foregroundStyle(screen.controls ? Color.blue : .secondary)
                    .frame(width: 18)
                Text(verbatim: macOwn ? "This Mac's screen" : "‘\(screen.name)’")
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                switch screen.mirror {
                case .macLeads where !screen.macResolutions.isEmpty:
                    macResolutionMenu
                case .follows(let leader):
                    sizeText("\(screen.width) × \(screen.height) · as ‘\(leader)’")
                        .help("Mirrored: it shows ‘\(leader)’'s screen, at that screen's resolution (Optimize for)")
                default:
                    if screen.resolutions.isEmpty {   // this Mac's own screen: its size is System Settings'
                        sizeText("\(screen.width) × \(screen.height)" + (screen.showsMac && !macOwn ? " · mirrors this Mac" : ""))
                    } else {
                        resolutionMenu
                    }
                }
                Spacer(minLength: 8)
                if !macOwn {
                    Text(screen.away ? "mouse and keyboard, kept while it reconnects"
                         : screen.controls ? "mouse and keyboard" : "watching")
                        .font(.caption2)
                        .foregroundStyle(screen.controls ? Color.blue : .secondary)
                        .lineLimit(1)
                        .help(screen.away ? "Its PC lost its connection. F9 on another PC takes the mouse and keyboard."
                              : screen.controls ? "This PC's mouse and keyboard reach the Mac" : "F9 on this PC asks for the mouse and keyboard")
                }
                actions   // S5
            }
            HStack(spacing: 8) {
                Color.clear.frame(width: 18, height: 1)
                if screen.running {
                    Text(String(format: "%.0f of %d FPS · %.1f Mbps", screen.encodedFps, screen.fps, screen.mbps) + Self.pcNumbers(screen))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help("Frames the encoder sent in the last second, its bitrate, and what its PC measured: the delay "
                              + "from capture to its screen, the round trip and the loss")
                } else {
                    Text("starting…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if !screen.watchers.isEmpty {   // S4: the owner is told; for this Mac's screen, here
                    Label(screen.watchers.map { "‘\($0)’" }.joined(separator: ", "), systemImage: "eyes")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(macOwn ? "These PCs watch this Mac's screen" : "These PCs watch this screen")
                }
                if let shows = screen.pcShows {
                    Text(verbatim: "its PC shows \(shows) screen")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }

    /// S5: "· 23 ms · RTT 3 ms · loss 1.2 %" from its PC's last report
    static func pcNumbers(_ screen: ScreenInfo) -> String {
        var text = ""
        if let delay = screen.delayMs { text += String(format: " · %.0f ms", delay) }
        if let rtt = screen.rttMs { text += String(format: " · RTT %.0f ms", rtt) }
        if let loss = screen.lossPercent, loss >= 0.5 { text += String(format: " · loss %.1f %%", loss) }
        return text
    }

    private func sizeText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    /// Mirror optimized for this Mac: this Mac's display's resolution, as
    /// System Settings → Displays offers it (the PC shows that picture)
    private var macResolutionMenu: some View {
        let now = screen.macSize ?? ScreenSize(width: screen.width, height: screen.height)
        var sizes = screen.macResolutions
        if !sizes.contains(now) { sizes.append(now) }
        let choice = Binding<ScreenSize>(get: { now }, set: { size in
            DispatchQueue.main.async { setMacResolution(size) }
        })
        return Menu {
            Picker("This Mac's resolution", selection: choice) {
                ForEach(sizes, id: \.self) { size in
                    Text(size.text).tag(size)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(verbatim: "\(now.text) · this Mac's")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!screen.running)
        .help("Mirrored, optimized for this Mac: the PC shows this Mac's screen at this Mac's resolution. "
              + "Optimize for the PC to give it its own.")
    }

    /// Its resolution, and the others it offers
    private var resolutionMenu: some View {
        let now = ScreenSize(width: screen.width, height: screen.height)
        var others = screen.resolutions.filter { $0 != screen.automatic }
        if now != screen.automatic && !others.contains(now) { others.append(now) }   // chosen in System Settings
        let choice = Binding<ScreenSize?>(get: { now == screen.automatic ? nil : now }, set: { size in
            DispatchQueue.main.async { setResolution(size) }
        })
        return Menu {
            Picker("Resolution", selection: choice) {
                Text("Same as the PC (\(screen.automatic.text))").tag(ScreenSize?.none)
                ForEach(others, id: \.self) { size in
                    Text(size.text).tag(ScreenSize?.some(size))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(now.text)
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!screen.running || screen.mirrored)
        .help(screen.mirrored ? "It mirrors another display: its size is that display's"
              : screen.mirror == .leads ? "Mirrored, optimized for this PC: this Mac's screen shows this resolution too. It changes at once."
              : "Resolution: a larger one gives more room and smaller text. It changes at once.")
    }

    /// S5: a screen's actions
    private var actions: some View {
        let macOwn = screen.id == WatchPolicy.macScreenKey
        return Menu {
            Button("Move the front window here") { moveHere() }
                .disabled(!screen.running)
            if !macOwn && screen.mayControl && !screen.controls {
                Button("Give the mouse and keyboard to ‘\(screen.name)’") { giveControl() }
            }
            if !macOwn, let mirror {   // this Mac's own screen on the PC, or a screen of its own (Paired PCs has it too)
                Button(screen.showsMac ? "Show a screen of its own instead" : "Mirror this Mac's screen on it") {
                    mirror(!screen.showsMac)
                }
            }
            if !macOwn { Button("Rename ‘\(screen.name)’…") { rename() } }
            Button("Show in Displays Settings") { showSettings() }
            Divider()
            Button(macOwn ? "Stop showing this Mac's screen…" : "Stop this screen…", role: .destructive) { stop() }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(macOwn ? "This Mac's own screen, watched by PCs" : "Move the front window here, mirror this Mac's screen "
              + "on it, give this PC the mouse and keyboard, or stop its screen")
    }

}
