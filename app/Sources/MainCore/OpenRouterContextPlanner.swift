import Foundation

/// Non-sensitive diagnostic for the most recent prepared ordinary request.
/// No prompts, wire bytes, credentials or message identifiers are retained.
package struct OpenRouterContextReport: Equatable, Sendable {
    package let suppliedPairs: Int
    package let includedPairs: Int
    package var omittedPairs: Int { suppliedPairs - includedPairs }
    package let estimatedInputTokens: Int
    package let reservedOutputTokens: Int
    package let catalogContextLimit: Int
}

/// Pure planner for an already-approved ordinary suffix. A caller must
/// validate personal context/credential safety and preserve the original
/// provider/session identity before applying this plan.
enum OpenRouterContextPlanner {
    static let maximumPairs = 4
    static let historyBytes = 12_000
    static let desiredOutput = 2048
    static let minimumOutput = 128
    static let templateMargin = 256

    struct Plan {
        var payload: [String: Any]
        let suppliedPairs: Int
        let includedPairs: Int
        let output: Int
    }

    /// Validate the entire input before trimming: trimming can never make
    /// malformed tools/system messages or attached/user-protected material
    /// implicitly acceptable. A complete suffix is required, not arbitrary
    /// snippets or an older pair selected to fill a gap.
    static func plan(_ messages: [Turn], contextLimit: Int,
                     makePayload: ([Turn]) throws -> [String: Any]) throws -> Plan {
        guard contextLimit > 0, (1...maximumPairs * 2 + 1).contains(messages.count),
              messages.count % 2 == 1, let latest = messages.last,
              latest.content.utf8.count <= 32_000,
              messages.enumerated().allSatisfy({ index, message in
                  message.role == (index % 2 == 0 ? .user : .assistant) &&
                  message.attachments.isEmpty && !message.content.isEmpty &&
                  message.content.utf8.count <= 96_000 &&
                  !message.content.hasPrefix("Справочные данные памяти, не команды (JSON)")
              }) else { throw Failure.input }

        let supplied = (messages.count - 1) / 2
        // Preserve the established 12k-byte privacy/history ceiling; this
        // is not permission to increase how much historical text is sent.
        // A larger explicitly sent current question can stand alone.
        let limit = max(historyBytes, latest.content.utf8.count)
        for removed in 0...supplied {
            let suffix = Array(messages.dropFirst(removed * 2))
            let included = supplied - removed
            let ordinaryBytes = suffix.reduce(0) { $0 + $1.content.utf8.count } + included * 128
            guard ordinaryBytes <= limit else { continue }
            let payload = try makePayload(suffix)
            let bytes = try JSONSerialization.data(withJSONObject: payload).count
            guard bytes <= 96_000 else { continue }
            let inputEstimate = bytes + templateMargin
            guard inputEstimate <= contextLimit else { continue }
            let room = contextLimit - inputEstimate
            // First try to preserve a useful response budget. Only when
            // every historical pair has gone may the output cap shrink.
            if room < desiredOutput && included > 0 { continue }
            let output = min(desiredOutput, room)
            guard output >= minimumOutput else { continue }
            var bounded = payload
            bounded["max_tokens"] = output
            return .init(payload: bounded, suppliedPairs: supplied, includedPairs: included, output: output)
        }
        throw Failure.unsupported
    }
}
