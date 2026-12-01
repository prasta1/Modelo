import SwiftUI

/// Context-window telemetry: a monospaced readout over a hand-built gauge whose
/// fill shifts green → amber → red as the window fills.
struct ContextBar: View {
    let used: Int
    let window: Int

    private var fraction: Double {
        guard window > 0 else { return 0 }
        return min(1, Double(used) / Double(window))
    }

    private var barColor: Color {
        switch fraction {
        case ..<0.6:  Theme.green
        case ..<0.85: Theme.amber
        default:      Theme.Palette.alert
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            HStack(spacing: Theme.Space.s) {
                Eyebrow("context", color: Theme.textDim)
                Spacer()
                Text("\(used.formatted()) / \(window.formatted())")
                    .font(.mono(11))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMute)
                Text("\(Int(fraction * 100))%")
                    .font(.mono(11))
                    .monospacedDigit()
                    .foregroundStyle(barColor)
            }

            // A track + animated fill, so the gauge feels like a live instrument
            // rather than a stock progress bar we can't fully theme.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.fgTint.opacity(0.08))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, geo.size.width * fraction))
                        .shadow(color: Theme.glows ? barColor.opacity(0.6) : .clear, radius: 4)
                }
            }
            .frame(height: 5)
            // Animate the color transition (green→amber→red) at the container level.
            // Animating frame-width inside GeometryReader at 20fps (the streaming
            // flush rate) opens a new CA transaction during an in-flight commit,
            // producing NSCGS "Invalid attempt to open a new transaction" warnings.
            .animation(.easeOut(duration: 0.3), value: barColor)
        }
        // One spoken element instead of three loose texts and a silent gauge.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Context window")
        .accessibilityValue("\(Int(fraction * 100)) percent used, \(used.formatted()) of \(window.formatted()) tokens")
    }
}
