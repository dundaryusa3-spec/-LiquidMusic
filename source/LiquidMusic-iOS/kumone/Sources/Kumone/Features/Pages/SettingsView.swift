import SwiftUI
#if os(iOS)
import MediaPlayer
#endif
#if os(macOS)
import Combine
#endif

#if os(iOS)
/// The iOS Settings sheet: its navigation stack, title and 完成 button around
/// `SettingsView`. Present it from the app's root (`presentSettingsSheet`).
///
/// Presented from inside the Library tab, the sheet was re-hosted whenever
/// the tab view updated, so changing a setting from a pushed page (picking a
/// sound effect, say) reset the stack and popped the page back to the root.
/// It also keeps the stack apart from `SettingsView`, which re-renders on
/// every settings change.
struct SettingsSheet: View {
    var titleDisplayMode: NavigationBarItem.TitleDisplayMode = .automatic
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openDestination) private var openDestination
    @State private var path: [SettingsView.SettingsPage] = []

    var body: some View {
        NavigationStack(path: $path) {
            SettingsView()
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(titleDisplayMode)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }
                    }
                }
                .navigationDestination(for: SettingsView.SettingsPage.self) { page in
                    switch page {
                    case .storage:
                        StorageSpaceView {
                            dismiss()
                            openDestination(.downloaded)
                        }
                    case .soundEffects:
                        SoundEffectsPage()
                    }
                }
        }
    }
}
#endif

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @Environment(\.openDestination) private var openDestination
    #if os(macOS)
    @AppStorage(SettingsManager.Keys.menuBarPlayer) private var showMenuBarPlayer = false
    @State private var navigationPath: [SettingsPage] = []
    #endif

    fileprivate enum SettingsPage: Hashable {
        case storage
        #if os(iOS)
        case soundEffects
        #endif
        #if os(macOS)
        case shortcuts
        #endif
    }

    var body: some View {
        #if os(macOS)
        NavigationStack(path: $navigationPath) { settingsForm }
            .toolbar {
                if !navigationPath.isEmpty {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            _ = navigationPath.popLast()
                        } label: {
                            Label("Back", systemImage: "chevron.backward")
                        }
                        .labelStyle(.iconOnly)
                    }
                }
            }
            .background(SettingsWindowToolbar(onClose: { navigationPath.removeAll() }))
            .frame(width: 520, height: 620)
            .overlay(alignment: .top) { SettingsToastOverlay() }
        #else
        // Navigation lives in `SettingsSheet`, which observes no settings.
        settingsForm
        #endif
    }

    #if os(iOS)
    @State private var showMusicPermission = false
    @AppStorage("kumone.manualBeat") private var manualBeat = false
    @AppStorage("kumone.manualBPM") private var manualBPM = 120
    @AppStorage("kumone.crossfadeEnabled") private var crossfadeEnabled = true
    @AppStorage("kumone.crossfadeSeconds") private var crossfadeSeconds = 6
    @AppStorage("kumone.bassLight") private var bassLight = true
    @AppStorage("kumone.bassHaptics") private var bassHaptics = true
    @AppStorage("sosy.glassPulse") private var glassPulse = GlassPulseMode.subtle
    #endif

    private var settingsForm: some View {
        Form {
            Section("Play") {
                #if os(macOS)
                Picker("音质", selection: $settings.audioQuality) {
                    ForEach(AudioQuality.allCases) { quality in
                        Text(quality.displayName).tag(quality)
                    }
                }
                Text("Lossless and Hi-Res require VIP; falls back automatically otherwise")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #endif
                #if os(iOS)
                Toggle("Crossfade", isOn: $crossfadeEnabled)
                if crossfadeEnabled {
                    Stepper("Crossfade: \(crossfadeSeconds) s", value: $crossfadeSeconds, in: 1...12)
                    Text("Overlaps cached songs. Apple Music and uncached tracks use normal transitions.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("Glass Pulse", selection: $glassPulse) {
                    ForEach(GlassPulseMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                Toggle("Beat-reactive background light", isOn: $bassLight)
                Toggle("Bass haptics", isOn: $bassHaptics)
                Toggle("Use a manual pulse when beat data is unavailable", isOn: $manualBeat)
                if manualBeat { Stepper("Pulse tempo: \(manualBPM) BPM", value: $manualBPM, in: 40...240) }
                NavigationLink(value: SettingsPage.soundEffects) {
                    HStack {
                        Text("Sound Effects")
                        Spacer()
                        Text(settings.soundEffectPreset.displayName)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityValue(settings.soundEffectPreset.displayName)
                .accessibilityIdentifier("settingsSoundEffectsButton")
                #endif
                Toggle("Unblock Gray Tracks", isOn: $settings.enableUnblock)
                Text("Unavailable tracks are matched from enabled sources")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #if os(macOS)

            AutoMixSettingsSection()
            #endif

            #if os(iOS)
            Section {
                Text("Wikimedia Commons")
                Text("Apple Music")
            } header: {
                Text("Audio Sources")
            } footer: {
                Text("Open Music streams published MP3 recordings from Wikimedia Commons.")
            }
            #else
            Section {
                if true {
                    ForEach(AudioSourceID.allCases, id: \.self) { source in
                        Toggle(source.displayName, isOn: Binding(
                            get: { settings.enabledAudioSourceIDs.contains(source) },
                            set: { isEnabled in
                                if isEnabled {
                                    settings.enabledAudioSourceIDs.insert(source)
                                } else {
                                    settings.enabledAudioSourceIDs.remove(source)
                                }
                            }
                        ))
                    }
                }
            } header: {
                Text("Audio Sources")
            } footer: {
                Text("Apple Music, Audius, pyncmd, Kugou and Kuwo. Audius matches publicly streamable tracks.")
            }

            #endif

            Section("Appearance") {
                Picker("主题", selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                #if os(macOS)
                // macOS only renders two now-playing layouts — 黑胶 and the
                // regular page; the iOS 沉浸/简洁 options all fall back to the
                // regular page here, so offering four was misleading (#105).
                // Map any non-vinyl value onto 经典模式 so a stored default (e.g.
                // 沉浸模式) still shows a valid selection.
                Picker("播放页模式", selection: Binding(
                    get: { settings.nowPlayingMode == .vinyl ? .vinyl : .classic },
                    set: { settings.nowPlayingMode = $0 }
                )) {
                    Text(NowPlayingMode.vinyl.displayName).tag(NowPlayingMode.vinyl)
                    Text(NowPlayingMode.classic.displayName).tag(NowPlayingMode.classic)
                }
                #else
                Picker("播放页模式", selection: $settings.nowPlayingMode) {
                    ForEach(NowPlayingMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Picker("横屏播放页样式", selection: $settings.landscapeNowPlayingStyle) {
                    ForEach(LandscapeNowPlayingStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                Text("Used when the player opens in iPhone landscape or on iPad; portrait keeps the mode above")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #endif
                Toggle("Click Artwork to Open Album", isOn: $settings.openAlbumOnArtworkClick)
                #if os(iOS)
                Toggle("Swipe Left from Lyrics for Comments", isOn: $settings.swipeToComments)
                Text("When off, View Comments is still in the now-playing menu")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #endif
                Toggle("Show Lyrics Translation", isOn: $settings.showLyricsTranslation)
                Toggle("Word-by-Word Lyrics (Karaoke)", isOn: $settings.verbatimLyrics)
                Picker("日文歌词读音", selection: $settings.lyricsAnnotation) {
                    ForEach(LyricsAnnotation.allCases) { annotation in
                        Text(annotation.displayName).tag(annotation)
                    }
                }
                Text("Romaji goes on its own line above the lyric; furigana sits directly over the kanji. Readings are generated on device when no official romaji is provided")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Main Window Ambient Color", isOn: $settings.showMainWindowAmbientBackground)
                if settings.showMainWindowAmbientBackground {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Background Color Intensity")
                            Spacer()
                            Text("\(Int(settings.mainWindowAmbientBackgroundIntensity * 100))%")
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: $settings.mainWindowAmbientBackgroundIntensity,
                            in: SettingsManager.mainWindowAmbientBackgroundIntensityRange,
                            step: 0.1
                        )
                        HStack {
                            Text("50%")
                            Spacer()
                            Text("150%")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                #if os(macOS)
                Toggle("Desktop Lyrics", isOn: $settings.showDesktopLyrics)
                if settings.showDesktopLyrics {
                    Toggle("Center Desktop Lyrics Horizontally", isOn: $settings.desktopLyricsCentered)
                }
                Text("Float the current lyric line on screen; drag to reposition")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #endif
            }

            Section("Storage") {
                NavigationLink(value: SettingsPage.storage) {
                    Label("Storage", systemImage: "internaldrive")
                }
            }

            #if os(macOS)
            Section("General") {
                Toggle("Show in Menu Bar", isOn: $showMenuBarPlayer)
                NavigationLink(value: SettingsPage.shortcuts) {
                    Label("Keyboard Shortcuts", systemImage: "keyboard")
                }
            }
            #endif

            #if os(macOS)
            SyncSettingsSection()

            Section("Account") {
                if let profile = account.profile {
                    LabeledContent("当前账号", value: profile.nickname)
                    Button("Sign Out", role: .destructive) {
                        Task {
                            do { try await AccountStore.shared.logout() }
                            catch { ToastCenter.shared.show(error.localizedDescription) }
                        }
                    }
                } else {
                    Text("Not signed in")
                        .foregroundStyle(.secondary)
                }
            }

            #endif

            if showsUpdateControls {
                Section("Updates") {
                    Toggle("Automatically Check for Updates on Launch", isOn: $settings.autoCheckUpdates)
                    Text("When disabled, update prompts won't appear on launch. You can still check for updates manually")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    #if os(iOS)
                    if DistributionChannel.current == .sideload {
                        Button {
                            IOSUpdater.shared.check(interactive: true)
                        } label: {
                            Label("Check for Updates", systemImage: "arrow.triangle.2.circlepath")
                        }
                        Text("With TrollStore installed, updates can be installed directly in the app. Otherwise, download the IPA and reinstall with a sideloading tool (your sign-in and settings are preserved)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    #endif
                }
            }

            Section {
                VStack(spacing: 2) {
                    Text("SosyMix")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(appVersionAndBuild)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
                .padding(.bottom, 32)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(appVersionAccessibilityLabel)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .navigationDestination(for: SettingsPage.self) { page in
            Group {
                switch page {
                case .storage:
                    StorageSpaceView {
                        openDestination(.downloaded)
                    }
                case .shortcuts:
                    ShortcutSettingsView()
                }
            }
            .navigationBarBackButtonHidden()
            .toolbar(removing: .title)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    switch page {
                    case .storage: Text("Storage").font(.headline)
                    case .shortcuts: Text("Keyboard Shortcuts").font(.headline)
                    }
                }
            }
        }
        #endif
    }

    /// Sparkle on macOS; on iOS only sideload builds carry an updater.
    private var showsUpdateControls: Bool {
        #if os(iOS)
        return false
        #else
        return true
        #endif
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private var appBuild: String? {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    }

    /// "0.1.0 (2)": version, then build in brackets, both read from the bundle.
    private var appVersionAndBuild: String {
        guard let build = appBuild, !build.isEmpty else { return appVersion }
        return "\(appVersion) (\(build))"
    }

    private var appVersionAccessibilityLabel: String {
        if let build = appBuild, !build.isEmpty {
            return "SosyMix, version \(appVersion), build \(build)"
        }
        return "SosyMix, version \(appVersion)"
    }

}

#if os(macOS)
private struct SettingsToastOverlay: View {
    @ObservedObject private var toasts = ToastCenter.shared

    var body: some View {
        Group {
            if let toast = toasts.current {
                ToastView(toast: toast)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.top, 12)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(.spring(duration: 0.3), value: toasts.current)
        .allowsHitTesting(false)
    }
}

/// Keep navigation and the title in the native, compact titlebar toolbar.
/// Settings scenes retain their view state when closed, so reset the path here.
struct SettingsWindowToolbar: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> ToolbarHost {
        let view = ToolbarHost()
        view.onClose = onClose
        return view
    }

    func updateNSView(_ nsView: ToolbarHost, context: Context) {
        nsView.onClose = onClose
        nsView.updateToolbar()
    }

    final class ToolbarHost: NSView {
        var onClose: () -> Void = {}
        private var closeObserver: AnyCancellable?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            closeObserver = window.map { window in
                NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
                    .sink { [weak self] _ in self?.onClose() }
            }
            updateToolbar()
        }

        func updateToolbar() {
            guard let window, window.toolbarStyle != .unifiedCompact else { return }
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window, window.toolbarStyle != .unifiedCompact else { return }
                window.toolbarStyle = .unifiedCompact
            }
        }
    }
}
#endif
