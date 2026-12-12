// =============================================================================
// MirrorPlan.swift — Mirror: macOS's own mirroring, as System Settings does it
// =============================================================================
// Mirror (the main window; for one PC its screen's ⋯ menu or Paired PCs) puts
// the PC's own screen in one mirror set with this Mac's display, as System
// Settings → Displays → "Mirror for Built-in Display" does. So System Settings
// still lists the PC's screen, with "Optimize for", and the app offers the same
// choice (1.1 captured this Mac's display instead and made no screen for the
// PC: System Settings then showed this Mac's display alone, without "Optimize
// for", and no resolution could be chosen).
// "Optimize for" picks the set's master, whose resolution all of them show:
//   - this Mac: the PC's screen mirrors this Mac's display; the PC gets this
//     Mac's picture (with bars at its sides when the shapes differ);
//   - a PC: this Mac's display (and any other PC's screen that mirrors) mirrors
//     that PC's screen: the picture fills the PC's screen, this Mac shows it
//     with bars.
// Every capture shows what macOS shows (ScreenStream.shown(on:)), so a choice
// made in System Settings works at once, and the app takes it over
// (observe/adopted). MirrorPlan decides (pure, unit-tested); the engine applies.
// =============================================================================

import CoreGraphics

enum MirrorPlan {
    /// "Optimize for" as saved: this Mac, any PC (no PC connected when chosen), or a PC's screen key
    static let mac = "mac"
    static let anyPC = "pc"

    typealias Screen = (key: String, display: CGDirectDisplayID)

    /// The set's master: this Mac's display, or the chosen PC's screen; a PC
    /// that is not there: the first PC's screen that mirrors (by key). nil: no
    /// PC's screen mirrors this Mac.
    static func master(mac: CGDirectDisplayID, mirroring: [Screen], optimizedFor: String) -> CGDirectDisplayID? {
        guard !mirroring.isEmpty else { return nil }
        if optimizedFor == Self.mac { return mac }
        return (mirroring.first { $0.key == optimizedFor } ?? mirroring.min { $0.key < $1.key })?.display
    }

    /// "Optimize for" as it applies: mac, or the key of the PC's screen that leads
    static func leader(mac: CGDirectDisplayID, mirroring: [Screen], optimizedFor: String) -> String {
        guard let master = master(mac: mac, mirroring: mirroring, optimizedFor: optimizedFor), master != mac else {
            return Self.mac
        }
        return mirroring.first { $0.display == master }?.key ?? Self.mac
    }

    struct Change: Equatable {
        let display: CGDirectDisplayID
        let mirrors: CGDirectDisplayID   // kCGNullDirectDisplay: none (mirroring off)
    }

    /// What to change so that `mirroring` mirrors this Mac (with the master
    /// "Optimize for" says) and `extending` is a screen of its own. `now`: the
    /// display a display mirrors now (CGDisplayMirrorsDisplay). This Mac's
    /// display is only let go of a mirror set that is one of these screens'
    /// (one with a projector, say, is the user's own).
    static func changes(mac: CGDirectDisplayID, mirroring: [Screen], extending: [CGDirectDisplayID],
                        optimizedFor: String, now: (CGDirectDisplayID) -> CGDirectDisplayID) -> [Change] {
        let ours = Set(mirroring.map(\.display) + extending)
        var wanted: [(CGDirectDisplayID, CGDirectDisplayID)] = []
        if let master = master(mac: mac, mirroring: mirroring, optimizedFor: optimizedFor) {
            for display in [mac] + mirroring.map(\.display) {
                wanted.append((display, display == master ? kCGNullDirectDisplay : master))
            }
        } else if ours.contains(now(mac)) {
            wanted.append((mac, kCGNullDirectDisplay))
        }
        for display in extending { wanted.append((display, kCGNullDirectDisplay)) }
        // Off first, then on: a master that changes is let go before the new one is taken
        return wanted.filter { now($0.0) != $0.1 }
            .map { Change(display: $0.0, mirrors: $0.1) }
            .sorted { ($0.mirrors == kCGNullDirectDisplay ? 0 : 1, $0.display) < ($1.mirrors == kCGNullDirectDisplay ? 0 : 1, $1.display) }
    }

