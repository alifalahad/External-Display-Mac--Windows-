// =============================================================================
// DisplayWatch.swift — Says when macOS changed the displays
// =============================================================================
// A resolution chosen in System Settings → Displays, mirroring switched on or
// off there, a monitor plugged in or out: macOS calls back several times for
// one change, so `onChange` comes once, a moment after the last call. The
// screens PCs show then follow (ScreenCaptureEngine.displaysChanged): before,
// a capture went on at the old size, and while macOS mirrored a PC's screen
// its picture sat between bars that flickered with old pictures.
// Main thread.
// =============================================================================

import Foundation
import CoreGraphics

final class DisplayWatch {
    /// The displays changed (main thread, once things are quiet)
    var onChange: (() -> Void)?

    /// How long nothing must change before onChange
    static let quiet = 0.3

    private var pending: DispatchWorkItem?

    init() {
        CGDisplayRegisterReconfigurationCallback(Self.callback, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        CGDisplayRemoveReconfigurationCallback(Self.callback, Unmanaged.passUnretained(self).toOpaque())
        pending?.cancel()
    }

    private static let callback: CGDisplayReconfigurationCallBack = { _, flags, info in
        guard let info, !flags.contains(.beginConfigurationFlag) else { return }   // "about to change": the change follows
        Unmanaged<DisplayWatch>.fromOpaque(info).takeUnretainedValue().changed()
    }

    private func changed() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.onChange?() }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quiet, execute: item)
    }
}
