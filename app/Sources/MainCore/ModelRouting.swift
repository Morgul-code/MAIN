import Foundation

/// Provider-neutral policy. No network calls, credentials, or personal prompt
/// data belong in the routing catalogue. The caller must enforce the selected
/// transport's independent consent and payment checks at dispatch.
package enum IntelligenceContour: String, Codable, CaseIterable, Sendable {
    case personal, engineering
}

package enum ModelWorkload: String, Codable, Sendable {
    case conversation, memory, planning, analysis, coding, testing
}

package enum ModelComplexity: Int, Codable, Sendable {
    case simple, moderate, difficult
}

package enum ModelPrivacy: Codable, Equatable, Sendable {
    /// User has not authorized transfer, or the context contains protected
    /// data. Never route it outside the device.
    case localOnly
    /// Exact outbound context has already been approved for the chosen
    /// provider, subject to that provider's own dispatch checks.
    case reviewedCloud
}

package enum ModelCapability: String, Codable, Hashable, Sendable {
    case text, streaming, tools, images, structuredOutput, code
}

package enum ModelPrice: Codable, Equatable, Sendable {
    case onDevice, free
    /// Integer micro-USD per one million tokens, supplied by a fresh catalogue.
    /// No default paid prices or model identifiers are embedded.
    case metered(inputMicrosPerMillion: Int64, outputMicrosPerMillion: Int64)
    case unknown

    package var isKnownFree: Bool {
        self == .onDevice || self == .free
    }

    /// Conservative ceiling to an integral micro-USD. Nil means invalid,
    /// unknown, or arithmetic overflow (never interpreted as free).
    package func ceilingMicros(input: Int64, output: Int64) -> Int64? {
        guard input >= 0, output >= 0 else { return nil }
        switch self {
        case .onDevice, .free: return 0
        case .unknown: return nil
        case .metered(let a, let b):
            guard a >= 0, b >= 0 else { return nil }
            let (x, xOverflow) = input.multipliedReportingOverflow(by: a)
            let (y, yOverflow) = output.multipliedReportingOverflow(by: b)
            let (sum, sumOverflow) = x.addingReportingOverflow(y)
            guard !xOverflow, !yOverflow, !sumOverflow else { return nil }
            return sum / 1_000_000 + (sum % 1_000_000 == 0 ? 0 : 1)
        }
    }
}

package struct ModelRouteIdentity: Codable, Hashable, Sendable {
    package let provider: String
    package let model: String
    package init(provider: String, model: String) {
        self.provider = provider
        self.model = model
    }
}

package struct ModelRouteCandidate: Codable, Equatable, Sendable {
    package let id: ModelRouteIdentity
    package let isLocal: Bool
    package let available: Bool
    package let capabilities: Set<ModelCapability>
    package let contextLimit: Int64?
    package let price: ModelPrice
    /// Trusted catalogue ranking, not model-generated quality claims.
    package let quality: Int

    package init(id: ModelRouteIdentity, isLocal: Bool, available: Bool,
                 capabilities: Set<ModelCapability>, contextLimit: Int64?,
                 price: ModelPrice, quality: Int = 0) {
        self.id = id; self.isLocal = isLocal; self.available = available
        self.capabilities = capabilities; self.contextLimit = contextLimit
        self.price = price; self.quality = quality
    }
}

package struct ModelRouteRequest: Sendable {
    package let contour: IntelligenceContour
    package let workload: ModelWorkload
    package let complexity: ModelComplexity
    package let privacy: ModelPrivacy
    package let capabilities: Set<ModelCapability>
    package let inputBound: Int64
    package let outputBound: Int64
    package let selected: ModelRouteIdentity?
    /// Consent for an exact explicitly selected paid model/rate, never for a
    /// different paid destination. The caller still needs a finite budget.
    package let approvedPaidPrice: ModelPrice?
    package let allowLocalFallback: Bool

    package init(contour: IntelligenceContour, workload: ModelWorkload,
                 complexity: ModelComplexity, privacy: ModelPrivacy,
                 capabilities: Set<ModelCapability> = [.text],
                 inputBound: Int64, outputBound: Int64,
                 selected: ModelRouteIdentity? = nil,
                 approvedPaidPrice: ModelPrice? = nil,
                 allowLocalFallback: Bool = false) {
        self.contour = contour; self.workload = workload
        self.complexity = complexity; self.privacy = privacy
        self.capabilities = capabilities; self.inputBound = inputBound
        self.outputBound = outputBound; self.selected = selected
        self.approvedPaidPrice = approvedPaidPrice
        self.allowLocalFallback = allowLocalFallback
    }
}

package enum ModelRouteDecision: Equatable, Sendable {
    case selected(ModelRouteCandidate)
    case localFallback(ModelRouteCandidate)
    case unavailable
}

package enum ModelRouter {
    /// Choose a single destination. No recursive retries, implicit paid
    /// fallback, cross-provider transfer of a selected cloud request, or
    /// execution are performed here.
    package static func choose(request: ModelRouteRequest,
                               candidates: [ModelRouteCandidate]) -> ModelRouteDecision {
        let (context, overflow) = request.inputBound.addingReportingOverflow(request.outputBound)
        guard !overflow, request.inputBound >= 0, request.outputBound > 0,
              Set(candidates.map(\.id)).count == candidates.count else { return .unavailable }

        var required = request.capabilities
        if request.workload == .coding || request.workload == .testing { required.insert(.code) }
        let eligible = candidates.filter { candidate in
            guard candidate.available, !candidate.id.provider.isEmpty, !candidate.id.model.isEmpty,
                  required.isSubset(of: candidate.capabilities),
                  let limit = candidate.contextLimit, limit >= context,
                  (candidate.isLocal && candidate.price == .onDevice) ||
                  (!candidate.isLocal && candidate.price != .onDevice) else { return false }
            if candidate.isLocal { return true }
            guard request.privacy == .reviewedCloud else { return false }
            if candidate.price == .free { return true }
            guard request.selected == candidate.id,
                  request.approvedPaidPrice == candidate.price,
                  case .metered = candidate.price,
                  candidate.price.ceilingMicros(input: request.inputBound, output: request.outputBound) != nil
            else { return false }
            return true
        }
        let prefersLocal = request.complexity == .simple || request.privacy == .localOnly ||
            request.workload == .memory
        let ranked = eligible.sorted {
            if $0.isLocal != $1.isLocal {
                return prefersLocal ? $0.isLocal : !$0.isLocal
            }
            if $0.quality != $1.quality { return $0.quality > $1.quality }
            if $0.id.provider != $1.id.provider { return $0.id.provider < $1.id.provider }
            return $0.id.model < $1.id.model
        }
        if let selected = request.selected {
            if let exact = eligible.first(where: { $0.id == selected }) { return .selected(exact) }
            if request.allowLocalFallback, let local = ranked.first(where: \.isLocal) {
                return .localFallback(local)
            }
            return .unavailable
        }
        guard let best = ranked.first else { return .unavailable }
        return .selected(best)
    }
}
