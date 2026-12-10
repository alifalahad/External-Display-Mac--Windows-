// =============================================================================
// KeepAwake.swift — The Mac stays awake for its PCs (SCREENS.md S5)
// =============================================================================
// Before S5 the app allowed idle sleep, and only input from the PC in control
// counted as the Mac's user being there: PCs that only watched lost their
// screens when the Mac fell asleep after a minute or two. Now, while a PC is
// connected (or its screen is kept for it while it reconnects), the app holds
// an IOKit power assertion against idle system sleep; `pmset -g assertions`
// shows it as "External Display: PCs connected". Whether this Mac's own
// display must stay on too depends on what its sleep does to the PCs'
// screens (screensStopWhenDisplaySleeps, measured with
// `tools/screens-bench.sh sleep`). A switch in the window turns it off.
// Closing a MacBook's lid still puts it to sleep: no assertion an app can
// take keeps a closed MacBook awake without an external display.
// Main thread.
// =============================================================================

import Foundation
import IOKit.pwr_mgt
import IOKit.ps

final class KeepAwake {
    /// What to hold
    struct Wanted: Equatable {
        var system = false    // no idle system sleep
        var display = false   // no idle display sleep either
    }

    /// SCREENS.md S5, measured on this Mac (`tools/screens-bench.sh sleep`):
    /// while this Mac's display sleeps, the PCs' screens get no new frames
    static let screensStopWhenDisplaySleeps = true

    static let systemName = "External Display: PCs connected"
    static let displayName = "External Display: PCs show screens"

    /// The Mac awake while a PC is connected or its screen is kept for it; its
    /// own display on while a PC shows a screen, if that sleeping would stop them
    static func wanted(enabled: Bool, connectedPCs: Int, keptScreens: Int, screensShown: Int,
                       displayToo: Bool = screensStopWhenDisplaySleeps) -> Wanted {
        guard enabled else { return Wanted() }
        let anyPC = connectedPCs > 0 || keptScreens > 0
        return Wanted(system: anyPC, display: anyPC && displayToo && screensShown > 0)
    }

    private var systemAssertion: IOPMAssertionID = 0   // 0: none
    private var displayAssertion: IOPMAssertionID = 0
    private(set) var holding = Wanted()

    /// Takes or lets go of the assertions to match `wanted`
    func apply(_ wanted: Wanted) {
        guard wanted != holding else { return }
        set(&systemAssertion, on: wanted.system, type: kIOPMAssertionTypePreventUserIdleSystemSleep, name: Self.systemName)
        set(&displayAssertion, on: wanted.display, type: kIOPMAssertionTypePreventUserIdleDisplaySleep,
            name: Self.displayName)
        holding = Wanted(system: systemAssertion != 0, display: displayAssertion != 0)
        Log.info(.app, holding.display ? "The Mac and its screen stay awake for its PCs"
                       : holding.system ? "The Mac stays awake for its PCs (its own screen may sleep)"
                       : "The Mac may sleep when idle again")
    }

    private func set(_ id: inout IOPMAssertionID, on: Bool, type: String, name: String) {
        if on && id == 0 {
            var created: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     name as CFString, &created)
            if result == kIOReturnSuccess {
                id = created
            } else {
                Log.warning(.app, "Could not keep the Mac awake (\(type)): IOKit error \(result)")
            }
        } else if !on && id != 0 {
            IOPMAssertionRelease(id)
            id = 0
        }
    }

    deinit {
        if systemAssertion != 0 { IOPMAssertionRelease(systemAssertion) }
        if displayAssertion != 0 { IOPMAssertionRelease(displayAssertion) }
    }

    // ── What macOS says ─────────────────────────────────────────────────────

    /// This process's power assertions as macOS lists them: "type: name"
    static func ownAssertions() -> [String] {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let byProcess = unmanaged?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        let mine = byProcess.first { $0.key.int32Value == getpid() }?.value ?? []
        return mine.map { "\($0[kIOPMAssertionTypeKey] as? String ?? "?"): \($0[kIOPMAssertionNameKey] as? String ?? "?")" }
            .sorted()
    }

    /// The Mac runs on its battery now (no power adapter)
    static func onBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPMBatteryPowerKey
    }
}