    /// What macOS mirrors now: the screens in one mirror set with this Mac's
    /// display, and its master ("mac", or the leading screen's key; one that is
    /// none of these, a projector's say, counts as this Mac's). `shown`: the
    /// display a display shows (ScreenStream.shown(on:)).
    struct Observed: Equatable {
        var mirroring: Set<String> = []
        var leader = MirrorPlan.mac
    }

    static func observe(mac: CGDirectDisplayID, screens: [Screen], shown: (CGDirectDisplayID) -> CGDirectDisplayID) -> Observed {
        let master = shown(mac)
        var seen = Observed()
        for screen in screens where screen.display != mac && shown(screen.display) == master {
            seen.mirroring.insert(screen.key)
        }
        if !seen.mirroring.isEmpty, master != mac, let lead = screens.first(where: { $0.display == master }) {
            seen.leader = lead.key
        }
        return seen
    }

    /// Mirror and "Optimize for" as the app says them, from what macOS mirrors:
    /// every PC's screen: Mirror; none: Extend; some: Extend, with those PCs
    /// set to show this Mac's screen (`perPC`, by screen key)
    struct Adopted: Equatable {
        var mirrorsAll: Bool
        var perPC: [String: Bool]
        var optimizedFor: String?   // nil: no PC mirrors, it stays as it was
    }

    static func adopted(_ seen: Observed, screens: [String]) -> Adopted {
        let all = !screens.isEmpty && Set(screens) == seen.mirroring
        var perPC: [String: Bool] = [:]
        if !all { for key in screens { perPC[key] = seen.mirroring.contains(key) } }
        return Adopted(mirrorsAll: all, perPC: perPC, optimizedFor: seen.mirroring.isEmpty ? nil : seen.leader)
    }
}

// ── This Mac's display's resolutions ─────────────────────────────────────────

/// This Mac's own display's resolutions as System Settings → Displays lists
/// them (its HiDPI sizes of its own shape; a display without HiDPI: its sizes
/// of that shape). Mirror optimized for this Mac shows these on the PCs.
enum MacDisplayModes {
    struct Mode: Equatable {
        let size: ScreenSize        // points
        let pixels: ScreenSize
        let hz: Double
        let usable: Bool            // for the desktop
    }

    /// The sizes to offer, smallest first (pure)
    static func offered(_ modes: [Mode]) -> [ScreenSize] {
        let usable = modes.filter { $0.usable && $0.size.width > 0 && $0.size.height > 0 }
        guard let native = usable.max(by: { $0.pixels.width * $0.pixels.height < $1.pixels.width * $1.pixels.height }) else {
            return []
        }
        let shape = Double(native.pixels.width) / Double(native.pixels.height)
        let sameShape = usable.filter { abs(Double($0.size.width) / Double($0.size.height) - shape) < shape * 0.01 }
        let hiDPI = sameShape.filter { $0.pixels.width > $0.size.width }
        let chosen = hiDPI.isEmpty ? sameShape : hiDPI
        return Array(Set(chosen.map(\.size))).sorted { $0.width * $0.height < $1.width * $1.height }
    }

    static func modes(of display: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        return (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode]) ?? []
    }

    private static func describe(_ mode: CGDisplayMode) -> Mode {
        Mode(size: ScreenSize(width: mode.width, height: mode.height),
             pixels: ScreenSize(width: mode.pixelWidth, height: mode.pixelHeight),
             hz: mode.refreshRate, usable: mode.isUsableForDesktopGUI())
    }

    static func resolutions(of display: CGDirectDisplayID) -> [ScreenSize] {
        offered(modes(of: display).map(describe))
    }

    /// The mode for `size`: HiDPI first, at the rate it runs at now
    static func mode(_ size: ScreenSize, of display: CGDirectDisplayID) -> CGDisplayMode? {
        let hz = CGDisplayCopyDisplayMode(display)?.refreshRate ?? 0
        let fitting = modes(of: display).filter { $0.width == size.width && $0.height == size.height && $0.isUsableForDesktopGUI() }
        return fitting.max { a, b in
            (a.pixelWidth > a.width ? 1 : 0, abs(a.refreshRate - hz) < 1 ? 1 : 0, a.pixelWidth)
                < (b.pixelWidth > b.width ? 1 : 0, abs(b.refreshRate - hz) < 1 ? 1 : 0, b.pixelWidth)
        }
    }
}
