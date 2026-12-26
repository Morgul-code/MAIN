import Foundation

/// Local voice-onset approximation. It is not speech recognition, speaker
/// identification or acoustic echo cancellation. Use headphones while testing.
struct InterruptionDetector {
    private var warmup = 0.0
    private var noiseEnergy = 0.0
    private var noiseFloor = 0.0
    private var voiced = 0.0
    private var gap = 0.0
    private var triggered = false

    mutating func process(rms: Double, seconds: Double) -> Bool {
        guard !triggered, rms.isFinite, rms >= 0, rms <= 1,
              seconds.isFinite, seconds > 0, seconds <= 0.5 else { return false }
        if warmup < 0.24 {
            warmup += seconds
            noiseEnergy += rms * seconds
            noiseFloor = noiseEnergy / warmup
            return false
        }
        // A quiet microphone may produce conversational speech well below
        // 0.035 RMS. Calibrate to the input's noise floor and tolerate brief
        // consonant gaps instead of requiring a continuous loud tone.
        let threshold = min(0.055, max(0.010, noiseFloor * 2.5))
        if rms >= threshold {
            voiced += seconds
            gap = 0
        } else {
            gap += seconds
            // Update only on quiet frames; sustained speech must not raise
            // its own threshold. Smooth over roughly half a second.
            if voiced == 0 {
                let weight = min(1, seconds * 2)
                noiseFloor = noiseFloor * (1 - weight) + rms * weight
            }
            if gap >= 0.10 { voiced = 0 }
        }
        if voiced >= 0.18 {
            triggered = true
            return true
        }
        return false
    }
}
