#if os(iOS)
import AVFoundation
import Accelerate
import SwiftUI
import UIKit
import MediaAccessibility

/// Read a short PCM window near the playhead for accessible files. Protected
/// Apple Music items stay on Apple's player and never enter the decoder.
private actor FileBassReader {
    private var file: AVAudioFile?
    private var buffer: AVAudioPCMBuffer?
    private var opened: URL?

    func spectrum(url: URL, at time: Double) -> [Double]? {
        if url != opened {
            opened = url
            file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            buffer = file.flatMap { AVAudioPCMBuffer(pcmFormat: $0.processingFormat, frameCapacity: 8192) }
        }
        guard let file, let buffer, time.isFinite, time >= 0 else { return nil }
        let n = 2048
        let rate = file.processingFormat.sampleRate
        let frame = AVAudioFramePosition(time * rate)
        guard frame < file.length else { return nil }
        file.framePosition = max(0, frame - Int64(n / 2))
        do { try file.read(into: buffer, frameCount: AVAudioFrameCount(n)) } catch { return nil }
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return nil }
        var samples = [Float](repeating: 0, count: n)
        let count = Int(buffer.frameLength)
        for i in 0..<count { samples[i] = channels[0][i] * Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1))) }
        guard let setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }
        var real = [Float](repeating: 0, count: n / 2)
        var imag = real
        var mags = real
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                samples.withUnsafeBufferPointer { ptr in
                    ptr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2)) }
                }
                vDSP_fft_zrip(setup, &split, 1, 11, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(n / 2))
            }
        }
        return (0..<48).map { i in
            let low = 30 * pow(16000.0 / 30, Double(i) / 48)
            let high = 30 * pow(16000.0 / 30, Double(i + 1) / 48)
            let lo = min(n / 2 - 1, max(1, Int(low * Double(n) / rate)))
            let hi = min(n / 2 - 1, max(lo, Int(high * Double(n) / rate)))
            let peak = Double(mags[lo...hi].max() ?? 0) / Double(n)
            return min(1, max(0, (20 * log10(max(peak, 1e-9)) + 85) / 65))
        }
    }

    func sample(url: URL, at time: Double) -> Double? {
        if url != opened {
            opened = url
            file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            buffer = file.flatMap { AVAudioPCMBuffer(pcmFormat: $0.processingFormat, frameCapacity: 8192) }
        }
        guard let file, let buffer, time.isFinite, time >= 0 else { return nil }
        let rate = file.processingFormat.sampleRate
        let count = AVAudioFrameCount(min(8192, max(128, rate * 0.04)))
        let frame = AVAudioFramePosition(time * rate)
        guard frame < file.length else { return 0 }
        file.framePosition = max(0, frame - Int64(count))
        do { try file.read(into: buffer, frameCount: count) } catch { return nil }
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return nil }
        let weight = Float(1 - exp(-2 * Double.pi * 150 / rate))
        let channelsUsed = min(2, Int(buffer.format.channelCount))
        var energy: Float = 0
        for c in 0..<channelsUsed {
            var low: Float = 0
            for i in 0..<Int(buffer.frameLength) {
                low += weight * (channels[c][i] - low)
                let sample = channels[c][i]
                energy += 0.45 * low * low + 0.55 * sample * sample
            }
        }
        return min(1, Double(sqrt(energy / Float(Int(buffer.frameLength) * max(1, channelsUsed)))) * 3)
    }
}

