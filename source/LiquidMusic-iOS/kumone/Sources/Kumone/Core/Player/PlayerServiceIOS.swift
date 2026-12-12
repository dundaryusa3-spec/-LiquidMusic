#if os(iOS)
import Combine
import AVFoundation
import AudioToolbox
import MediaPlayer
import MediaAccessibility
import MusicKit
import Foundation
import OSLog

enum RepeatMode: String, CaseIterable {
    case off, all, one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// Where the current queue came from — used for scrobbling and UI affordances.
enum PlaySource: Codable, Equatable {
    case playlist(Int)
    case album(Int)
    case artist(Int)
    case daily
    case cloud
    case none

    var sourceID: Int {
        switch self {
        case .playlist(let id), .album(let id), .artist(let id): return id
        default: return 0
        }
    }
}

/// Where playback started from — listed under "Recently Played" in the Dock
/// menu, where picking one reloads it and starts playing again.
///
/// This is deliberately separate from `PlaySource`: heartbeat mode plays out
/// of the liked-songs playlist for scrobbling purposes, but as a *place* it is
/// its own thing, and the recents page has no source at all.
struct PlayContext: Codable, Hashable {
    enum Kind: String, Codable {
        /// Reloaded by id.
        case playlist, album, artist
        /// Fixed per-account entry points, each reloaded from its own API.
        case daily, cloud, recents, heartbeat, fm
    }

    let kind: Kind
    /// Zero for the fixed entry points, which have no id of their own.
    let id: Int
    let name: String

    static func playlist(id: Int, name: String) -> PlayContext {
        .init(kind: .playlist, id: id, name: name)
    }

    static func album(id: Int, name: String) -> PlayContext {
        .init(kind: .album, id: id, name: name)
    }

    static func artist(id: Int, name: String) -> PlayContext {
        .init(kind: .artist, id: id, name: name)
    }

    static var daily: PlayContext { .init(kind: .daily, id: 0, name: String(localized: "每日推荐")) }
    static var cloud: PlayContext { .init(kind: .cloud, id: 0, name: String(localized: "音乐云盘")) }
    static var recents: PlayContext { .init(kind: .recents, id: 0, name: String(localized: "最近播放")) }
    static var heartbeat: PlayContext { .init(kind: .heartbeat, id: 0, name: String(localized: "心动模式")) }
    static var fm: PlayContext { .init(kind: .fm, id: 0, name: String(localized: "私人漫游")) }

    /// Identity is the place, not its current title — a renamed playlist is
    /// still the same entry in the recents list.
    static func == (lhs: PlayContext, rhs: PlayContext) -> Bool {
        lhs.kind == rhs.kind && lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(id)
    }
}

enum RightPanel {
    case lyrics, queue
}

/// The playback engine: queue, shuffle/repeat, personal FM, URL resolution,
/// lyrics, scrobbling. Modeled on YesPlayMusic's Player class, backed by AVPlayer.
/// High-frequency playback position, isolated so per-tick updates only
/// re-render the scrubbers/lyrics that observe it — not every view holding
/// the PlayerService.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var progress: TimeInterval = 0
}

/// Which lyric line is current.
///
/// Every lyric view used to derive this itself, which meant observing the clock
/// and re-rendering on every tick just to discover the line hadn't changed —
/// and for the now-playing page, whose body is the whole immersive layout, that
/// was five full re-evaluations a second. Computing it once here and publishing
/// only on a change turns that into one re-render per lyric line.
@MainActor
final class LyricsCursor: ObservableObject {
    @Published var activeIndex: Int?
}

@MainActor
final class PlayerService: ObservableObject {
    static let shared = PlayerService()

    // MARK: - Observable state

