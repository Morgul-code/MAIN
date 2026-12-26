import Foundation

/// A conservative coincidence gate for the on-device SoundAnalysis classifier.
/// RMS is only supporting evidence; volume alone can never stop playback.
/// Neither this gate nor a speech class proves who spoke or which words.
struct InterruptionDetector {
    private var elapsed = 0.0
    private var warmup = 0.0
    private var noiseEnergy = 0.0
    private var noiseFloor = 0.0
    private var voiced = 0.0
    private var gap = 0.0
    private var runStart = 0.0
    private var qualifying: [(start: Double, end: Double)] = []
    private var triggered = false

    mutating func observe(rms: Double, seconds: Double) {
        guard !triggered, rms.isFinite, rms >= 0, rms <= 1,
              seconds.isFinite, seconds > 0, seconds <= 0.5 else { return }
        let start = elapsed
        elapsed += seconds
        // Keep only recent energy intervals, not audio or recognized text.
        qualifying.removeAll { elapsed - $0.end > 3.0 }
        if warmup < 0.30 {
            warmup += seconds
            noiseEnergy += rms * seconds
            noiseFloor = noiseEnergy / warmup
            return
        }
        let threshold = min(0.065, max(0.014, noiseFloor * 2.7))
        if rms >= threshold {
            if voiced == 0 { runStart = start }
            voiced += seconds
            gap = 0
            if voiced >= 0.24 {
                if let last = qualifying.last, last.start == runStart {
                    qualifying[qualifying.count - 1].end = elapsed
                } else { qualifying.append((runStart, elapsed)) }
            }
        } else {
            gap += seconds
            if voiced == 0 {
                let weight = min(1, seconds * 2)
                noiseFloor = noiseFloor * (1 - weight) + rms * weight
            }
            if gap >= 0.10 { voiced = 0 }
        }
    }

    /// The classifier's speech result must overlap sustained microphone energy
    /// in the SAME recent audio interval. Strong music/noise, short taps and
    /// late or malformed classifier callbacks are not enough.
    mutating func speech(confidence: Double, start: Double, duration: Double) -> Bool {
        guard !triggered, confidence.isFinite, (0.80...1).contains(confidence),
              start.isFinite, start >= 0, duration.isFinite, (0.20...3.0).contains(duration) else { return false }
        let end = start + duration
        guard end <= elapsed + 0.08, elapsed - end <= 1.2,
              qualifying.contains(where: { max(0, min(end, $0.end) - max(start, $0.start)) >= 0.20 }) else { return false }
        triggered = true
        return true
    }
}
