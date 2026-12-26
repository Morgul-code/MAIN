import Foundation

/// Deliberately conservative energy gate. It is not speech recognition,
/// speaker identification, or acoustic echo cancellation.
struct InterruptionDetector {
    private var warmup = 0.0
    private var voiced = 0.0
    private var triggered = false

    mutating func process(rms: Double, seconds: Double) -> Bool {
        guard !triggered, rms.isFinite, rms >= 0, rms <= 1,
              seconds.isFinite, seconds > 0, seconds <= 0.5 else { return false }
        if warmup < 0.35 {
            warmup += seconds
            return false
        }
        // Reject short bangs and isolated noise. This cannot distinguish a
        // nearby speaker from the user's voice; headphones are recommended.
        if rms >= 0.035 { voiced += seconds } else { voiced = 0 }
        if voiced >= 0.28 {
            triggered = true
            return true
        }
        return false
    }
}
