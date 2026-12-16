import AVFoundation
import Foundation
import Risk

/// Alert sounds (docs/09-ui-ux.md §9.5):
/// - Info, Caution: silent (they are on screen).
/// - Warning: two beeps, then one to three pt-PT words naming what to look at ("Peão", "Ciclista").
/// - Critical: three faster, higher beeps and the voice ("Trave!").
/// - Mute silences everything except Critical; it lasts for the drive (the recorder starts unmuted).
/// Music from other apps is lowered while an alert plays, then restored.
///
/// iOS notes:
/// - `AVAudioSession` is the app's audio "contract" with the system. `.playback` keeps sounds
///   playing with the silent switch on (this is a safety app); `.duckOthers` lowers other audio.
/// - The tones are generated once into PCM buffers and played by an `AVAudioPlayerNode` on an
///   `AVAudioEngine`, which starts quickly enough for a 100 ms beep.
@MainActor
final class AlertSounder {
    var muted = false

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let speech = AVSpeechSynthesizer()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var warningTone: AVAudioPCMBuffer?
    private var criticalTone: AVAudioPCMBuffer?
    private var started = false
    private var lastPlay: Double = 0
    private var releaseTask: Task<Void, Never>?

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        warningTone = makeTone(frequency: 880, beeps: 2, beep: 0.12, gap: 0.08)
        criticalTone = makeTone(frequency: 1320, beeps: 3, beep: 0.09, gap: 0.05)
    }

    /// Plays the sound for an alert that just started or escalated.
    func play(level: AlertLevel, speech text: String?) {
        guard level >= .warning, !muted || level == .critical else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Several alerts in the same instant: one sound is enough.
        guard now - lastPlay > 0.5 || level == .critical else { return }
        lastPlay = now
        guard activate() else { return }
        if let tone = level == .critical ? criticalTone : warningTone {
            player.stop()
            player.scheduleBuffer(tone, at: nil)
            player.play()
        }
        // A Critical alert cuts off whatever is being said; a Warning doesn't talk over it.
        if level == .critical { speech.stopSpeaking(at: .immediate) }
        let speaks = text != nil && !speech.isSpeaking
        if speaks, let text {
            let u = AVSpeechUtterance(string: text)
            u.voice = AVSpeechSynthesisVoice(language: "pt-PT")
            u.rate = AVSpeechUtteranceDefaultSpeechRate * (level == .critical ? 1.15 : 1.05)
            u.preUtteranceDelay = 0.35  // after the beeps
            speech.speak(u)
        }
        releaseAfter(speaks ? 2.5 : 1.0)
    }

    private func activate() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
            try session.setActive(true)
            if !started || !engine.isRunning {
                try engine.start()
                started = true
            }
            return true
        } catch {
            return false
        }
    }

    /// Deactivating the session un-ducks other apps' audio.
    private func releaseAfter(_ seconds: Double) {
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, !self.speech.isSpeaking else { return }
            self.engine.pause()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// A few sine beeps with soft edges (no clicks).
    private func makeTone(frequency: Double, beeps: Int, beep: Double, gap: Double) -> AVAudioPCMBuffer? {
        let rate = format.sampleRate
        let total = Int((Double(beeps) * (beep + gap)) * rate)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total)),
              let data = buf.floatChannelData?[0] else { return nil }
        buf.frameLength = AVAudioFrameCount(total)
        let beepN = Int(beep * rate), period = Int((beep + gap) * rate), ramp = Int(0.01 * rate)
        for i in 0..<total {
            let j = i % period
            guard j < beepN else { data[i] = 0; continue }
            let env = Float(min(1, Double(min(j, beepN - j)) / Double(ramp)))
            data[i] = 0.6 * env * Float(sin(2 * .pi * frequency * Double(i) / rate))
        }
        return buf
    }
}
