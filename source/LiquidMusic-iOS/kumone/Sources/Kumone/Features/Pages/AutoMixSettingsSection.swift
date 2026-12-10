#if os(macOS)
import SwiftUI

struct AutoMixSettingsSection: View {
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        Section("AutoMix") {
            Toggle("AutoMix", isOn: $settings.automixEnabled)
            Text("Seamless transitions for smoother listening")
                .font(.caption)
                .foregroundStyle(.secondary)
            if settings.automixEnabled {
                Toggle("Automatic Transitions", isOn: $settings.automixTransitionsEnabled)
                Toggle(isOn: $settings.automixOrderEnabled) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Smart Order")
                        Text("Orders songs for a better match; uses more data.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("Smart Order")
                .accessibilityHint("按歌曲契合度排序，会增加网络用量。")
                Toggle("Normalize Loudness", isOn: $settings.loudnessCompensationEnabled)
                #if arch(arm64)
                StemTransitionSettings()
                #endif
            }
        }
    }
}

/// Only these controls need model state; download progress never reaches the form root.
private struct StemTransitionSettings: View {
    @EnvironmentObject private var settings: SettingsManager
    @ObservedObject private var downloader = StemModelDownloader.shared

    var body: some View {
        Toggle(isOn: Binding(
            get: { settings.automixStemsEnabled && downloader.vocalsInstalled },
            set: { settings.automixStemsEnabled = $0 }
        )) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Enhanced Transitions")
                Text("Separates vocals and accompaniment for more natural transitions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!downloader.vocalsInstalled)
        .accessibilityLabel("Enhanced Transitions")
        .accessibilityHint("分离人声与伴奏，让衔接更自然。")
        StemModelsSettingsSection()
        Text("Available after download; uses more power.")
            .font(.caption)
            .foregroundStyle(.secondary)
            // On a single view, so the models are hashed once per appearance.
            .task {
                downloader.refresh()
                await downloader.verifyInstalled()
            }
    }
}
#endif