struct BassReflection: View {
    let tint: Color
    var secondaryTint: Color? = nil
    let playing: Bool
    var nativeSpectrum = true
    var circularSpectrum = false
    var lyricsSpectrum = false
    var fileURL: URL?
    var bpm = 0
    var position: () -> Double = { 0 }
    @AppStorage("kumone.manualBeat") private var manualBeat = false
    @AppStorage("kumone.manualBPM") private var manualBPM = 120
    @AppStorage("kumone.bassLight") private var lights = true
    @AppStorage("kumone.bassHaptics") private var haptics = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var envelope = 0.0
    @State private var fileBands = [Double]()
    @State private var reader = FileBassReader()

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let amount = CGFloat(envelope)
            let reach = w * (0.48 + 0.20 * amount)
            let alternate = secondaryTint ?? tint
            ZStack {
                // Both gradients sit behind opaque artwork. Their soft edges
                // escape the cover silhouette without blurring its pixels.
                Ellipse()
                    .fill(RadialGradient(colors: [tint.opacity(0.72), tint.opacity(0.30), .clear],
                                         center: .center, startRadius: 0, endRadius: reach))
                    .frame(width: reach * 2.45, height: reach * 1.65)
                    .rotationEffect(.degrees(-18))
                    .position(x: w * (0.26 - 0.06 * amount), y: h * (0.74 + 0.05 * amount))
                Ellipse()
                    .fill(RadialGradient(colors: [alternate.opacity(0.67), alternate.opacity(0.24), .clear],
                                         center: .center, startRadius: 0, endRadius: reach * 0.92))
                    .frame(width: reach * 2.15, height: reach * 1.65)
                    .rotationEffect(.degrees(20))
                    .position(x: w * (0.83 + 0.04 * amount), y: h * 0.30)
            }
            .blur(radius: 12)
            .opacity(lights && !reduceMotion ? 0.42 + 0.42 * envelope : 0)
            .overlay {
                if circularSpectrum {
                TimelineView(.animation(minimumInterval: 1.0 / 120, paused: !playing || phase != .active || reduceMotion)) { _ in
                    Canvas { context, size in
                        let center = CGPoint(x: size.width / 2, y: size.height / 2)
                        let radius = min(size.width, size.height) * 0.30
                        let live = playing && nativeSpectrum && AudioSpectrum.shared.isLive
                        let actual = live ? (0..<AudioSpectrum.bandCount).map { Double(AudioSpectrum.shared.level(at: $0)) } : fileBands
                        let tempo = Double(bpm > 0 ? bpm : max(60, manualBPM))
                        let beat = max(0, position()) * tempo / 60
                        let levels: [Double] = !playing ? [0] : ((actual.max() ?? 0) > 0.005 ? actual : (0..<48).map { i in
                            let offset = Double(i) / 48
                            let p = beat + offset * 0.18
                            let hit = exp(-5.0 * (p - floor(p)))
                            let subdivision = p * 2
                            let detail = exp(-8.0 * (subdivision - floor(subdivision)))
                            return min(1, 0.025 + hit * (0.32 + 0.35 * pow(cos(offset * .pi), 2)) + detail * 0.12)
                        })
                        var path = Path()
                        for i in 0..<144 {
                            let angle = Double(i) * 2 * Double.pi / 144
                            let band = Double(i) * Double(levels.count) / 144
                            let index = Int(band) % levels.count
                            let fraction = band - floor(band)
                            let raw = levels[index] * (1 - fraction) + levels[(index + 1) % levels.count] * fraction
                            let level = min(1, pow(max(0, raw), 0.48) * 1.65)
                            let variation = 1.0
                            let length = radius * CGFloat(0.035 + 0.58 * level * variation)
                            let x = CGFloat(cos(angle)), y = CGFloat(sin(angle))
                            path.move(to: CGPoint(x: center.x + x * radius, y: center.y + y * radius))
                            path.addLine(to: CGPoint(x: center.x + x * (radius + length), y: center.y + y * (radius + length)))
                        }
                        context.stroke(path, with: .color(.white.opacity(lyricsSpectrum ? 0.25 : 0.92)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        context.stroke(path, with: .color(tint.opacity(lyricsSpectrum ? 0.20 : 0.75)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
                    }
                    .frame(width: min(w * 1.30, h * 1.30, UIScreen.main.bounds.width - 8), height: min(w * 1.30, h * 1.30, UIScreen.main.bounds.width - 8))
                }
                }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: "\(active)|\(bpm)|\(manualBeat)|\(manualBPM)|\(fileURL?.absoluteString ?? "")|\(haptics)") {
            guard active else { envelope = 0; fileBands = []; return }
            let feedback = UIImpactFeedbackGenerator(style: .soft)
            var baseline = 0.12
            var previous = 0.0
            var lastHit = -1.0
            var primed = false
            var lastBeat: Int?
            feedback.prepare()
            while !Task.isCancelled {
                let time = ProcessInfo.processInfo.systemUptime
                var measured: Double?
                let systemHaptics: Bool
                if #available(iOS 18, *) { systemHaptics = MAMusicHapticsManager.shared.isActive } else { systemHaptics = false }
                if nativeSpectrum, AudioSpectrum.shared.isLive {
                    measured = Double(AudioSpectrum.shared.level(at: 0))
                } else if let fileURL {
                    if circularSpectrum {
                        let bands = await reader.spectrum(url: fileURL, at: position()) ?? []
                        guard !Task.isCancelled else { return }
                        fileBands = bands
                        measured = bands.first
                    } else { measured = await reader.sample(url: fileURL, at: position()) }
                }
                if circularSpectrum && (nativeSpectrum && AudioSpectrum.shared.isLive || fileURL == nil) { fileBands = [] }
                guard !Task.isCancelled else { return }
                let value: Double
                if let bass = measured {
                    if primed, bass > max(0.12, baseline * 1.22), bass - previous > 0.035, time - lastHit > 0.20 {
                        if haptics && !systemHaptics { feedback.impactOccurred(intensity: min(1, 0.35 + bass * 0.65)) }
                        lastHit = time
                    }
                    primed = true
                    baseline += (bass - baseline) * 0.07
                    previous = bass
                    value = bass
                } else if bpm > 0 || manualBeat {
                    let tempo = bpm > 0 ? bpm : max(40, min(240, manualBPM))
                    let beat = max(0, position()) * Double(tempo) / 60
                    let index = Int(beat)
                    if let lastBeat, index == lastBeat + 1, haptics && !systemHaptics {
                        feedback.impactOccurred(intensity: 0.67); feedback.prepare()
                    }
                    lastBeat = index
                    value = 0.85 * exp(-4.5 * (beat - floor(beat)))
                } else {
                    let beat = max(0, position()) * Double(max(60, manualBPM)) / 60
                    value = 0.08 + 0.78 * exp(-5 * (beat - floor(beat)))
                }
                envelope += (value - envelope) * (value > envelope ? 0.92 : 0.48)
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
    }

    private var active: Bool { playing && phase == .active && (haptics || !reduceMotion) }
}
#endif
