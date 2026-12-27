import Foundation

/// A provider's actual request control, not a prompt suggestion. The default
/// leaves the transport unchanged; no unsupported effort reaches the wire.
package enum ModelReasoningEffort: String, CaseIterable, Hashable, Codable, Sendable {
    case providerDefault
    case low, medium, high, xhigh, max

    package var title: String {
        switch self {
        case .providerDefault: "Авто"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "XHigh"
        case .max: "Max"
        }
    }
}

/// Describes the adapter in MAIN, not every advertised upstream capability.
/// Proposals are never execution receipts or permission to call a tool.
package enum ModelToolInteraction: String, Equatable, Sendable {
    case none
    case reviewedProposal
    case localControlledProposal
}

package struct ModelProviderDescriptor: Equatable, Sendable {
    package let id: ModelRouteIdentity
    package let title: String
    package let mode: Mode
    package let ready: Bool
    package let capabilities: Set<ModelCapability>
    package let toolInteraction: ModelToolInteraction
    package let reasoningEfforts: [ModelReasoningEffort]
    package let reasoningEffort: ModelReasoningEffort

    package init(id: ModelRouteIdentity, title: String, mode: Mode, ready: Bool,
                 capabilities: Set<ModelCapability>, toolInteraction: ModelToolInteraction = .none,
                 reasoningEfforts: [ModelReasoningEffort] = [.providerDefault],
                 reasoningEffort: ModelReasoningEffort = .providerDefault) {
        self.id = id; self.title = title; self.mode = mode; self.ready = ready
        self.capabilities = capabilities; self.toolInteraction = toolInteraction
        self.reasoningEfforts = reasoningEfforts; self.reasoningEffort = reasoningEffort
    }
}

/// Providers opt into this capability interface while existing synthetic
/// or legacy AIProvider implementations retain their conservative behavior.
@MainActor package protocol DescribedModelProvider: AIProvider {
    var modelDescriptor: ModelProviderDescriptor? { get }
    func setReasoningEffort(_ effort: ModelReasoningEffort) throws
}

package extension DescribedModelProvider {
    func setReasoningEffort(_ effort: ModelReasoningEffort) throws { throw Failure.unsupported }
}

/// Read-only registry of the live adapter objects supplied by the host. This
/// is intentionally not an automatic router: registration confers no network,
/// history, billing or tool authorization. A host must use its ordinary
/// privacy/consent/budget checks before invoking a resolved adapter.
@MainActor package struct ModelProviderRegistry {
    private let adapters: [any DescribedModelProvider]

    package init(adapters: [any AIProvider]) {
        self.adapters = adapters.compactMap { $0 as? any DescribedModelProvider }
    }

    package var descriptors: [ModelProviderDescriptor] {
        let rows = adapters.compactMap(\.modelDescriptor)
        let counts = Dictionary(grouping: rows, by: \.id)
        return rows.filter { counts[$0.id]?.count == 1 }
    }

    package func resolve(_ id: ModelRouteIdentity, requireReady: Bool = true) -> (any DescribedModelProvider)? {
        let matches = adapters.filter { $0.modelDescriptor?.id == id }
        guard matches.count == 1, let adapter = matches.first,
              !requireReady || (adapter.modelDescriptor?.ready == true && adapter.capabilities.ready) else { return nil }
        return adapter
    }
}

/// Public Responses API model documentation, exact unversioned IDs only.
/// Account availability is independently established from the signed-in
/// user's /models catalogue. An unknown slug receives no guessed control.
enum ChatGPTPlanReasoning {
    static func supported(_ slug: String) -> [ModelReasoningEffort] {
        switch slug {
        case "gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna":
            return ModelReasoningEffort.allCases
        default:
            return [.providerDefault]
        }
    }

    // Only explicit effort changes carry this extra bound. Ordinary and
    // structured proposal requests retain their existing wire limits.
    static let maxOutput = 16_384
}

extension PlanProvider: DescribedModelProvider {}

extension LocalProvider: DescribedModelProvider {
    package var modelDescriptor: ModelProviderDescriptor? {
        .init(id: .init(provider: ModelRoutingAdvisor.localProvider, model: model.rawValue),
              title: capabilities.model, mode: .local, ready: capabilities.ready,
              capabilities: [.text, .streaming, .code, .structuredOutput],
              toolInteraction: .localControlledProposal)
    }
}

extension GeminiChatProvider: DescribedModelProvider {
    package var modelDescriptor: ModelProviderDescriptor? {
        .init(id: .init(provider: "gemini-developer", model: model.rawValue),
              title: capabilities.model, mode: .gemini, ready: capabilities.ready,
              capabilities: [.text, .images, .structuredOutput],
              toolInteraction: .reviewedProposal)
    }
}

extension OpenRouterModel {
    var adapterCapabilities: Set<ModelCapability> {
        var result: Set<ModelCapability> = supportsChat ? [.text, .streaming, .code] : []
        if supportsTools { result.insert(.tools) }
        return result
    }
}

extension OpenRouterProvider: DescribedModelProvider {
    package var modelDescriptor: ModelProviderDescriptor? {
        guard let model = models.first(where: { $0.id == selectedModelID }) else { return nil }
        return .init(id: .init(provider: ModelRoutingAdvisor.openRouterProvider, model: model.id),
                     title: model.name, mode: .openrouter, ready: capabilities.ready,
                     capabilities: model.adapterCapabilities,
                     toolInteraction: model.supportsTools ? .reviewedProposal : .none)
    }
}