    @Published private(set) var queue: [Track] = []
    @Published private(set) var shuffledQueue: [Track] = []
    @Published private(set) var playNextList: [Track] = []
    @Published private(set) var currentIndex = -1
    @Published private(set) var currentTrack: Track?
    private var playbackAccountID: Int?
    @Published private(set) var source: PlaySource = .none
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var servedQuality: String?
    @Published private(set) var unblockSource: String?
    @Published private(set) var isTrial = false
    let clock = PlaybackClock()
    let lyricsCursor = LyricsCursor()
    let sleepTimer = SleepTimer()
    /// Passthrough to the clock so existing `progress` reads/writes keep working.
    var progress: TimeInterval {
        get { clock.progress }
        set { clock.progress = newValue }
    }
    @Published var repeatMode: RepeatMode = .off {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "player.repeat") }
    }

    @Published private(set) var shuffleEnabled = false
    @Published var volume: Float = 1 {
        didSet {
            engine.volume = volume
            UserDefaults.standard.set(volume, forKey: "player.volume")
        }
    }

    @Published private(set) var isFMMode = false
    @Published private(set) var fmUpcoming: [Track] = []
    /// Where playback was most recently started from, newest first —
    /// surfaced as "Recently Played" in the Dock menu.
    @Published private(set) var recentContexts: [PlayContext] = []
    @Published private(set) var lyrics: ParsedLyrics?
    @Published var activePanel: RightPanel?
    @Published var showNowPlaying = false

    /// The list the player is walking through (shuffled or ordered).
    var activeQueue: [Track] { shuffleEnabled ? shuffledQueue : queue }

    var upcomingTracks: [Track] {
        guard !activeQueue.isEmpty, currentIndex >= 0 else { return playNextList }
        let rest = activeQueue.suffix(from: min(currentIndex + 1, activeQueue.count))
        return playNextList + Array(rest.prefix(200))
    }

    var hasCurrentTrack: Bool { currentTrack != nil }

    // MARK: - Engine

    private let engine = AVPlayer()
    @Published private(set) var studioRate: Float = 1
    @Published private(set) var actualAudioFormat = "Not reported"
    @Published private(set) var availableAudioFormats: [String] = []
    @Published private(set) var sourceRescue: SourceRescue?
    @Published private(set) var supportsTrackHaptics = false
    private var recordingISRC: String?
    private var failedToEndObserver: NSObjectProtocol?
    private var stalledObserver: NSObjectProtocol?
    private var stallCheck: Task<Void, Never>?
    private var lyricTimeObserver: Any?
    private var lyricPreparation: Task<Void, Never>?

    struct SourceRescue: Identifiable {
        let id = UUID()
        let track: Track
        let position: TimeInterval
        let reason: String?
        let isrc: String?
        let appleCatalogID: String?
        let appleAccessFailure: Bool
        let sourceNetworkRefusal: Bool

        var appleMusicURL: URL? {
            guard let appleCatalogID, UInt64(appleCatalogID) != nil else { return nil }
            return URL(string: "https://music.apple.com/song/\(appleCatalogID)")
        }
    }

    struct RescueMatch: Identifiable {
        let track: Track
        let source: String
        let verified: Bool
        var stream: ResolvedAudioSource? = nil
        var id: String { "\(source):\(track.id)" }
    }

    func retrySource() {
        guard let rescue = sourceRescue else { return }
        startPlaying(rescue.track, resumeAt: rescue.position)
    }

    func skipRescueTrack() {
        sourceRescue = nil
        next()
    }

    func selectRescueMatch(_ match: RescueMatch, for rescue: SourceRescue) {
        guard sourceRescue?.id == rescue.id else { return }
        startPlaying(match.track, resumeAt: match.verified ? rescue.position : 0, selectedStream: match.stream)
    }

    func findRescueMatches(for rescue: SourceRescue) async -> [RescueMatch] {
        guard !usesOfflineQueue else { return [] }
        let track = rescue.track
        let keyword = AudioSourceTrackMatcher.keyword(for: track)
        async let apple = try? AppleCatalogLookup.search(keyword)
        async let netease = try? MusicAPI.search(keyword, type: .songs, limit: 12)
        var enabledSources = SettingsManager.shared.enableUnblock ? SettingsManager.shared.enabledAudioSourceIDs : []
        if track.appleCatalogID != nil || track.appleLibraryID != nil { enabledSources.remove(.pyncmd) }
        let providerIDs = enabledSources
        async let alternative = UnblockService.resolve(track, enabledSources: providerIDs, excluding: [])
        var matches: [RescueMatch] = []
        for result in await apple ?? [] {
            guard !rescue.appleAccessFailure, let candidate = result.track, candidate.id != track.id else { continue }
            let verified = Self.rescueMatches(track: track, isrc: rescue.isrc, candidate: candidate, candidateISRC: result.isrc)
            matches.append(RescueMatch(track: candidate, source: "Apple Music", verified: verified))
        }
        for candidate in (await netease)?.songs ?? [] where candidate.id != track.id {
            let verified = Self.rescueMatches(track: track, isrc: rescue.isrc, candidate: candidate, candidateISRC: nil)
            matches.append(RescueMatch(track: candidate, source: "NetEase Cloud Music", verified: verified))
        }
        if let stream = (await alternative).source {
            matches.append(RescueMatch(track: track, source: stream.displayName, verified: false, stream: stream))
        }
        guard sourceRescue?.id == rescue.id, !Task.isCancelled else { return [] }
        return matches.sorted { $0.verified && !$1.verified }
    }

    private static func rescueMatches(track: Track, isrc: String?, candidate: Track, candidateISRC: String?) -> Bool {
        guard track.durationMS > 0, candidate.durationMS > 0,
              abs(candidate.durationMS - track.durationMS) <= 2_000 else { return false }
        if let isrc, let candidateISRC, isrc.uppercased() != candidateISRC.uppercased() { return false }
        return AudioSourceTrackMatcher.matches(track: track, title: candidate.name, artist: candidate.artistNames, durationMS: candidate.durationMS)
    }

    private func recordHapticsISRC(_ code: String?, generation: Int) {
        recordingISRC = code
        guard #available(iOS 18, *), let code, !code.isEmpty else { return }
        MAMusicHapticsManager.shared.checkHapticTrackAvailabilityForMedia(matchingCode: code) { [weak self] available in
            Task { @MainActor in
                guard let self, self.resolveGeneration == generation, self.recordingISRC == code else { return }
                self.supportsTrackHaptics = available && MAMusicHapticsManager.shared.isActive
                if available { NowPlayingManager.shared.setMusicHapticsRecording(code) }
            }
        }
    }

    func setStudioRate(_ rate: Float) {
        guard !appleTransport else { return }
        studioRate = min(1.5, max(0.5, rate))
        UserDefaults.standard.set(studioRate, forKey: "sosy.rate")
        if isPlaying { engine.rate = studioRate; NowPlayingManager.shared.updateElapsed(livePlaybackTime, rate: Double(studioRate)) }
    }

    func updateStudioSpatialization() {
        let enabled = UserDefaults.standard.object(forKey: "sosy.spatialAudio") as? Bool ?? true
        engine.currentItem?.allowedAudioSpatializationFormats = enabled ? .monoStereoAndMultichannel : .multichannel
        crossfadeDeck.currentItem?.allowedAudioSpatializationFormats = enabled ? .monoStereoAndMultichannel : .multichannel
    }

    private func playStudio() {
        updateStudioSpatialization()
        engine.currentItem?.audioTimePitchAlgorithm = .spectral
        engine.playImmediately(atRate: studioRate)
    }

    private let crossfadeDeck = AVPlayer()
    private var crossfadeCandidate: PlaybackQueueCandidate?
    private var crossfadeLease: UUID?
    private var crossfadeLookup = false
    private var crossfadeRetryAfter = 0.0
    private var crossfadeToken = UUID()
    private var crossfadeStartedAt: Double?
    private var crossfadeLength: Double = 0
    private var studioBassHistory: [(time: Double, level: Float)] = []
    private var studioBeatPeriod: Double?
    private var studioLastBeatAnalysis = -10.0

    private func updateStudioBeat(at time: Double) {
        let spectrum = AudioSpectrum.shared
        guard spectrum.isLive else { studioBeatPeriod = nil; studioBassHistory.removeAll(); return }
        if let last = studioBassHistory.last, time < last.time || time - last.time > 0.35 { studioBassHistory.removeAll(); studioBeatPeriod = nil; studioLastBeatAnalysis = time - 2 }
        if let last = studioBassHistory.last, time - last.time < 0.07 { return }
        studioBassHistory.append((time, (spectrum.level(at: 0) + spectrum.level(at: 1) + spectrum.level(at: 2)) / 3))
        if studioBassHistory.count > 100 { studioBassHistory.removeFirst() }
        guard studioBassHistory.count >= 60, time - studioLastBeatAnalysis >= 2 else { return }
        studioLastBeatAnalysis = time
        let levels = studioBassHistory.map { $0.level }
        let onsets = zip(levels.dropFirst(), levels).map { max(0, $0.0 - $0.1) }
        let energy = onsets.reduce(0) { $0 + $1 * $1 }
        guard energy > 0.0001 else { studioBeatPeriod = nil; return }
        var best = 0.0, lag = 0
        for offset in 3...12 {
            var xy: Float = 0, xx: Float = 0, yy: Float = 0
            for i in offset..<onsets.count {
                let a = onsets[i], b = onsets[i - offset]
                xy += a * b; xx += a * a; yy += b * b
            }
            let score = Double(xy / max(0.000001, sqrtf(xx * yy)))
            if score > best { best = score; lag = offset }
        }
        let cadence = (time - studioBassHistory[0].time) / Double(studioBassHistory.count - 1)
        studioBeatPeriod = best > 0.42 && lag > 0 ? Double(lag) * cadence : nil
    }

    private func cancelCrossfade() {
        crossfadeToken = UUID()
        crossfadeRetryAfter = 0
        crossfadeLookup = false
        crossfadeCandidate = nil
        crossfadeStartedAt = nil
        crossfadeDeck.pause()
        crossfadeDeck.replaceCurrentItem(with: nil)
        engine.volume = volume
        if let lease = crossfadeLease { releaseAudioCacheLease(lease) }
        crossfadeLease = nil
    }

    private func updateCrossfade(at seconds: Double) {
        let enabled = UserDefaults.standard.object(forKey: "kumone.crossfadeEnabled") as? Bool ?? true
        let requestedLength = Double(max(1, min(12, UserDefaults.standard.object(forKey: "kumone.crossfadeSeconds") as? Int ?? 6)))
        let length: Double
        if let beat = studioBeatPeriod, beat >= 0.25, beat <= 1.25 {
            length = min(12, max(1, (requestedLength / beat).rounded() * beat))
        } else { length = requestedLength }
        guard enabled, studioRate == 1, isPlaying, !isScrubbing, !appleTransport, !isFMMode,
              repeatMode != .one, sleepTimer.state != .endOfCurrentTrack,
              SettingsManager.shared.enableAudioCache, duration.isFinite, duration > length * 2,
              let candidate = nextCandidates().first,
              candidate.track.appleCatalogID == nil, candidate.track.appleLibraryID == nil,
              candidate.track.id != currentTrack?.id else {
            if crossfadeCandidate != nil || crossfadeLookup { cancelCrossfade() }
            return
        }
        if let prepared = crossfadeCandidate, prepared != candidate { cancelCrossfade() }
        let remaining = duration - seconds
        if remaining > length + 15 || remaining <= 0 { return }
        let externalRoute = AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            $0.portType == .airPlay || $0.portType == .carAudio
        }
        guard !externalRoute, !engine.isExternalPlaybackActive else {
            if crossfadeCandidate != nil || crossfadeLookup { cancelCrossfade() }
            return
        }
        if crossfadeCandidate == nil && !crossfadeLookup && ProcessInfo.processInfo.systemUptime >= crossfadeRetryAfter {
            crossfadeLookup = true
            let token = crossfadeToken
            let quality = SettingsManager.shared.audioQuality.rawValue
            Task { [weak self] in
                guard let self else { return }
                let entry = try? await AudioCache.shared.entry(for: candidate.track.id, requestedQuality: quality, allowsUnblock: false)
                guard self.crossfadeToken == token else { return }
                guard let entry else { self.crossfadeLookup = false; self.crossfadeRetryAfter = ProcessInfo.processInfo.systemUptime + 2; return }
                let lease = await AudioCache.shared.retain(entry)
                guard self.crossfadeToken == token else { self.releaseAudioCacheLease(lease); return }
                self.crossfadeLease = lease
                self.crossfadeCandidate = candidate
                self.crossfadeLookup = false
                self.crossfadeDeck.replaceCurrentItem(with: AVPlayerItem(url: entry.fileURL))
                self.updateStudioSpatialization()
                self.crossfadeDeck.volume = 0
            }
        }
        guard remaining <= length, crossfadeDeck.currentItem?.status == .readyToPlay else { return }
        if crossfadeStartedAt == nil {
            crossfadeStartedAt = seconds
            crossfadeLength = max(0.2, remaining)
            crossfadeDeck.play()
        }
        guard let start = crossfadeStartedAt, crossfadeDeck.timeControlStatus == .playing else { return }
        let fraction = Float(max(0, min(1, (seconds - start) / crossfadeLength)))
        engine.volume = volume * cos(fraction * .pi / 2)
        crossfadeDeck.volume = volume * sin(fraction * .pi / 2)
    }

    private var lastBassUpdate = -1.0
    private var lastPlaybackCheckpoint = ContinuousClock.now

    /// Live playback position straight from the player, for smooth per-frame
    /// karaoke highlighting (the published `progress` is intentionally coarse).
    var livePlaybackTime: TimeInterval {
        if appleTransport {
            let position = applePlaybackTime
            return position.isFinite && position >= 0 ? position : progress
        }
        let t = engine.currentTime().seconds
        return t.isFinite ? t : progress
    }
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var audioResourceLoader: CachingAudioResourceLoader?
    private var pendingAudioResourceLoader: CachingAudioResourceLoader?
    private var audioCacheLease: UUID?
    private var statusObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var resolveGeneration = 0
    @Published private(set) var appleMeterURL: URL?
    @Published private(set) var appleTempo = 0
    private var appleTransport = false
    private var appleMonitor: Task<Void, Never>?
    private var appleFailure: String?
    private var appleCatalogIDForRescue: String?
    private var appleAccessFailure = false
    private var sourceNetworkRefusal = false
    private var appleAttempt = -1
    private var applePlayer: MPMusicPlayerController = MPMusicPlayerController.applicationMusicPlayer
    private let catalogPlayer = ApplicationMusicPlayer.shared
    private var usesCatalogPlayer = false

    private var applePlaybackState: MPMusicPlaybackState {
        guard usesCatalogPlayer else { return applePlayer.playbackState }
        switch catalogPlayer.state.playbackStatus {
        case .playing: return .playing
        case .paused: return .paused
        case .stopped: return .stopped
        case .interrupted: return .interrupted
        case .seekingForward: return .seekingForward
        case .seekingBackward: return .seekingBackward
        @unknown default: return .interrupted
        }
    }

    private var applePlaybackTime: TimeInterval {
        get { usesCatalogPlayer ? catalogPlayer.playbackTime : applePlayer.currentPlaybackTime }
        set {
            if usesCatalogPlayer { catalogPlayer.playbackTime = newValue }
            else { applePlayer.currentPlaybackTime = newValue }
        }
    }
    /// Why the last playback URL request failed, when it failed in transit
    /// or the service refused it, rather than answering with no URL. Named
    /// in the 无法播放 toast, as on macOS (#209).
    private var lastResolveFailure: String?
    /// The code the service answered with when it gave no URL, named only
    /// when the song itself shows no reason it can't be played.
    private var lastRefusalCode: Int?
    private static let resolveLog = Logger(subsystem: "sb.moe.kumone", category: "playback")
    private var currentUnblockSourceID: AudioSourceID?
    /// The resolve generation that already spent its one reload after a
    /// failed item, so a reload that fails too gives up instead of looping.
    private var itemRetryGeneration: Int?
    private var directRetries: Set<URL> = []
    private var scrobbled = false
    private var startScrobbled = false

    // MARK: - Offline playback (downloads)

    /// The song that could not play because it is not on this device.
    @Published var offlineIssue: OfflinePlaybackIssue?
    /// Held while the player item reads a downloaded file, so the download
    /// cannot be deleted from under it.
    private var offlinePlaybackLease: OfflinePlaybackLease?
    private var offlineScan: Task<Void, Never>?
    private var offlineScanID = UUID()
    private var networkState = DownloadNetworkState.unknown
    private var networkObservation: AnyCancellable?
    private var offlineActivatedScope: String?

    // MARK: - Queue prefetch (song cache)

    /// Fills the cache with the next few songs while the network is free.
    private let queuePrefetcher = QueuePrefetcher()
    private var prefetchObservations: Set<AnyCancellable> = []
    private var prefetchUpdateScheduled = false

    private enum ResolvedURLLoadResult {
        case loaded
        case superseded
    }

    private init() {
        engine.actionAtItemEnd = .pause
        studioRate = min(1.5, max(0.5, UserDefaults.standard.object(forKey: "sosy.rate") as? Float ?? 1))
        SosyStudioPreferences.publish()
        sleepTimer.onDeadlineReached = { [weak self] in
            self?.pause()
        }
        volume = UserDefaults.standard.object(forKey: "player.volume") as? Float ?? 0.8
        engine.volume = volume
        repeatMode = UserDefaults.standard.string(forKey: "player.repeat")
            .flatMap(RepeatMode.init) ?? .off

        #if os(iOS)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("Failed to activate audio session: \(error)")
        }

        // Resume after interruptions (phone calls, WeChat voice messages, …).
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                self?.handleAudioInterruption(note)
            }
        }
        // Pause when the output route disappears (headphones unplugged).
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self,
                      let reasonValue = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }
                self.cancelCrossfade()
                if reason == .oldDeviceUnavailable, self.isPlaying { self.pause() }
            }
        }
        #endif

        timeObserver = engine.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.appleTransport, !self.isScrubbing else { return }
                let seconds = time.seconds
                guard seconds.isFinite else { return }

                // Lyrics need this cadence to stay in sync; the cursor itself
                // only publishes when the line actually changes.
                ListeningStats.shared.sample(self.currentTrack, position: seconds, playing: self.isPlaying && self.engine.rate > 0 && !self.isBuffering)
                if self.isPlaying {
                    self.updateStudioBeat(at: seconds)
                    self.updateCrossfade(at: seconds)
                }
                if abs(seconds - self.lastBassUpdate) >= 0.5 {
                    self.lastBassUpdate = seconds
                    let spectrum = AudioSpectrum.shared
                    SettingsManager.shared.updateSmartBass(level: spectrum.isLive ? (spectrum.level(at: 0) + spectrum.level(at: 1) + spectrum.level(at: 2)) / 3 : nil)
                }

                // The scrubber does not. Publishing the position every tick
                // re-renders it — and SwiftUI rebuilds the display list for the
                // whole tree each time — to move the thumb a fraction of a
                // pixel. Half a second is still smoother than the eye needs.
                if abs(seconds - self.progress) > 0.45 {
                    self.progress = seconds
                    NowPlayingManager.shared.updateElapsed(seconds, rate: self.isPlaying ? Double(self.studioRate) : 0)
                }
                if self.isPlaying, self.lastPlaybackCheckpoint.duration(to: .now) >= .seconds(20) {
                    self.persistState()
                }
            }
        }

        lyricTimeObserver = engine.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 60), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.appleTransport, !self.isScrubbing, self.lyrics != nil,
                      time.seconds.isFinite else { return }
                self.updateLyricsCursor(at: time.seconds)
            }
        }

        statusObservation = engine.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                self?.isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            }
        }

        NowPlayingManager.shared.attach(to: self, avPlayer: engine)
        offlineActivatedScope = AccountStore.shared.offlineScope
        networkObservation = DownloadManager.shared.$network.removeDuplicates().sink { [weak self] network in
            self?.networkState = network
        }
        observePrefetchInputs()
        // The cache keeps its default limit until something writes to it, and
        // trims to that on every release; a cache-only session must not lose
        // songs on the way.
        if SettingsManager.shared.enableAudioCache {
            Task { try? await AudioCache.shared.enforce(maximumSizeMB: await SettingsManager.shared.effectiveAudioCacheSizeMB()) }
        }
        restoreState()
    }

    /// Set while the user drags the seek bar so the time observer doesn't fight the thumb.
    var isScrubbing = false

    #if os(iOS)
    private var wasPlayingBeforeInterruption = false

    private func handleAudioInterruption(_ note: Notification) {
        guard let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        switch type {
        case .began:
            cancelCrossfade()
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying {
                // The system already silenced us; sync our state and UI.
                isPlaying = false
                NowPlayingManager.shared.updateElapsed(progress, rate: 0)
                persistState()
            }
        case .ended:
            let optionsValue = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            guard wasPlayingBeforeInterruption, options.contains(.shouldResume) else { return }
            wasPlayingBeforeInterruption = false
            try? AVAudioSession.sharedInstance().setActive(true)
            playStudio()
            isPlaying = true
            NowPlayingManager.shared.updateElapsed(progress, rate: Double(studioRate))
        @unknown default:
            break
        }
    }
    #endif

    // MARK: - Entry points

    /// - Parameter context: the place these tracks came from. Supplying it
    ///   lists that place in the Dock menu's recently played section; callers
    ///   playing an ad-hoc selection (search results, a single track) omit it.
    func play(tracks: [Track], source: PlaySource, startAt track: Track? = nil,
              context: PlayContext? = nil) {
        guard !tracks.isEmpty else { return }
        if let context { recordRecent(context) }
        isFMMode = false
        queue = tracks
        self.source = source
        playNextList.removeAll()
        let startTrack = track ?? tracks[0]
        if shuffleEnabled {
            reshuffle(keeping: startTrack)
            currentIndex = 0
        } else {
            currentIndex = tracks.firstIndex(where: { $0.id == startTrack.id }) ?? 0
        }
        guard activeQueue.indices.contains(currentIndex) else { return }
        startPlaying(activeQueue[currentIndex])
    }

    func playTrack(_ track: Track) {
        if let idx = activeQueue.firstIndex(where: { $0.id == track.id }) {
            currentIndex = idx
            startPlaying(track)
        } else {
            play(tracks: [track], source: .none)
        }
    }

    /// Insert a track right after the current one.
    func addToPlayNext(_ track: Track, playNow: Bool = false) {
        playNextList.append(track)
        if playNow || currentTrack == nil {
            advanceToNext(userInitiated: true)
        } else {
            ToastCenter.shared.show(String(localized: "已添加到下一首播放"))
        }
    }

    func togglePlayPause() {
        guard let track = currentTrack else { return }
        if sourceRescue != nil {
            retrySource()
            return
        }
        if isPlaying {
            pause()
            return
        } else if duration > 0, progress >= duration {
            startPlaying(track)
            return
        } else if appleTransport {
            isPlaying = true
            if usesCatalogPlayer {
                let generation = resolveGeneration
                Task {
                    do { try await catalogPlayer.play() }
                    catch {
                        guard generation == resolveGeneration, appleTransport, usesCatalogPlayer else { return }
                        let failure = error as NSError
                        appleFailure = "MusicKit resume: \(failure.localizedDescription) [\(failure.domain): \(failure.code)]"
                        isPlaying = false
                        ToastCenter.shared.show(appleFailure ?? "Apple Music could not resume.")
                    }
                }
            } else { applePlayer.play() }
        } else if engine.currentItem == nil {
            // Restored session: re-resolve the source.
            startPlaying(track, resumeAt: progress)
            return
        } else {
            playStudio()
            isPlaying = true
            scrobbleStartIfNeeded()
        }
        NowPlayingManager.shared.updateElapsed(progress, rate: isPlaying ? (appleTransport ? 1 : Double(studioRate)) : 0)
    }

    func pauseForAppleLibrary() {
        stopAppleTransport()
        resolveGeneration += 1
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        pause()
    }

    func pause() {
        cancelCrossfade()
        if appleTransport {
            if usesCatalogPlayer { catalogPlayer.pause() }
            else { applePlayer.pause() }
        }
        engine.pause()
        isPlaying = false
        AudioSpectrum.shared.reset()
        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
        persistState()
    }

    func next() {
        advanceToNext(userInitiated: true)
    }

    func previous() {
        if isFMMode { return }
        if progress > 4 || activeQueue.isEmpty {
            seek(to: 0)
            return
        }
        var idx = currentIndex - 1
        if idx < 0 {
            guard repeatMode == .all else {
                seek(to: 0)
                return
            }
            idx = activeQueue.count - 1
        }
        currentIndex = idx
        startPlaying(activeQueue[idx])
    }

    /// Recomputes the current lyric line, publishing only on a change.
    /// The lead makes a line light up just before it is sung.
    private func updateLyricsCursor(at seconds: TimeInterval) {
        let index = lyrics?.activeIndex(at: seconds + (UserDefaults.standard.object(forKey: "sosy.lyricsLead") as? Double ?? 0.0))
        if index != lyricsCursor.activeIndex {
            lyricsCursor.activeIndex = index
        }
    }

    func seek(to seconds: TimeInterval, completion: (@MainActor () -> Void)? = nil) {
        cancelCrossfade()
        if appleTransport {
            applePlaybackTime = seconds
            progress = seconds
            updateLyricsCursor(at: seconds)
            completion?()
            return
        }
        progress = seconds
        updateLyricsCursor(at: seconds)
        engine.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            guard let completion else { return }
            Task { @MainActor in completion() }
        }
        NowPlayingManager.shared.updateElapsed(seconds, rate: isPlaying ? (appleTransport ? 1 : Double(studioRate)) : 0)
        persistState()
    }

    func toggleShuffle() {
        guard !isFMMode else { return }
        shuffleEnabled.toggle()
        guard let current = currentTrack else { return }
        if shuffleEnabled {
            reshuffle(keeping: current)
            currentIndex = 0
        } else {
            currentIndex = queue.firstIndex(where: { $0.id == current.id }) ?? 0
        }
    }

    func cycleRepeatMode() {
        guard !isFMMode else { return }
        repeatMode = repeatMode.next
    }

    /// Single-button mode cycle for the iOS minimal transport row:
    /// sequential → loop all → loop one → shuffle → sequential.
    func cyclePlaybackMode() {
        guard !isFMMode else { return }
        if shuffleEnabled {
            toggleShuffle()
            repeatMode = .off
        } else {
            switch repeatMode {
            case .off:
                repeatMode = .all
            case .all:
                repeatMode = .one
            case .one:
                repeatMode = .off
                toggleShuffle()
            }
        }
    }

    /// Jump to a track in the upcoming list (queue panel click).
    func jumpTo(_ track: Track) {
        if let nextIdx = playNextList.firstIndex(where: { $0.id == track.id }) {
            playNextList.removeSubrange(0...nextIdx)
            startPlaying(track)
            return
        }
        if let idx = activeQueue.firstIndex(where: { $0.id == track.id }) {
            currentIndex = idx
            startPlaying(track)
        }
    }

    func removeFromUpcoming(_ track: Track) {
        if let idx = playNextList.firstIndex(where: { $0.id == track.id }) {
            playNextList.remove(at: idx)
            return
        }
        if let idx = queue.firstIndex(where: { $0.id == track.id }), idx != currentIndex || shuffleEnabled {
            queue.remove(at: idx)
        }
        if let idx = shuffledQueue.firstIndex(where: { $0.id == track.id }) {
            shuffledQueue.remove(at: idx)
        }
    }

    /// Queue rows carry their occurrence, so a repeated song selects the row
    /// the listener clicked rather than its first occurrence.
    func jumpToUpcoming(at index: Int, matching trackID: Int) {
        guard let selected = upcomingCandidate(at: index, matching: trackID) else { return }
        switch selected.origin {
        case .inserted(let offset):
            playNextList.removeSubrange(0...offset)
        case .queue(let offset):
            if !playNextList.isEmpty { playNextList.removeAll() }
            currentIndex = offset
        case .fm: return
        }
        startPlaying(selected.track)
    }

    /// Removes the row itself: a repeated song leaves the occurrence the
    /// listener chose, not its first one, so the current index stays put.
    func removeUpcoming(at index: Int, matching trackID: Int) {
        guard let selected = upcomingCandidate(at: index, matching: trackID) else { return }
        switch selected.origin {
        case .inserted(let offset): playNextList.remove(at: offset)
        case .queue(let offset): removeQueueRow(at: offset, trackID: selected.track.id)
        case .fm: return
        }
    }

    /// The row sits after the current index in the active order; the other
    /// order drops one copy of the same song so both stay the same length.
    private func removeQueueRow(at offset: Int, trackID: Int) {
        if shuffleEnabled {
            shuffledQueue.remove(at: offset)
            if let idx = queue.firstIndex(where: { $0.id == trackID }) { queue.remove(at: idx) }
        } else {
            queue.remove(at: offset)
            if let idx = shuffledQueue.firstIndex(where: { $0.id == trackID }) { shuffledQueue.remove(at: idx) }
        }
    }

    /// The row at `index` of `upcomingTracks`, if it still shows `trackID`.
    private func upcomingCandidate(at index: Int, matching trackID: Int) -> PlaybackQueueCandidate? {
        let candidates = PlaybackQueuePlan.next(queue: activeQueue, currentIndex: currentIndex, inserted: playNextList,
                                                fm: [], isFM: false, repeatAll: false, limit: max(0, index + 1))
        guard candidates.indices.contains(index), candidates[index].track.id == trackID else { return nil }
        return candidates[index]
    }

    // MARK: - Personal FM

    func startFM() {
        guard !isFMMode || !isPlaying else { return }
        recordRecent(.fm)
        isFMMode = true
        shuffleEnabled = false
        repeatMode = .off
        queue = []
        shuffledQueue = []
        playNextList = []
        currentIndex = -1
        source = .none
        Task { await fmAdvance() }
    }

    func fmNext() {
        guard isFMMode else { return }
        Task { await fmAdvance() }
    }

    func fmTrash() {
        guard isFMMode, let track = currentTrack else { return }
        Task {
            await fmAdvance()
            if AccountStore.shared.hasAuthCookie { try? await MusicAPI.fmTrash(id: track.id) }
        }
    }

    private func fmTracks() async throws -> [Track] {
        if AccountStore.shared.hasAuthCookie { return try await MusicAPI.personalFM() }
        let publicTracks = try await MusicAPI.personalizedNewSongs(limit: 30)
        return publicTracks.shuffled()
    }

    private func fmAdvance() async {
        if usesOfflineQueue {
            advanceOffline()
            return
        }
        if fmUpcoming.isEmpty {
            for attempt in 0..<3 {
                if let tracks = try? await fmTracks(), !tracks.isEmpty {
                    fmUpcoming = tracks
                    break
                }
                if attempt == 2 {
                    ToastCenter.shared.show(String(localized: "获取私人漫游数据失败"))
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        guard !fmUpcoming.isEmpty else { return }
        let track = fmUpcoming.removeFirst()
        startPlaying(track)
        if fmUpcoming.count < 1 {
            if let more = try? await fmTracks() {
                fmUpcoming.append(contentsOf: more)
            }
        }
    }

    // MARK: - Advancing

    private func advanceToNext(userInitiated: Bool) {
        if usesOfflineQueue, !nextCandidates().isEmpty {
            advanceOffline()
            return
        }
        if isFMMode {
            Task { await fmAdvance() }
            return
        }
        if !playNextList.isEmpty {
            let track = playNextList.removeFirst()
            startPlaying(track)
            return
        }
        guard !activeQueue.isEmpty else {
            if !userInitiated {
                isPlaying = false
                NowPlayingManager.shared.updateElapsed(progress, rate: 0)
            }
            return
        }
        var idx = currentIndex + 1
        if idx >= activeQueue.count {
            guard repeatMode == .all else {
                if userInitiated {
                    ToastCenter.shared.show(String(localized: "已经是最后一首了"))
                } else {
                    isPlaying = false
                    NowPlayingManager.shared.updateElapsed(progress, rate: 0)
                }
                return
            }
            idx = 0
        }
        currentIndex = idx
        startPlaying(activeQueue[idx])
    }

    private func handleItemEnded() {
        scrobbleIfNeeded(completed: true)

        if sleepTimer.consumeEndOfCurrentTrack() {
            progress = duration
            updateLyricsCursor(at: duration)
            pause()
            engine.replaceCurrentItem(with: nil)
            releaseCurrentPlaybackResources()
            return
        }

        guard isPlaying else { return }
        if duration.isFinite, duration > 0 {
            progress = duration
            updateLyricsCursor(at: duration)
        }

        if repeatMode == .one, !isFMMode {
            if appleTransport, let track = currentTrack {
                startPlaying(track)
                return
            }
            scrobbled = false
            startScrobbled = false
            let generation = resolveGeneration
            seek(to: 0) { [weak self] in
                guard let self, self.resolveGeneration == generation, self.isPlaying else { return }
                self.playStudio()
                self.scrobbleStartIfNeeded()
            }
            return
        }
        if let candidate = crossfadeCandidate, crossfadeStartedAt != nil,
           crossfadeDeck.timeControlStatus == .playing, nextCandidates().first == candidate {
            let position = crossfadeDeck.currentTime().seconds
            if position.isFinite, position > 0 {
                switch candidate.origin {
                case .inserted(let index): playNextList.remove(at: index)
                case .queue(let index): currentIndex = index
                case .fm: cancelCrossfade(); advanceToNext(userInitiated: false); return
                }
                startPlaying(candidate.track, resumeAt: position)
                return
            }
        }
        cancelCrossfade()
        advanceToNext(userInitiated: false)
    }

    // MARK: - Source resolution

    private func startPlaying(_ track: Track,
                              localLease: OfflinePlaybackLease? = nil, resumeAt: TimeInterval = 0,
                              selectedStream: ResolvedAudioSource? = nil) {
        cancelCrossfade()
        stopAppleTransport()
        SettingsManager.shared.updateSmartBass(level: nil)
        lastBassUpdate = -1
        studioBassHistory.removeAll()
        studioBeatPeriod = nil
        studioLastBeatAnalysis = -10
        offlineScan?.cancel()
        offlineScan = nil
        offlineScanID = UUID()
        offlineIssue = nil
        pendingAudioResourceLoader?.cancel()
        pendingAudioResourceLoader = nil
        scrobbleIfNeeded(completed: false)
        // Silence the outgoing song now rather than when the next one is
        // ready: resolving its URL can take seconds, and meanwhile the old
        // item would keep playing under the new song's title and lyrics.
        if engine.currentItem != nil {
            engine.replaceCurrentItem(with: nil)
            releaseCurrentPlaybackResources()
        }
        sourceRescue = nil
        appleCatalogIDForRescue = track.appleCatalogID
        appleAccessFailure = false
        sourceNetworkRefusal = false
        stallCheck?.cancel()
        lyricPreparation?.cancel()
        availableAudioFormats = []
        supportsTrackHaptics = false
        recordingISRC = nil
        currentTrack = track
        playbackAccountID = AccountStore.shared.profile?.userId
        progress = resumeAt
        duration = track.duration
        servedQuality = nil
        actualAudioFormat = "Not reported"
        unblockSource = nil
        currentUnblockSourceID = nil
        directRetries.removeAll()
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        isTrial = false
        lyrics = nil
        scrobbled = false
        startScrobbled = false
        isPlaying = true
        lyricsCursor.activeIndex = nil
        // Before the URL is even resolved: holds the bars still rather than
        // letting them fall back to the decorative animation for the moment it
        // takes to find out whether this source can be tapped.
        AudioSpectrum.shared.beginPreparing()
        resolveGeneration += 1
        let generation = resolveGeneration
        NowPlayingManager.shared.updateMetadata(for: track, duration: track.duration)
        persistState()

        lyricPreparation = Task {
            await loadLyrics(for: track, generation: generation)
        }
        Task {
            guard generation == resolveGeneration, isPlaying else { return }
            if let selectedStream {
                currentUnblockSourceID = selectedStream.id
                unblockSource = selectedStream.displayName
                _ = await loadResolvedURL(track, url: selectedStream.url, durationMS: nil, generation: generation, resumeAt: resumeAt)
            } else {
                await resolveAndLoad(track, generation: generation, localLease: localLease, resumeAt: resumeAt)
            }
        }
    }

    // Start the lyric request with source resolution and allow a short grace
    // period before audible playback for already-fetched timestamps.
    private func waitForLyrics(generation: Int) async -> Bool {
        for _ in 0..<60 {
            if lyrics != nil || generation != resolveGeneration || !isPlaying || Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return generation == resolveGeneration && isPlaying && !Task.isCancelled
    }

    /// - Parameter skipsLocalCopies: set when the downloaded or cached copy
    ///   just failed to play, so the reload fetches the song again instead
    ///   of the same file.
    private func resolveAndLoad(_ track: Track, generation: Int,
                                localLease: OfflinePlaybackLease? = nil,
                                skipsLocalCopies: Bool = false,
                                resumeAt: TimeInterval = 0) async {
        let quality = SettingsManager.shared.audioQuality.rawValue
        let allowsUnblock = false
        let cacheEnabled = SettingsManager.shared.enableAudioCache && !skipsLocalCopies
        lastResolveFailure = nil
        lastRefusalCode = nil
        if appleAttempt != generation { appleFailure = nil }

        if track.appleCatalogID != nil || track.appleLibraryID != nil {
            if await resolveAppleProvider(track, generation: generation, resumeAt: resumeAt) { return }
            guard generation == resolveGeneration, isPlaying else { return }
            guard generation == resolveGeneration, isPlaying else { return }
            handleUnplayable(track)
            return
        }

        // A downloaded copy beats the network, and is all there is without one.
        if !skipsLocalCopies, let lease = await acquireOfflineLease(for: track, generation: generation, reusing: localLease) {
            await playOfflineFile(lease, for: track, generation: generation, resumeAt: resumeAt)
            return
        }
        guard generation == resolveGeneration else { return }

        if cacheEnabled {
            do {
                // A copy from a third-party source is not played ahead of
                // the service: it was cached when the service once refused
                // the song, often for a moment, and would otherwise stand in
                // for it from then on. It is still played below, once the
                // service refuses again.
                if let cached = try await AudioCache.shared.entry(
                    for: track.id,
                    requestedQuality: quality,
                    allowsUnblock: false
                ) {
                    guard generation == resolveGeneration else { return }
                    let lease = await AudioCache.shared.retain(cached)
                    guard generation == resolveGeneration else {
                        releaseAudioCacheLease(lease)
                        return
                    }
                    servedQuality = cached.metadata.servedQuality
                    if case .unblock(let source) = cached.metadata.source {
                        unblockSource = source
                    }
                    _ = await installResolvedAsset(
                        AVURLAsset(url: cached.fileURL),
                        for: track,
                        generation: generation,
                        durationMS: nil,
                        cacheLease: lease,
                        resumeAt: resumeAt
                    )
                    return
                }
            } catch {
                print("Audio cache lookup failed: \(error)")
            }
        }

        // Without a network, the cache is the last place to look.
        guard generation == resolveGeneration, isPlaying else { return }

        if usesOfflineQueue {
            if cacheEnabled, await loadFallbackCache(for: track, generation: generation, allowsUnblock: allowsUnblock, resumeAt: resumeAt) { return }
            guard generation == resolveGeneration else { return }
            unavailableOffline(track, generation: generation)
            return
        }

        var data: SongURLData?
        var requestedLevels: Set<String> = []
        for level in [quality, AudioQuality.lossless.rawValue, AudioQuality.exhigh.rawValue, AudioQuality.standard.rawValue]
        where requestedLevels.insert(level).inserted {
            guard generation == resolveGeneration, !Task.isCancelled, isPlaying else { return }
            do {
                let candidate = try await MusicAPI.songURLRetrying(ids: [track.id], level: level).first
                if data == nil { data = candidate }
                if candidate?.code == -460 {
                    sourceNetworkRefusal = true
                    lastRefusalCode = -460
                    break
                }
                if let candidate, let raw = candidate.url, Self.streamURL(raw) != nil {
                    data = candidate
                    if candidate.freeTrialInfo == nil { break }
                }
            } catch {
                guard generation == resolveGeneration, !Task.isCancelled else { return }
                lastResolveFailure = error.localizedDescription
                Self.resolveLog.error("Playback URL for \(track.id) failed: \(String(describing: error))")
                if let apiError = error as? MusicAPIError,
                   case .business(let code, let message) = apiError,
                   code == -460 || message?.contains("网络环境存在风险") == true {
                    sourceNetworkRefusal = true
                    break
                }
                if ConnectivityFailure.matches(error),
                   let lease = await acquireOfflineLease(for: track, generation: generation, anyQuality: true) {
                    await playOfflineFile(lease, for: track, generation: generation, resumeAt: resumeAt)
                    return
                }
            }
        }
        guard generation == resolveGeneration else { return }

        var resolvedURL: URL?
        if let urlString = data?.url {
            resolvedURL = Self.streamURL(urlString)
        } else if let code = data?.code, code != 200 {
            lastRefusalCode = code
        }

        if sourceNetworkRefusal,
           let lease = await acquireOfflineLease(for: track, generation: generation, anyQuality: true) {
            await playOfflineFile(lease, for: track, generation: generation, resumeAt: resumeAt)
            return
        }
        guard generation == resolveGeneration, isPlaying else { return }

        // Before presenting Source Rescue, look for a full cached copy from
        // the same provider. A different provider requires confirmation.
        if resolvedURL == nil || data?.freeTrialInfo != nil, cacheEnabled,
           await loadFallbackCache(for: track, generation: generation, allowsUnblock: allowsUnblock, resumeAt: resumeAt) {
            return
        }
        guard generation == resolveGeneration else { return }


        guard let url = resolvedURL, data?.freeTrialInfo == nil else {
            handleUnplayable(track)
            return
        }

        servedQuality = data?.level
        _ = await loadResolvedURL(track, url: url, durationMS: data?.time, generation: generation, resumeAt: resumeAt)
    }

    private static func streamURL(_ raw: String) -> URL? {
        guard var components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        components.scheme = "https"
        return components.url
    }

    private func stopAppleTransport() {
        appleMonitor?.cancel()
        appleMonitor = nil
        if appleTransport {
            if usesCatalogPlayer { catalogPlayer.stop() }
            else { applePlayer.stop() }
        }
        usesCatalogPlayer = false
        appleTransport = false
        appleMeterURL = nil
        appleTempo = 0
    }

    private func playExactLocalAppleCopy(_ track: Track, catalogID: String, generation: Int, resumeAt: TimeInterval) async -> Bool {
        guard generation == resolveGeneration, isPlaying,
              let local = MPMediaQuery.songs().items?.first(where: {
                  $0.playbackStoreID == catalogID && !$0.isCloudItem && !$0.hasProtectedAsset && $0.assetURL != nil
              }),
              let url = local.assetURL else { return false }
        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.isPlayable)) == true,
              generation == resolveGeneration, isPlaying else { return false }
        let result = await installResolvedAsset(asset, for: track, generation: generation,
                                               durationMS: track.durationMS, resumeAt: resumeAt)
        guard case .loaded = result, generation == resolveGeneration else { return false }
        appleAccessFailure = false
        appleFailure = nil
        unblockSource = "On-device Music Library"
        return true
    }

    private func resolveAppleProvider(_ track: Track, generation: Int, resumeAt: Double, mediaPlayerRetry: Bool = false) async -> Bool {
        guard (track.appleCatalogID != nil || track.appleLibraryID != nil || SettingsManager.shared.appleProviderEnabled),
              mediaPlayerRetry || appleAttempt != generation,
              resolveGeneration == generation, isPlaying else { return false }
        appleAttempt = generation
        do {
            let current = MusicAuthorization.currentStatus
            let permission = current == .notDetermined ? await MusicAuthorization.request() : current
            guard generation == resolveGeneration, isPlaying else { return false }
            guard permission == .authorized else {
                appleFailure = "Allow SosyMix to access Media & Apple Music in iPhone Settings."
                return false
            }
            let libraryItem: MPMediaItem?
            if let libraryID = track.appleLibraryID {
                libraryItem = MPMediaItem.libraryItem(libraryID)
            } else if let catalogID = track.appleCatalogID {
                // PlaybackStoreID is not a reliably filterable MediaPlayer property.
                // Catalog results go directly through the store queue.
                _ = catalogID
                libraryItem = nil
            } else {
                libraryItem = nil
            }
            if let item = libraryItem, !item.hasProtectedAsset, let url = item.assetURL {
                let asset = AVURLAsset(url: url)
                if (try? await asset.load(.isPlayable)) == true {
                    guard generation == resolveGeneration, isPlaying else { return false }
                    let result = await installResolvedAsset(asset, for: track, generation: generation,
                                                          durationMS: track.durationMS, resumeAt: resumeAt)
                    if case .loaded = result {
                        unblockSource = "Apple Music Library"
                        return true
                    }
                    guard generation == resolveGeneration, isPlaying else { return false }
                }
            }
            var resolvedCatalogID = track.appleCatalogID
            let playbackQueue: MPMusicPlayerQueueDescriptor
            applePlayer = MPMusicPlayerController.applicationMusicPlayer
            if let libraryID = track.appleLibraryID, let item = MPMediaItem.libraryItem(libraryID) {
                let queue = MPMusicPlayerMediaItemQueueDescriptor(itemCollection: MPMediaItemCollection(items: [item]))
                queue.startItem = item
                playbackQueue = queue
            } else {
                let catalogID: String
                if let direct = track.appleCatalogID {
                    catalogID = direct
                } else {
                    let match = try await AppleMatchCache.shared.match(track)
                    guard generation == resolveGeneration, isPlaying else { return false }
                    guard let match else {
                        appleFailure = "No matching recording was found in the Apple Music catalog."
                        return false
                    }
                    catalogID = match
                }
                guard generation == resolveGeneration, isPlaying, !catalogID.isEmpty else { return false }
                resolvedCatalogID = catalogID
                appleCatalogIDForRescue = catalogID
                let queue = MPMusicPlayerStoreQueueDescriptor(storeIDs: [catalogID])
                queue.startItemID = catalogID
                if resumeAt > 0 { queue.setStartTime(resumeAt, forItemWithStoreID: catalogID) }
                playbackQueue = queue
            }
            engine.pause()
            var catalogStartError: String?
            var catalogTokenFailed = false
            if !mediaPlayerRetry, let id = resolvedCatalogID, libraryItem == nil {
                do {
                    let subscription = try await MusicSubscription.current
                    guard generation == resolveGeneration, isPlaying, !Task.isCancelled else { return false }
                    guard subscription.canPlayCatalogContent else {
                        appleFailure = "MusicKit reports no catalog playback access for this app. Check the Apple Music subscription and signing App ID."
                        return false
                    }
                    let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
                    let song = try await request.response().items.first
                    guard generation == resolveGeneration, isPlaying, !Task.isCancelled else { return false }
                    guard let song else {
                        throw URLError(.resourceUnavailable)
                    }
                    catalogPlayer.stop()
                    catalogPlayer.queue = ApplicationMusicPlayer.Queue(for: [song], startingAt: song)
                    catalogPlayer.state.repeatMode = MusicPlayer.RepeatMode.none
                    catalogPlayer.state.shuffleMode = MusicPlayer.ShuffleMode.off
                    usesCatalogPlayer = true
                    appleTransport = true
                    guard await waitForLyrics(generation: generation) else { return false }
                    try await catalogPlayer.play()
                    guard generation == resolveGeneration else { return false }
                    guard isPlaying, !Task.isCancelled else {
                        stopAppleTransport()
                        return false
                    }
                    if resumeAt > 0 { applePlaybackTime = resumeAt }
                    if let length = song.duration, length > 0 {
                        duration = length
                        NowPlayingManager.shared.updateMetadata(for: track, duration: length)
                    }
                    availableAudioFormats = (song.audioVariants ?? []).compactMap { variant in
                        switch variant {
                        case .lossless: "Lossless"
                        case .highResolutionLossless: "Hi-Res Lossless"
                        case .dolbyAtmos: "Dolby Atmos"
                        default: nil
                        }
                    }
                    recordHapticsISRC(song.isrc, generation: generation)
                } catch {
                    guard generation == resolveGeneration else { return false }
                    stopAppleTransport()
                    guard isPlaying, !Task.isCancelled else { return false }
                    let failure = error as NSError
                    catalogTokenFailed = failure.domain == "MusicKit.MusicTokenRequestError"
                    catalogStartError = "MusicKit: \(failure.localizedDescription) [\(failure.domain): \(failure.code)]"
                }
            }
            if !usesCatalogPlayer {
                applePlayer.stop()
                applePlayer.setQueue(with: playbackQueue)
                do { try await applePlayer.prepareToPlay() }
                catch {
                    guard generation == resolveGeneration, isPlaying, !Task.isCancelled else { return false }
                    applePlayer.stop()
                    // Retry via the application queue controller with a fresh queue.
                    // The two controllers share Apple's playback service, so this
                    // cannot repair a recording that the service itself refuses.
                    applePlayer = MPMusicPlayerController.applicationQueuePlayer
                    applePlayer.stop()
                    if let id = resolvedCatalogID, track.appleLibraryID == nil {
                        applePlayer.setQueue(with: [id])
                    } else {
                        applePlayer.setQueue(with: playbackQueue)
                    }
                    do { try await applePlayer.prepareToPlay() }
                    catch {
                        guard generation == resolveGeneration else { return false }
                        applePlayer.stop()
                        await AppleMatchCache.shared.forget(track)
                        if let catalogStartError {
                            let failure = error as NSError
                            appleAccessFailure = catalogTokenFailed
                                && failure.domain == "MPMusicPlayerControllerErrorDomain" && failure.code == 6
                            appleFailure = "\(catalogStartError); MediaPlayer: \(failure.localizedDescription) [\(failure.domain): \(failure.code)]"
                            if appleAccessFailure, let id = resolvedCatalogID,
                               await playExactLocalAppleCopy(track, catalogID: id, generation: generation, resumeAt: resumeAt) {
                                return true
                            }
                            return false
                        }
                        throw error
                    }
                }
                guard generation == resolveGeneration, isPlaying else { return false }
                appleTransport = true
                engine.pause()
                applePlayer.repeatMode = .none
                if resumeAt > 0 { applePlaybackTime = resumeAt }
                guard await waitForLyrics(generation: generation) else { return false }
                applePlayer.play()
            }
            guard generation == resolveGeneration, isPlaying, !Task.isCancelled else { return false }
            appleTransport = true
            if !usesCatalogPlayer, let id = resolvedCatalogID {
                Task {
                    let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
                    if let song = try? await request.response().items.first, generation == resolveGeneration, appleTransport,
                       let code = song.isrc, !code.isEmpty {
                        recordHapticsISRC(code, generation: generation)
                    }
                }
            }
            unblockSource = "Apple Music"
            isTrial = false
            servedQuality = nil
            actualAudioFormat = "Not reported"
            NowPlayingManager.shared.updateElapsed(resumeAt, rate: 0)
            AudioSpectrum.shared.markUntappable()
            appleMonitor?.cancel()
            appleMonitor = Task { [weak self] in
                var hasPlayed = false
                var startupTicks = 0
                var lastPosition = max(0, resumeAt)
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 33_333_333)
                    guard !Task.isCancelled, let self, self.appleTransport, self.resolveGeneration == generation else { return }
                    let state = self.applePlaybackState
                    if state == .playing {
                        if !hasPlayed {
                            NowPlayingManager.shared.updateElapsed(self.applePlaybackTime, rate: 1)
                        }
                        if !hasPlayed, !self.usesCatalogPlayer, let item = self.applePlayer.nowPlayingItem {
                            if item.playbackDuration > 0 {
                                self.duration = item.playbackDuration
                                NowPlayingManager.shared.updateMetadata(for: track, duration: item.playbackDuration)
                                NowPlayingManager.shared.updateElapsed(self.applePlaybackTime, rate: 1)
                            }
                            self.appleMeterURL = item.hasProtectedAsset ? nil : item.assetURL
                            self.appleTempo = item.beatsPerMinute
                        }
                        if !hasPlayed, let next = self.nextCandidates().first?.track, next.id != track.id, next.appleCatalogID == nil, next.appleLibraryID == nil {
                            Task(priority: .utility) { _ = try? await AppleMatchCache.shared.match(next) }
                        }
                        hasPlayed = true
                        self.isPlaying = true
                        let seconds = self.applePlaybackTime
                        if seconds.isFinite, seconds >= 0, !self.isScrubbing {
                            ListeningStats.shared.sample(track, position: seconds, playing: true)
                            lastPosition = seconds
                            if abs(self.progress - seconds) >= 0.2 { self.progress = seconds }
                            self.updateLyricsCursor(at: seconds)
                        }
                    } else if hasPlayed && (state == .stopped || state == .paused) {
                        let itemDuration = self.usesCatalogPlayer ? 0 : (self.applePlayer.nowPlayingItem?.playbackDuration ?? 0)
                        let length = itemDuration > 0 ? itemDuration : self.duration
                        let nearEnd = length.isFinite && length > 0 && lastPosition >= max(0, length - 1.5)
                        // MediaPlayer may pause rather than stop at the end of a single-item queue.
                        // Explicit pauses/interruption already clear the playback intent.
                        if self.isPlaying && nearEnd {
                            self.handleItemEnded()
                            return
                        }
                        if self.isPlaying && state == .stopped {
                            self.appleFailure = "Apple Music stopped before the end of the recording."
                            self.appleMonitor = nil
                            self.stopAppleTransport()
                            self.progress = lastPosition
                            guard self.resolveGeneration == generation, self.isPlaying else { return }
                            self.handleUnplayable(track)
                            return
                        }
                        if self.isPlaying { self.pause() }
                    } else if !hasPlayed && self.isPlaying {
                        startupTicks += 1
                        if startupTicks >= 360 {
                            self.appleFailure = "Apple Music could not start playback. Check your subscription and this song’s availability."
                            let retryMediaPlayer = self.usesCatalogPlayer
                            self.appleMonitor = nil
                            self.stopAppleTransport()
                            if retryMediaPlayer,
                               await self.resolveAppleProvider(track, generation: generation, resumeAt: resumeAt, mediaPlayerRetry: true) { return }
                            guard self.resolveGeneration == generation, self.isPlaying else { return }
                            self.handleUnplayable(track)
                            return
                        }
                    }
                }
            }
            return true
        } catch {
            if resolveGeneration == generation {
                stopAppleTransport()
                let failure = error as NSError
                appleFailure = "Apple Music: \(failure.localizedDescription) [\(failure.domain): \(failure.code)]"
            }
            return false
        }
    }

    private func handleUnplayable(_ track: Track) {
        guard isPlaying, currentTrack?.id == track.id else { return }
        let live = livePlaybackTime
        let position = max(progress, live.isFinite ? live : progress)
        let reason = appleFailure ?? lastResolveFailure ?? lastRefusalCode.map { "Source response: \($0)" }
        let isrc = recordingISRC
        pause()
        stopAppleTransport()
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        progress = position
        NowPlayingManager.shared.updateElapsed(position, rate: 0)
        persistState()
        sourceRescue = SourceRescue(track: track, position: position, reason: reason, isrc: isrc,
                                  appleCatalogID: appleCatalogIDForRescue, appleAccessFailure: appleAccessFailure,
                                  sourceNetworkRefusal: sourceNetworkRefusal)
        showNowPlaying = true
    }

    private func loadResolvedURL(
        _ track: Track,
        url: URL,
        durationMS: Int?,
        generation: Int,
        resumeAt: TimeInterval = 0,
        directPlayback: Bool = false
    ) async -> ResolvedURLLoadResult {
        // Skip a CDN host that just failed to connect (see CDNHost).
        let remote = CDNHost.preferred(for: url)

        var asset = AVURLAsset(url: remote)
        var resourceLoader: CachingAudioResourceLoader?
        if !directPlayback, SettingsManager.shared.enableAudioCache, !isTrial {
            let cacheLimitMB = await SettingsManager.shared.effectiveAudioCacheSizeMB()
            guard generation == resolveGeneration else { return .superseded }
            let source: AudioCacheSource = unblockSource.map(AudioCacheSource.unblock) ?? .origin
            do {
                let loader = try CachingAudioResourceLoader(
                    remoteURL: remote,
                    trackID: track.id,
                    requestedQuality: SettingsManager.shared.audioQuality.rawValue,
                    servedQuality: servedQuality,
                    source: source,
                    maximumCacheSizeMB: cacheLimitMB
                )
                guard generation == resolveGeneration else {
                    loader.cancel()
                    return .superseded
                }
                let cachedAsset = AVURLAsset(url: loader.assetURL)
                loader.attach(to: cachedAsset)
                pendingAudioResourceLoader = loader
                resourceLoader = loader
                asset = cachedAsset
            } catch {
                print("Audio source will play without caching: \(error)")
            }
        }

        return await installResolvedAsset(
            asset,
            for: track,
            generation: generation,
            durationMS: durationMS,
            remoteURL: remote,
            resourceLoader: resourceLoader,
            resumeAt: resumeAt,
            bypassProcessing: directPlayback
        )
    }

    private func loadFallbackCache(
        for track: Track,
        generation: Int,
        allowsUnblock: Bool,
        resumeAt: TimeInterval = 0
    ) async -> Bool {
        do {
            guard let cached = try await AudioCache.shared.fallbackEntry(
                for: track.id,
                allowsUnblock: allowsUnblock
            ) else { return false }
            guard generation == resolveGeneration else { return true }
            let lease = await AudioCache.shared.retain(cached)
            guard generation == resolveGeneration else {
                releaseAudioCacheLease(lease)
                return true
            }
            servedQuality = cached.metadata.servedQuality
            if case .unblock(let source) = cached.metadata.source {
                unblockSource = source
            }
            _ = await installResolvedAsset(
                AVURLAsset(url: cached.fileURL),
                for: track,
                generation: generation,
                durationMS: nil,
                cacheLease: lease,
                resumeAt: resumeAt
            )
            return true
        } catch {
            print("Audio cache fallback lookup failed: \(error)")
            return false
        }
    }

    private func installResolvedAsset(
        _ asset: AVURLAsset,
        for track: Track,
        generation: Int,
        durationMS: Int?,
        remoteURL: URL? = nil,
        resourceLoader: CachingAudioResourceLoader? = nil,
        cacheLease: UUID? = nil,
        offlineLease: OfflinePlaybackLease? = nil,
        resumeAt: TimeInterval = 0,
        bypassProcessing: Bool = false
    ) async -> ResolvedURLLoadResult {
        // Resolve the audio track before the item goes live: an audio mix attached
        // after playback starts is silently ignored. The one tap now drives both
        // the spectrum and iOS equalizer, so local/cache/offline assets take the
        // same path as remote streams. Unsupported sources still play untouched.
        let assetTrack = bypassProcessing ? nil : await loadAudioTrack(from: asset, timeout: 6)
        guard generation == resolveGeneration,
              resourceLoader.map({ pendingAudioResourceLoader === $0 }) ?? true else {
            resourceLoader?.cancel()
            if let cacheLease {
                releaseAudioCacheLease(cacheLease)
            }
            if let offlineLease { Task { try? await OfflineStore.shared.release(offlineLease) } }
            return .superseded
        }

        let item = AVPlayerItem(asset: asset)
        if let assetTrack,
           let mix = AudioSpectrum.shared.makeAudioMix(for: assetTrack) {
            item.audioMix = mix
        } else {
            AudioSpectrum.shared.markUntappable()
        }

        itemStatusObservation?.invalidate()
        let sourceID = currentUnblockSourceID
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            switch item.status {
            case .failed:
                let error = item.error
                Task { @MainActor in
                    guard let self, self.resolveGeneration == generation,
                          self.engine.currentItem === item else { return }
                    if let error {
                        let nsError = error as NSError
                        self.lastResolveFailure = "\(nsError.domain) (\(nsError.code)): \(nsError.localizedDescription)"
                    }
                    if let remoteURL, !bypassProcessing, self.isPlaying,
                       self.directRetries.insert(remoteURL).inserted {
                        self.itemStatusObservation?.invalidate()
                        self.itemStatusObservation = nil
                        let position = self.progress > 1 ? self.progress : 0
                        _ = await self.loadResolvedURL(track, url: remoteURL, durationMS: durationMS,
                                                       generation: generation, resumeAt: position, directPlayback: true)
                        return
                    }
                    if let sourceID {
                        self.handleUnblockItemFailure(track: track, generation: generation, sourceID: sourceID)
                    } else {
                        self.handleItemFailure(
                            track: track,
                            generation: generation,
                            remoteURL: remoteURL,
                            durationMS: durationMS,
                            error: error
                        )
                    }
                }
            default:
                break
            }
        }

        if let observer = failedToEndObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = stalledObserver { NotificationCenter.default.removeObserver(observer) }
        failedToEndObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.resolveGeneration == generation, self.engine.currentItem === item else { return }
                self.handleUnplayable(track)
            }
        }
        stalledObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.resolveGeneration == generation, self.engine.currentItem === item else { return }
                self.stallCheck?.cancel()
                self.stallCheck = Task { [weak self, weak item] in
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    guard !Task.isCancelled, let self, let item, self.resolveGeneration == generation,
                          self.engine.currentItem === item, self.engine.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
                    self.handleUnplayable(track)
                }
            }
        }
        if let old = endObserver {
            NotificationCenter.default.removeObserver(old)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.resolveGeneration == generation,
                      !self.appleTransport, self.engine.currentItem === item else { return }
                self.handleItemEnded()
            }
        }
        let previousResourceLoader = audioResourceLoader
        let previousCacheLease = audioCacheLease
        let previousOfflineLease = offlinePlaybackLease
        if resourceLoader != nil {
            pendingAudioResourceLoader = nil
        }
        audioResourceLoader = resourceLoader
        audioCacheLease = cacheLease
        offlinePlaybackLease = offlineLease
        engine.replaceCurrentItem(with: item)
        updateStudioSpatialization()
        item.audioTimePitchAlgorithm = .spectral
        let formatAsset = item.asset
        Task { [weak self, weak item] in
            guard let self, let item else { return }
            guard let tracks = try? await formatAsset.loadTracks(withMediaType: .audio), let track = tracks.first else { return }
            let descriptions = try? await track.load(.formatDescriptions)
            guard self.engine.currentItem === item else { return }
            var parts: [String] = []
            if let description = descriptions?.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                parts.append(String(format: "%.1f kHz", asbd.mSampleRate / 1000))
                switch asbd.mFormatID {
                case kAudioFormatFLAC: parts.insert("FLAC", at: 0)
                case kAudioFormatAppleLossless: parts.insert("ALAC", at: 0)
                case kAudioFormatLinearPCM: parts.insert("PCM", at: 0)
                default: break
                }
                if asbd.mBitsPerChannel > 0 {
                    parts.append("\(asbd.mBitsPerChannel)-bit")
                } else if asbd.mFormatID == kAudioFormatAppleLossless || asbd.mFormatID == kAudioFormatFLAC {
                    switch asbd.mFormatFlags {
                    case kAppleLosslessFormatFlag_16BitSourceData: parts.append("16-bit")
                    case kAppleLosslessFormatFlag_20BitSourceData: parts.append("20-bit")
                    case kAppleLosslessFormatFlag_24BitSourceData: parts.append("24-bit")
                    case kAppleLosslessFormatFlag_32BitSourceData: parts.append("32-bit")
                    default: break
                    }
                }
            }
            if !parts.isEmpty { self.actualAudioFormat = parts.joined(separator: " · ") }
        }
        previousResourceLoader?.cancel()
        if let previousCacheLease {
            releaseAudioCacheLease(previousCacheLease)
        }
        if let previousOfflineLease { Task { try? await OfflineStore.shared.release(previousOfflineLease) } }
        if resumeAt > 0 {
            // The item's own length when known; the published duration may
            // still belong to the previous song or be unknown.
            let length = durationMS.map { TimeInterval($0) / 1000 } ?? duration
            let time = CMTime(seconds: length > 0.1 ? min(resumeAt, length - 0.1) : resumeAt, preferredTimescale: 600)
            _ = await engine.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            guard generation == resolveGeneration, engine.currentItem === item else { return .superseded }
        }
        if isPlaying {
            guard await waitForLyrics(generation: generation), engine.currentItem === item else { return .superseded }
            playStudio()
            scrobbleStartIfNeeded()
        }

        if let durationMS, durationMS > 0 {
            duration = TimeInterval(durationMS) / 1000
            NowPlayingManager.shared.updateMetadata(for: track, duration: duration)
        }
        return .loaded
    }

    private func handleUnblockItemFailure(
        track: Track,
        generation: Int,
        sourceID: AudioSourceID
    ) {
        guard generation == resolveGeneration,
              currentTrack?.id == track.id,
              currentUnblockSourceID == sourceID
        else { return }

        progress = max(progress, livePlaybackTime)
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        currentUnblockSourceID = nil
        unblockSource = nil
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        AudioSpectrum.shared.beginPreparing()

        guard isPlaying else {
            return
        }
        handleUnplayable(track)
    }

    /// An upstream stream or a cached file failed. The song gets one reload,
    /// resuming where it stopped: on the CDN twin when the host could not be
    /// reached (the caching loader already swaps hosts itself, so this covers
    /// streams that bypass it), otherwise from a freshly resolved URL, since a
    /// signature may have expired, the network changed, or the local file
    /// was bad. With no network at all, or when the reload fails for lack of
    /// one, a downloaded copy takes over; any other second failure goes to the
    /// third-party sources, then skips.
    private func handleItemFailure(
        track: Track,
        generation: Int,
        remoteURL: URL?,
        durationMS: Int?,
        error: Error?
    ) {
        guard generation == resolveGeneration,
              currentTrack?.id == track.id,
              currentUnblockSourceID == nil
        else { return }

        progress = max(progress, livePlaybackTime)
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        let connectivity = error.map(ConnectivityFailure.matches) ?? false

        guard itemRetryGeneration != generation else {
            if connectivity {
                handleConnectivityItemFailure(track: track, generation: generation)
                return
            }
            handleUnplayable(track)
            return
        }
        itemRetryGeneration = generation
        let twin = remoteURL.flatMap { url in
            error.flatMap { CDNHost.failover(from: url, after: $0) }
        }
        // No network at all: the downloaded copy is the only way on.
        if twin == nil, connectivity, usesOfflineQueue {
            handleConnectivityItemFailure(track: track, generation: generation)
            return
        }
        AudioSpectrum.shared.beginPreparing()
        let resumeAt = progress > 1 ? progress : 0
        Task {
            if let twin {
                _ = await loadResolvedURL(track, url: twin, durationMS: durationMS, generation: generation, resumeAt: resumeAt)
            } else {
                await resolveAndLoad(track, generation: generation, skipsLocalCopies: remoteURL == nil, resumeAt: resumeAt)
            }
        }
    }

    private func releaseAudioCacheLease(_ leaseID: UUID) {
        Task {
            do {
                try await AudioCache.shared.release(leaseID)
            } catch {
                print("Audio cache could not release its playback lease: \(error)")
            }
        }
    }

    private func releaseCurrentPlaybackResources() {
        let resourceLoader = audioResourceLoader
        let cacheLease = audioCacheLease
        audioResourceLoader = nil
        audioCacheLease = nil
        resourceLoader?.cancel()
        if let cacheLease {
            releaseAudioCacheLease(cacheLease)
        }
        releaseOfflineLease()
    }

    /// Resolves the asset's audio track, giving up after `timeout` so a slow or
    /// uncooperative source delays playback no longer than it would today.
    private func loadAudioTrack(from asset: AVURLAsset, timeout: TimeInterval) async -> AVAssetTrack? {
        await withTaskGroup(of: AVAssetTrack?.self) { group in
            group.addTask {
                try? await asset.loadTracks(withMediaType: .audio).first
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func loadLyrics(for track: Track, generation: Int) async {
        defer {
            if generation == resolveGeneration, lyrics == nil { lyrics = ParsedLyrics() }
        }
        var lyricID: Int? = track.id
        if track.appleCatalogID != nil || track.appleLibraryID != nil {
            lyricID = nil
            if !usesOfflineQueue,
                  let candidates = try? await MusicAPI.search(AudioSourceTrackMatcher.keyword(for: track), type: .songs, limit: 12),
                  generation == resolveGeneration,
                  let match = candidates.songs?.filter({
                      AudioSourceTrackMatcher.matches(track: track, title: $0.name, artist: $0.artistNames, durationMS: $0.durationMS)
                  }).min(by: { abs($0.durationMS - track.durationMS) < abs($1.durationMS - track.durationMS) }) { lyricID = match.id }
        }
        let scope = offlineAccountScope
        if let scope, let saved = await OfflineMetadataStore.shared.lyrics(trackID: track.id, scope: scope) {
            guard generation == resolveGeneration else { return }
            lyrics = LyricsParser.parse(saved)
            updateLyricsCursor(at: progress)
        }
        guard !usesOfflineQueue else { return }
        var response: LyricResponse?
        if let lyricID { response = try? await MusicAPI.lyric(id: lyricID) }
        if response.map({ response in
            let parsed = LyricsParser.parse(response)
            return parsed.isEmpty && !parsed.isInstrumental
        }) ?? true {
            if let fallback = await alternateLyrics(for: track) { response = fallback }
        }
        guard generation == resolveGeneration, let response else { return }
        lyrics = LyricsParser.parse(response)
        updateLyricsCursor(at: livePlaybackTime)
        if let scope, SettingsManager.shared.enableAudioCache || DownloadManager.shared.isDownloaded(trackID: track.id) {
            await OfflineMetadataStore.shared.keepPlaybackData(track: track, lyrics: response, scope: scope)
        }
    }

    private func alternateLyrics(for track: Track) async -> LyricResponse? {
        struct Result: Decodable { let syncedLyrics: String?; let instrumental: Bool? }
        var components = URLComponents(string: "https://lrclib.net/api/get")
        components?.queryItems = [URLQueryItem(name: "track_name", value: track.name),
                                  URLQueryItem(name: "artist_name", value: track.artistNames),
                                  URLQueryItem(name: "album_name", value: track.album.name),
                                  URLQueryItem(name: "duration", value: String(Int(track.duration.rounded())))]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("SosyMix/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, reply) = try? await URLSession.shared.data(for: request),
              (reply as? HTTPURLResponse)?.statusCode == 200,
              let result = try? JSONDecoder().decode(Result.self, from: data) else { return nil }
        guard let lrc = result.syncedLyrics, !lrc.isEmpty else { return nil }
        return LyricResponse(lrc: .init(lyric: lrc), tlyric: nil, romalrc: nil, yrc: nil,
                             ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil,
                             nolyric: false, uncollected: false)
    }

    // MARK: - Offline playback

    /// Downloads belong to one account; see `activateAccount`.
    private var offlineAccountScope: String? { AccountStore.shared.offlineScope }
    private var usesOfflineQueue: Bool { networkState.isKnown && !networkState.connected }

    private func nextCandidates() -> [PlaybackQueueCandidate] {
        PlaybackQueuePlan.next(queue: activeQueue, currentIndex: currentIndex, inserted: playNextList,
                               fm: fmUpcoming, isFM: isFMMode, repeatAll: repeatMode == .all)
    }

    /// Everything the prefetch window depends on. `@Published` fires before
    /// the value lands, so the update itself waits for the next turn.
    private func observePrefetchInputs() {
        let player: [AnyPublisher<Void, Never>] = [
            $queue.map { _ in }.eraseToAnyPublisher(), $shuffledQueue.map { _ in }.eraseToAnyPublisher(),
            $shuffleEnabled.map { _ in }.eraseToAnyPublisher(), $playNextList.map { _ in }.eraseToAnyPublisher(),
            $currentIndex.map { _ in }.eraseToAnyPublisher(), $currentTrack.map { _ in }.eraseToAnyPublisher(),
            $fmUpcoming.map { _ in }.eraseToAnyPublisher(), $isFMMode.map { _ in }.eraseToAnyPublisher(),
            $repeatMode.map { _ in }.eraseToAnyPublisher(), $isPlaying.map { _ in }.eraseToAnyPublisher(),
            $isBuffering.map { _ in }.eraseToAnyPublisher(),
        ]
        let environment: [AnyPublisher<Void, Never>] = [
            DownloadManager.shared.$network.map { _ in }.eraseToAnyPublisher(),
            DownloadManager.shared.$jobs.map { _ in }.eraseToAnyPublisher(),
            SettingsManager.shared.$enableAudioCache.map { _ in }.eraseToAnyPublisher(),
            SettingsManager.shared.$audioQuality.map { _ in }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).map { _ in }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(player + environment)
            .sink { [weak self] _ in self?.scheduleUpdatePrefetch() }
            .store(in: &prefetchObservations)
    }

    private func scheduleUpdatePrefetch() {
        guard !prefetchUpdateScheduled else { return }
        prefetchUpdateScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.prefetchUpdateScheduled = false
            self.updatePrefetch()
        }
    }

    private func updatePrefetch() {
        guard isPlaying, !isBuffering, SettingsManager.shared.enableAudioCache, let current = currentTrack, current.id > 0,
              QueuePrefetcher.permits(network: networkState, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        else { queuePrefetcher.update(nil); return }
        let upcoming = PrefetchLimits().window(nextCandidates().map(\.track).filter { $0.id > 0 })
        guard !upcoming.isEmpty else { queuePrefetcher.update(nil); return }
        let scope = offlineAccountScope
        let pending = Set(DownloadManager.shared.pendingJobs.filter { $0.accountScope == scope }.map(\.track.id))
        queuePrefetcher.update(.init(scope: scope, currentTrackID: current.id, tracks: upcoming,
                                     quality: SettingsManager.shared.audioQuality.rawValue,
                                     allowsUnblock: SettingsManager.shared.canResolveUnblockedTracks,
                                     pendingDownloadTrackIDs: pending))
    }

    /// A downloaded copy of the track. Online it must match the chosen quality
    /// or better; offline, any quality will do.
    private func acquireOfflineLease(for track: Track, generation: Int, reusing lease: OfflinePlaybackLease? = nil,
                                     anyQuality: Bool = false) async -> OfflinePlaybackLease? {
        let scope = offlineAccountScope
        var lease = lease
        if lease == nil, let scope {
            lease = try? await OfflineStore.shared.acquire(accountScope: scope, trackID: track.id,
                preferredQuality: SettingsManager.shared.audioQuality.rawValue,
                allowLowerQuality: anyQuality || !networkState.connected)
        }
        guard let lease else { return nil }
        guard generation == resolveGeneration, scope == offlineAccountScope,
              lease.descriptor.identity.accountScope == scope else {
            try? await OfflineStore.shared.release(lease)
            return nil
        }
        return lease
    }

    private func playOfflineFile(_ lease: OfflinePlaybackLease, for track: Track, generation: Int,
                                 resumeAt: TimeInterval = 0) async {
        servedQuality = lease.descriptor.identity.quality
        _ = await installResolvedAsset(AVURLAsset(url: lease.url), for: track, generation: generation,
                                       durationMS: Int(lease.descriptor.duration * 1000),
                                       offlineLease: lease, resumeAt: resumeAt)
    }

    /// The stream died for lack of network. A download of the same song picks
    /// up where it stopped; otherwise the song is reported or skipped.
    private func handleConnectivityItemFailure(track: Track, generation: Int) {
        guard generation == resolveGeneration, currentTrack?.id == track.id else { return }
        let position = max(progress, livePlaybackTime)
        resolveGeneration += 1
        let recovery = resolveGeneration
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        Task {
            if let lease = await acquireOfflineLease(for: track, generation: recovery, anyQuality: true) {
                await playOfflineFile(lease, for: track, generation: recovery, resumeAt: position)
                return
            }
            guard recovery == resolveGeneration else { return }
            progress = position
            handleUnplayable(track)
        }
    }

    private func releaseOfflineLease() {
        guard let lease = offlinePlaybackLease else { return }
        offlinePlaybackLease = nil
        Task { try? await OfflineStore.shared.release(lease) }
    }

    private func unavailableOffline(_ track: Track, generation: Int) {
        guard generation == resolveGeneration else { return }
        lastResolveFailure = "This track is not available offline."
        handleUnplayable(track)
    }

    func playNextAvailableOffline() {
        offlineIssue = nil
        advanceOffline()
    }

    /// Walks the upcoming list for the first song that is on this device.
    private func advanceOffline(initialSkipped: Int = 0, excludingFailedCurrent: Bool = false) {
        offlineScan?.cancel()
        let requestID = UUID()
        offlineScanID = requestID
        resolveGeneration += 1
        let generation = resolveGeneration
        let scope = offlineAccountScope
        var candidates = nextCandidates()
        if excludingFailedCurrent { candidates.removeAll { $0.origin == .queue(currentIndex) } }
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        isPlaying = false
        offlineScan = Task { [weak self] in
            guard let self, !Task.isCancelled, self.offlineScanID == requestID else { return }
            let selected = try? await OfflineQueueSelector.firstAvailable(candidates, scope: scope,
                quality: SettingsManager.shared.audioQuality.rawValue, store: .shared,
                isCached: { await self.isCachedForOffline($0) })
            guard !Task.isCancelled, self.offlineScanID == requestID, self.resolveGeneration == generation,
                  self.offlineAccountScope == scope else {
                if let lease = selected?.lease { try? await OfflineStore.shared.release(lease) }
                return
            }
            self.offlineScan = nil
            guard let selected else {
                self.offlineIssue = .init(kind: .emptyQueue, trackName: nil)
                self.isBuffering = false
                NowPlayingManager.shared.updateElapsed(self.progress, rate: 0)
                return
            }
            // The queue may have been edited while the scan ran.
            guard self.stillHolds(selected.candidate) else {
                if let lease = selected.lease { try? await OfflineStore.shared.release(lease) }
                self.advanceOffline(initialSkipped: initialSkipped, excludingFailedCurrent: excludingFailedCurrent)
                return
            }
            switch selected.candidate.origin {
            case .inserted(let index): self.playNextList.removeSubrange(0...index)
            case .queue(let index):
                if !self.playNextList.isEmpty { self.playNextList.removeAll() }
                self.currentIndex = index
            case .fm(let index): self.fmUpcoming.removeSubrange(0...index)
            }
            let skipped = initialSkipped + selected.skipped
            self.startPlaying(selected.candidate.track, localLease: selected.lease)
            if skipped > 0 { ToastCenter.shared.show(String(localized: "已跳过 \(skipped) 首未下载歌曲")) }
        }
    }

    /// Whether the song cache can play the track without the network.
    private func isCachedForOffline(_ trackID: Int) async -> Bool {
        guard SettingsManager.shared.enableAudioCache else { return false }
        let allowsUnblock = SettingsManager.shared.canResolveUnblockedTracks
        return (try? await AudioCache.shared.fallbackEntry(for: trackID, allowsUnblock: allowsUnblock)) != nil
    }

    private func stillHolds(_ candidate: PlaybackQueueCandidate) -> Bool {
        switch candidate.origin {
        case .inserted(let index): return playNextList.indices.contains(index) && playNextList[index].id == candidate.track.id
        case .queue(let index): return activeQueue.indices.contains(index) && activeQueue[index].id == candidate.track.id
        case .fm(let index): return fmUpcoming.indices.contains(index) && fmUpcoming[index].id == candidate.track.id
        }
    }

    /// Downloads belong to one account. Audio leased under the previous
    /// account stops, and the offline queue scan starts over.
    func activateAccount(scope: String?) {
        guard offlineActivatedScope != scope else { return }
        offlineActivatedScope = scope
        offlineScan?.cancel()
        offlineScan = nil
        offlineScanID = UUID()
        offlineIssue = nil
        scheduleUpdatePrefetch()
        guard offlinePlaybackLease != nil else { return }
        resolveGeneration += 1
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
        isPlaying = false
        NowPlayingManager.shared.updateElapsed(progress, rate: 0)
    }

    // MARK: - Scrobble

    private func scrobbleStartIfNeeded() {
        guard let track = currentTrack, track.id > 0, !startScrobbled else { return }
        startScrobbled = true
        let trackID = track.id
        let sourceID = source.sourceID
        Task.detached {
            await MusicAPI.scrobbleStart(trackID: trackID, sourceID: sourceID)
        }
    }

    private func scrobbleIfNeeded(completed: Bool) {
        guard let track = currentTrack, track.id > 0, !scrobbled, progress > 1 else { return }
        scrobbled = true
        let seconds = completed ? Int(duration) : Int(progress)
        let sourceID = source.sourceID
        Task.detached {
            await MusicAPI.scrobbleFinish(trackID: track.id, sourceID: sourceID, seconds: seconds)
        }
    }

    // MARK: - Shuffle helpers

    private func reshuffle(keeping first: Track) {
        var rest = queue
        if let index = rest.firstIndex(where: { $0.id == first.id }) { rest.remove(at: index) }
        rest.shuffle()
        shuffledQueue = [first] + rest
    }

    // MARK: - Persistence

    private static let recentContextsLimit = 6

    private func recordRecent(_ context: PlayContext) {
        recentContexts.removeAll { $0 == context }
        recentContexts.insert(context, at: 0)
        if recentContexts.count > Self.recentContextsLimit {
            recentContexts.removeLast(recentContexts.count - Self.recentContextsLimit)
        }
    }

    /// Reloads a place from the recents list and starts playing it again.
    func play(context: PlayContext) {
        // Personal FM is a stream, not a fixed list — restart it in place.
        guard context.kind != .fm else { return startFM() }
        Task {
            do {
                guard let resolved = try await resolve(context) else { return }
                play(tracks: resolved.tracks, source: resolved.source, context: context)
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    func resolve(_ context: PlayContext) async throws -> (tracks: [Track], source: PlaySource)? {
        try await OfflineContextResolver.resolve(context, offline: usesOfflineQueue) { try await resolveOnline(context) }
    }

    private func resolveOnline(_ context: PlayContext) async throws -> (tracks: [Track], source: PlaySource)? {
        switch context.kind {
        case .fm:
            return nil
        case .album:
            return (try await MusicAPI.album(id: context.id).songs, .album(context.id))
        case .artist:
            return (try await MusicAPI.artist(id: context.id).hotSongs, .artist(context.id))
        case .daily:
            return (try await MusicAPI.dailyRecommendSongs(), .daily)
        case .cloud:
            let songs = try await MusicAPI.cloudSongs().data?.compactMap(\.simpleSong) ?? []
            return (songs, .cloud)
        case .recents:
            guard AccountStore.shared.isLoggedIn else { return nil }
            return (try await MusicAPI.recentSongs().map(\.song), .none)
        case .heartbeat:
            // Regenerated from a fresh seed, the same way the Home card does it.
            guard let liked = AccountStore.shared.likedSongsPlaylist,
                  let seed = AccountStore.shared.likedTrackIDs.randomElement() else { return nil }
            let tracks = try await MusicAPI.intelligenceList(songID: seed, playlistID: liked.id)
            return (tracks, .playlist(liked.id))
        case .playlist:
            let response = try await MusicAPI.playlistDetail(id: context.id)
            var tracks = response.playlist.tracks
            // /v6/playlist/detail only carries the first page of tracks.
            let remaining = response.playlist.trackIds.map(\.id).dropFirst(tracks.count)
            for chunk in stride(from: 0, to: remaining.count, by: 500)
                .map({ Array(remaining.dropFirst($0).prefix(500)) }) {
                guard let more = try? await MusicAPI.songDetails(ids: chunk) else { break }
                tracks += more.songs
            }
            return (tracks, .playlist(context.id))
        }
    }

    var playbackSession: PlaybackSession? {
        guard let currentTrack else { return nil }
        return PlaybackSession(accountID: playbackAccountID, queue: queue, orderedQueue: activeQueue,
                               currentIndex: currentIndex, currentTrack: currentTrack, playNext: playNextList,
                               source: source, repeatMode: repeatMode.rawValue, shuffled: shuffleEnabled,
                               automaticOrder: false, isFM: isFMMode, progress: progress)
    }

    func resume(_ session: PlaybackSession) throws {
        let accountID = AccountStore.shared.authenticatedAccountID
        try session.validateAccess(accountID: accountID)
        scrobbleIfNeeded(completed: false)
        pause()
        applyPlaybackSession(session)
        startPlaying(session.currentTrack, resumeAt: session.progress)
    }

    private func applyPlaybackSession(_ session: PlaybackSession) {
        // Materialize a Mac AutoMix order on iOS, which has no AutoMix engine.
        queue = session.automaticOrder ? session.orderedQueue : session.queue
        shuffledQueue = session.shuffled ? session.orderedQueue : []
        shuffleEnabled = session.shuffled
        currentIndex = session.currentIndex
        currentTrack = session.currentTrack
        playbackAccountID = session.accountID
        playNextList = session.playNext
        source = session.source
        if let mode = RepeatMode(rawValue: session.repeatMode) { repeatMode = mode }
        isFMMode = session.isFM
        fmUpcoming = []
        progress = session.progress
        duration = session.currentTrack.duration
        scrobbled = true
    }

    func checkpointPlayback() { persistState() }

    func suspendForAccountChange() {
        resolveGeneration += 1
        scrobbled = true
        pause()
        pendingAudioResourceLoader?.cancel()
        pendingAudioResourceLoader = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        engine.replaceCurrentItem(with: nil)
        releaseCurrentPlaybackResources()
    }

    private func persistState() {
        lastPlaybackCheckpoint = .now
        let state = PlaybackState(session: playbackSession, recentContexts: recentContexts)
        PlaybackStateStorage.save(state, to: Self.stateFileURL)
    }

    private func restoreState() {
        guard let data = try? Data(contentsOf: Self.stateFileURL),
              let state = try? JSONDecoder().decode(PlaybackState.self, from: data)
        else { return }
        // Recents outlive the queue: restore them before bailing out on an
        // empty queue, or the next played track persists an empty list over
        // them and the Dock menu loses its history for good.
        recentContexts = Array((state.recentContexts ?? []).prefix(Self.recentContextsLimit))
        if let session = state.session {
            do {
                try session.validate()
                applyPlaybackSession(session)
                NowPlayingManager.shared.updateMetadata(for: session.currentTrack, duration: duration)
                // Nothing plays until the user resumes, so load the lyrics
                // now or the now-playing page waits on them until then.
                let generation = resolveGeneration
                Task {
                    await loadLyrics(for: session.currentTrack, generation: generation)
                }
            } catch { ToastCenter.shared.show(error.localizedDescription) }
            return
        }
        guard let legacy = state.legacy, !legacy.queue.isEmpty else { return }
        queue = legacy.queue
        shuffleEnabled = legacy.shuffle
        if shuffleEnabled {
            shuffledQueue = queue.shuffled()
        }
        if let id = legacy.currentID,
           let idx = activeQueue.firstIndex(where: { $0.id == id }) {
            currentIndex = idx
            currentTrack = activeQueue[idx]
            duration = activeQueue[idx].duration
            NowPlayingManager.shared.updateMetadata(for: activeQueue[idx], duration: duration)
            Task {
                await loadLyrics(for: activeQueue[idx], generation: resolveGeneration)
            }
        }
    }

    private static var stateFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kumone", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("player-state.json")
    }
}
#endif
