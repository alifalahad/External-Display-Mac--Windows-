// =============================================================================
// Attention.swift — A message that should be noticed: a new PC wants in
// =============================================================================
// A little motion, so that it catches the eye: the line slides in, and a ring
// spreads from its icon again and again until it is answered. Nothing moves
// when the Mac's user asked for less motion (System Settings → Accessibility).
// =============================================================================

import SwiftUI

/// An icon in a circle, with a ring that spreads from it
struct PulsingIcon: View {
    let systemName: String
    var tint: Color = .accentColor
    var size: CGFloat = 36
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spread = false

    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .stroke(tint, lineWidth: 2)
                    .scaleEffect(spread ? 1.55 : 0.95)
                    .opacity(spread ? 0 : 0.75)
                    .animation(.easeOut(duration: 1.5).repeatForever(autoreverses: false), value: spread)
            }
            Circle()
                .fill(tint.opacity(0.18))
            Image(systemName: systemName)
                .font(.system(size: size * 0.44, weight: .medium))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
        .padding(size * 0.28)   // room for the ring
        .onAppear { spread = true }
        .accessibilityHidden(true)
    }
}

/// One message with a pulsing icon, a title, a line under it, and what to do.
/// Texts may hold names from the network: shown verbatim.
struct AttentionBanner<Actions: View>: View {
    let icon: String
    let title: String
    let text: String
    var tint: Color = .accentColor
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 8) {
            PulsingIcon(systemName: icon, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            actions()
        }
        .padding(.trailing, 14)
        .padding(.leading, 4)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.10)))
    }
}

extension Binding {
    /// Sets the value after SwiftUI's own update. A picker or switch sets its
    /// value while the window is being updated; what that changes in the app
    /// (its @Published values) may not change during it.
    func later() -> Binding<Value> {
        Binding(get: { wrappedValue }, set: { value in DispatchQueue.main.async { self.wrappedValue = value } })
    }
}
