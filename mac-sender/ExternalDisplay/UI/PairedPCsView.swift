// =============================================================================
// PairedPCsView.swift — Every paired PC, and what each one may do (DEVICES.md D6)
// =============================================================================
// Per PC: its name (rename it here), when it was paired and last connected,
// whether it is connected now, and what it may do: use the mouse and keyboard
// (off: view only, the Mac ignores its input), the clipboard, connect on its
// own (off: the Mac asks each time), take the display without asking. Forget
// disconnects it at once. Changes apply at once, also to a connected PC.
// SCREENS.md S3: its mouse and keyboard on F9: at once, ask first, or never
// (view only); and for every PC, how long until control is free.
// SCREENS.md S4: whether it may watch the other PCs' screens and this Mac's (F6 there).
// Names come from the network: shown verbatim, never as Markdown.
// =============================================================================

import SwiftUI

struct PairedPCsView: View {
    static let windowId = "paired-pcs"

    @ObservedObject var engine: ScreenCaptureEngine
    @State private var renaming: String?          // device ID whose name is being edited
    @State private var nameDraft = ""
    @State private var forgetting: PairingManager.PairedDeviceInfo?

    var body: some View {
        VStack(spacing: 0) {
            if engine.pairingManager.pairedDevices.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "lock.laptopcomputer")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No paired PCs yet.")
                        .font(.headline)
                    Text("Click Pair a new PC…, then start the receiver on the PC and choose this Mac.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(engine.pairingManager.pairedDevices) { device in
                    row(device)
                        .padding(.vertical, 6)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("The mouse and keyboard are free after")
                    Picker("Free after", selection: $engine.controlFreeAfterMinutes.later()) {
                        Text("1 minute").tag(1)
                        Text("2 minutes").tag(2)
                        Text("5 minutes").tag(5)
                        Text("10 minutes").tag(10)
                        Text("never").tag(0)
                    }
                    .labelsHidden()
                    .fixedSize()
                    Text("without input from the PC that has them: F9 on another PC then takes them without asking.")
                        .lineLimit(2)
                }
                .font(.caption)
                HStack {
                    Button("Pair a new PC…") { engine.sender.openPairing() }
                        .disabled(engine.sender.pairingStatus.open)
                    Spacer()
                    Text("Changes apply at once, also to a PC that is connected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
        }
        .frame(minWidth: 560, minHeight: 320)
        .confirmationDialog(forgetting.map { "Forget ‘\($0.label)’?" } ?? "",
                            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } })) {
            Button("Forget", role: .destructive) {
                if let device = forgetting { engine.forgetPC(device.id) }
                forgetting = nil
            }
            Button("Cancel", role: .cancel) { forgetting = nil }
        } message: {
            Text("It is disconnected at once and has to pair again to connect.")
        }
    }

    private func row(_ device: PairingManager.PairedDeviceInfo) -> some View {
        let connected = engine.sender.connectedDevices[device.id]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: connected == nil ? "desktopcomputer" : "desktopcomputer.and.arrow.down")
                    .foregroundStyle(connected == nil ? Color.secondary : Color.green)
                Text(verbatim: device.label)
                    .font(.headline)
                if let connected {
                    Text(connected.waitingForApproval ? "waiting for you to allow it"
                         : connected.watching.map { "connected, watches \($0) screen" }
                         ?? (connected.showsDisplay ? "connected, shows the display" : "connected"))
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Spacer()
                Button("Rename…") {
                    nameDraft = device.name
                    renaming = device.id
                }
                .popover(isPresented: Binding(get: { renaming == device.id },
                                              set: { if !$0 { renaming = nil } }), arrowEdge: .bottom) {
                    renamePopover(device)
                }
                Button("Forget…", role: .destructive) { forgetting = device }
            }
            Text(verbatim: details(device))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Picker("Mouse and keyboard:", selection: controlChoice(device)) {
                    Text("F9 takes them").tag(ControlChoice.atOnce)
                    Text("F9 asks me first").tag(ControlChoice.askFirst)
                    Text("never (view only)").tag(ControlChoice.never)
                }
                .fixedSize()
                .help("When another PC has the mouse and keyboard, F9 on this PC asks for them. View only: the Mac "
                      + "ignores this PC's mouse and keyboard, and the PC shows “view only”.")
                Toggle("Clipboard", isOn: permission(device, \.clipboard))
                    .help("Copy and paste between this PC and the Mac")
                Toggle("Connects on its own", isOn: permission(device, \.connectsOnItsOwn))
                    .help("Off: the Mac asks you each time this PC connects")
            }
            .toggleStyle(.checkbox)
            .font(.caption)
            HStack(spacing: 16) {
                Toggle("Ask before it takes the display", isOn: permission(device, \.askBeforeTakingDisplay))
                    .help("When another PC shows the display and this one asks for it")
                Toggle("Shows this Mac's screen", isOn: permission(device, \.showsMacScreen))
                    .help("On: this PC shows the Mac's own screen (mirror). Off: a screen of its own (extend).")
                Toggle("May watch other screens", isOn: permission(device, \.watchesOthers))
                    .help("F6 on this PC lists the other PCs' screens and this Mac's own: it may show one of them "
                          + "instead of its own. The PC whose screen it watches is told, and this Mac's window says "
                          + "who watches its screen. Off: it sees only its own screen.")
            }
            .toggleStyle(.checkbox)
            .font(.caption)
        }
    }

    private func renamePopover(_ device: PairingManager.PairedDeviceInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name shown on this Mac")
                .font(.headline)
            TextField(device.pcName, text: $nameDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
                .onSubmit { saveName(device) }
            Text(verbatim: "Empty: the PC's own name, “\(device.pcName)”.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { renaming = nil }
                Button("Save") { saveName(device) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }

    private func saveName(_ device: PairingManager.PairedDeviceInfo) {
        engine.renamePC(device.id, to: nameDraft)
        renaming = nil
    }

    /// "paired 21 Nov 2026 · last connected today 14:02 · calls itself “DESKTOP-1”"
    private func details(_ device: PairingManager.PairedDeviceInfo) -> String {
        var parts = ["paired " + device.pairedAt.formatted(date: .abbreviated, time: .omitted)]
        if let last = device.lastConnected {
            parts.append("last connected " + last.formatted(.relative(presentation: .named)))
        } else {
            parts.append("not connected since the update")
        }
        if device.pcName != device.name { parts.append("calls itself “\(device.pcName)”") }
        return parts.joined(separator: " · ")
    }

    /// Its mouse and keyboard on F9 (SCREENS.md S3)
    enum ControlChoice: Hashable { case atOnce, askFirst, never }

    /// The picker: view only, ask first, or at once (two settings), saved at once
    private func controlChoice(_ device: PairingManager.PairedDeviceInfo) -> Binding<ControlChoice> {
        Binding(get: {
                    !device.permissions.control ? .never : device.permissions.askBeforeTakingControl ? .askFirst : .atOnce
                },
                set: { choice in
                    var permissions = device.permissions
                    permissions.control = choice != .never
                    permissions.askBeforeTakingControl = choice == .askFirst
                    engine.setPermissions(permissions, for: device.id)
                })
    }

    /// A toggle that saves and applies at once
    private func permission(_ device: PairingManager.PairedDeviceInfo,
                            _ key: WritableKeyPath<DevicePermissions, Bool>) -> Binding<Bool> {
        Binding(get: { device.permissions[keyPath: key] },
                set: { value in
                    var permissions = device.permissions
                    permissions[keyPath: key] = value
                    engine.setPermissions(permissions, for: device.id)
                })
    }
}
