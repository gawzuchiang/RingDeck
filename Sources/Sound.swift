import AVFoundation

/// Short synthesized hover sounds. Everything is generated in code (no sound files),
/// cached per theme and pitch, and played through a small pool of player nodes so
/// quick sweeps across the ring can overlap.
final class SoundPlayer {
    static let shared = SoundPlayer()

    private let engine = AVAudioEngine()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var players: [AVAudioPlayerNode] = []
    private var next = 0
    private var cache: [String: AVAudioPCMBuffer] = [:]
    private var idleStop: DispatchWorkItem?

    private init() {
        for _ in 0..<5 {
            let p = AVAudioPlayerNode()
            engine.attach(p)
            engine.connect(p, to: engine.mainMixerNode, format: format)
            players.append(p)
        }
    }

    /// Hover sound for segment `index` of `count`. Honours the sound settings.
    func hover(index: Int, count: Int) {
        let c = Store.shared.config
        guard c.soundEnabled, c.soundVolume > 0.001 else { return }
        play(theme: c.soundTheme, semitones: c.pitchByPosition ? Self.semitones(index, count) : 0,
             volume: c.soundVolume)
    }

    /// Settings "試聽" button: a short run over the first few positions (or one note).
    func preview(theme: SoundTheme, volume: Double, pitchByPosition: Bool) {
        let steps = pitchByPosition ? 5 : 1
        for i in 0..<steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.11) {
                self.play(theme: theme, semitones: Self.semitones(i, 8), volume: max(volume, 0.05))
            }
        }
    }

    /// Major pentatonic steps, so any two neighbouring segments sound pleasant together.
    /// Large wheels are squeezed into two octaves.
    static func semitones(_ index: Int, _ count: Int) -> Int {
        let scale = [0, 2, 4, 7, 9]
        let k = count > 10 ? index * 10 / max(count, 1) : index
        return scale[k % 5] + 12 * (k / 5)
    }

    private func play(theme: SoundTheme, semitones: Int, volume: Double) {
        let key = "\(theme.rawValue)|\(semitones)"
        let buffer: AVAudioPCMBuffer
        if let b = cache[key] { buffer = b } else {
            guard let b = Self.render(theme, semitones: semitones, format: format) else { return }
            cache[key] = b
            buffer = b
        }
        if !engine.isRunning {
            engine.prepare()
            do { try engine.start() } catch { Log.write("sound: engine start failed \(error)"); return }
        }
        engine.mainMixerNode.outputVolume = Float(min(max(volume, 0), 1))
        let p = players[next]
        next = (next + 1) % players.count
        p.stop()
        p.scheduleBuffer(buffer, at: nil, options: [])
        p.play()

        // Don't keep the audio hardware busy while the wheel isn't being used.
        idleStop?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.players.forEach { $0.stop() }
            self.engine.stop()
        }
        idleStop = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }

    // MARK: Synthesis

    private static func render(_ theme: SoundTheme, semitones: Int, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let ratio = pow(2.0, Double(semitones) / 12)
        let length: Double
        switch theme {
        case .glass: length = 0.38
        case .droplet: length = 0.16
        case .wood: length = 0.11
        case .soft: length = 0.42
        case .digital: length = 0.1
        case .bubble: length = 0.18
        }
        let n = Int(length * sr)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return nil }
        buf.frameLength = AVAudioFrameCount(n)
        let out = buf.floatChannelData![0]
        var phase = 0.0, phase2 = 0.0, phase3 = 0.0
        var rng: UInt32 = 0x9E3779B9
        func noise() -> Double {
            rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
            return Double(rng) / Double(UInt32.max) * 2 - 1
        }
        var peak: Float = 0
        for i in 0..<n {
            let t = Double(i) / sr
            let fadeOut = min(1, Double(n - i) / (0.006 * sr))   // no click at the end
            var v = 0.0
            switch theme {
            case .glass:
                // Bell-like: inharmonic partials with different decay rates.
                let f = 1318.5 * ratio
                phase += 2 * .pi * f / sr; phase2 += 2 * .pi * f * 2.76 / sr; phase3 += 2 * .pi * f * 5.40 / sr
                let attack = min(1, t / 0.0015)
                v = attack * (sin(phase) * exp(-t / 0.13) + 0.32 * sin(phase2) * exp(-t / 0.06)
                              + 0.12 * sin(phase3) * exp(-t / 0.03))
            case .droplet:
                // Quick upward pitch sweep.
                let f = 700 * ratio * (1 + 0.7 * (1 - exp(-t / 0.025)))
                phase += 2 * .pi * f / sr
                v = min(1, t / 0.002) * sin(phase) * exp(-t / 0.045)
            case .wood:
                // Hollow knock: low damped tone plus a tiny noise transient.
                let f = 520 * ratio
                phase += 2 * .pi * f / sr; phase2 += 2 * .pi * f * 2.3 / sr
                v = (sin(phase) + 0.4 * sin(phase2)) * exp(-t / 0.028) + 0.5 * noise() * exp(-t / 0.003)
            case .soft:
                let f = 660 * ratio
                phase += 2 * .pi * f / sr; phase2 += 2 * .pi * f * 2 / sr
                let attack = min(1, t / 0.012)
                v = attack * (sin(phase) + 0.18 * sin(phase2)) * exp(-t / 0.13)
            case .digital:
                // Band-limited square blip.
                let f = 1046.5 * ratio
                phase += 2 * .pi * f / sr
                var s = 0.0
                for h in stride(from: 1, through: 7, by: 2) { s += sin(phase * Double(h)) / Double(h) }
                v = min(1, t / 0.001) * s * exp(-t / 0.04)
            case .bubble:
                let f = 420 * ratio * (1 + 1.1 * min(1, t / 0.07))
                phase += 2 * .pi * f / sr
                v = min(1, t / 0.004) * sin(phase) * exp(-t / 0.06)
            }
            let s = Float(v * fadeOut)
            out[i] = s
            peak = max(peak, abs(s))
        }
        if peak > 0 {
            let g = 0.55 / peak
            for i in 0..<n { out[i] *= g }
        }
        return buf
    }
}
