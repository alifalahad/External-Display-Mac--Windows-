// =============================================================================
// SingleInstance.swift — One copy of the app per data folder (DEVICES.md D8)
// =============================================================================
// Started twice (the Xcode build and the installed app, a second double
// click), two copies would fight over the port, the pairings and the PCs.
// The first copy holds a lock file in its data folder; a second start of the
// same copy brings the first one's window to the front and ends at once,
// before it writes anything (not even its log). A test copy (--instance=2,
// tools/second-mac.sh) has its own data folder, so its own lock: it runs.
// =============================================================================

import AppKit

enum SingleInstance {
    static let lockFileName = "app.lock"

    /// Held for the life of the process: the lock goes with the file descriptor
    final class Lock {
        private let fd: Int32
        fileprivate init(fd: Int32) { self.fd = fd }
        deinit { Darwin.close(fd) }
    }

    enum Outcome {
        case acquired(Lock)
        case heldBy(pid_t?)     // another process of this copy runs (its process ID, if it wrote one)
        case unavailable        // the folder or file could not be used: run anyway
    }

    /// Takes the lock in `directory` (created if needed) and writes this
    /// process's ID into it
    static func acquire(in directory: URL) -> Outcome {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent(lockFileName).path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return .unavailable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let held = errno == EWOULDBLOCK
            Darwin.close(fd)
            return held ? .heldBy(runningPid(in: directory)) : .unavailable
        }
        let text = "\(getpid())\n"
        ftruncate(fd, 0)
        _ = text.withCString { write(fd, $0, strlen($0)) }
        return .acquired(Lock(fd: fd))
    }

    /// The process ID the running copy wrote into its lock file
    static func runningPid(in directory: URL) -> pid_t? {
        let path = directory.appendingPathComponent(lockFileName).path
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return nil }
        return pid
    }

    /// Posted by a second start; the copy with this number shows its window
    static func showWindowNotification(instance: Int) -> Notification.Name {
        Notification.Name("ExternalDisplay.showWindow.\(instance)")
    }

    // ── The app (ExternalDisplayApp) ────────────────────────────────────────

    private static var held: Lock?
    /// Opens the main window when none is left (set by ContentView)
    static var openMainWindow: (() -> Void)?

    /// At start, before anything else: the first copy keeps the lock and
    /// listens for a second start; a second start shows the first and ends
    static func claimOrHandOver() {
        switch acquire(in: AppInstance.dataDirectory) {
        case .acquired(let lock):
            held = lock
            DistributedNotificationCenter.default().addObserver(
                forName: showWindowNotification(instance: AppInstance.number), object: nil, queue: .main
            ) { _ in showFirstWindow() }
        case .heldBy(let pid):
            if let pid, let first = NSRunningApplication(processIdentifier: pid) {
                if #available(macOS 14.0, *) { NSApplication.shared.yieldActivation(to: first) }
                first.activate(options: [.activateAllWindows])
            }
            DistributedNotificationCenter.default().postNotificationName(
                showWindowNotification(instance: AppInstance.number), object: nil, userInfo: nil, deliverImmediately: true)
            exit(0)
        case .unavailable:
            break
        }
    }

    /// The first copy, asked by a second start: its window to the front
    private static func showFirstWindow() {
        NSApp.unhide(nil)
        let windows = NSApp.windows.filter { $0.canBecomeMain }
        if let window = windows.first(where: { $0.isVisible || $0.isMiniaturized }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let open = openMainWindow {
            open()
        } else {
            windows.first?.makeKeyAndOrderFront(nil)
        }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
