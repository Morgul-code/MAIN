import Foundation
import MainDomain

package enum VoiceRateCommand {
    /// Local settings change only; ordinary questions about speech or
    /// quoted directives must not accidentally change playback speed.
    package static func rate(_ input: String, current: Double) -> Double? {
        guard !input.contains(where: { "\n?\"«»“”`".contains($0) }) else { return nil }
        let q = Conversation.clean(input).normalized
        let prefix = #"^(?:(?:мэйн|ну|давай|пожалуйста)[, ]+)*(?:(?:говори|разговаривай|озвучивай|читай)(?: (?:чуть|немного|пожалуйста))? )?(?:(?:чуть|немного) )?"#
        if Intent.capture(prefix + #"(?:быстрее|побыстрее)(?:,? пожалуйста)?$"#, q) != nil {
            return min(1.4, (current * 10 + 1).rounded() / 10)
        }
        if Intent.capture(prefix + #"(?:медленнее|помедленнее)(?:,? пожалуйста)?$"#, q) != nil {
            return max(0.6, (current * 10 - 1).rounded() / 10)
        }
        if Intent.capture(prefix + #"(?:обычная скорость|нормальная скорость|как обычно)$"#, q) != nil { return 1 }
        return nil
    }
}
