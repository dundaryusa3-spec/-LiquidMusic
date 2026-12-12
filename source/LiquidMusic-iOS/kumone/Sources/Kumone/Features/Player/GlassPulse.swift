#if os(iOS)
import SwiftUI

enum GlassPulseMode: String, CaseIterable {
    case off = "Off"
    case subtle = "Subtle"
    case reactive = "Reactive"
}

struct GlassArtworkSizeKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct GlassPulse: View {
    let colors: ArtworkColors
    let playing: Bool
    @AppStorage("sosy.glassPulse") private var mode = GlassPulseMode.subtle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if mode != .off {
            TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || !playing)) { context in
                RoundedRectangle(cornerRadius: 24)
                    .fill(.linearGradient(colors: [colors.primary, colors.secondary], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .padding(-10)
                    .blur(radius: 23)
                    .opacity(intensity(at: context.date))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func intensity(at date: Date) -> Double {
        guard !reduceMotion, playing else { return 0.23 }
        let spectrum = AudioSpectrum.shared
        if mode == .reactive, spectrum.isLive {
            let bass = Double((spectrum.level(at: 0) + spectrum.level(at: 1) + spectrum.level(at: 2)) / 3)
            return 0.22 + min(0.16, max(0, bass - 0.16) * 0.25)
        }
        return 0.24 + 0.04 * sin(date.timeIntervalSinceReferenceDate * 0.85)
    }

}
#endif
