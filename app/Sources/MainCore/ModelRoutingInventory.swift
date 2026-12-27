import Foundation

/// Builds a fresh read-only snapshot of the application's actual provider
/// state. No model-list fetch, API key access, local installation or generation.
@MainActor package enum ModelRoutingInventory {
    package static func current(local: LocalProvider?, openRouter: OpenRouterProvider?,
                                complexity: ModelComplexity) -> [ModelRouteInventoryItem] {
        var items: [ModelRouteInventoryItem] = []
        if let local {
            for model in LocalProvider.Model.allCases {
                // App's pinned Ollama settings, not the models' advertised
                // maximum context lengths. Every actual dispatch rechecks the digest.
                let available = local.catalogReachable && local.installed.contains(model)
                let sizePreference: Int
                switch model {
                case .compact: sizePreference = complexity == .simple ? 3 : 1
                case .balanced: sizePreference = complexity == .simple ? 2 : 3
                case .large: sizePreference = complexity == .simple ? 1 : 2
                }
                let candidate = ModelRouteCandidate(
                    id: .init(provider: ModelRoutingAdvisor.localProvider, model: model.rawValue),
                    isLocal: true, available: available, capabilities: [.text, .streaming, .code],
                    contextLimit: 4096, price: .onDevice, quality: sizePreference)
                items.append(.init(candidate: candidate, displayName: model.title, outputLimit: 512,
                                   currentlySelected: local.model == model))
            }
        }
        if let router = openRouter {
            let ready = router.hasKey && router.connected && !router.catalogNeedsRefresh && !router.busy
            for model in router.models {
                var capabilities: Set<ModelCapability> = [.text, .streaming, .code]
                if model.supportsTools { capabilities.insert(.tools) }
                // Ranking is an interface preference only: retain a selected
                // free route, then free router, then stable ID. It is not a
                // benchmark or claim that any provider can reliably code.
                let preference = model.id == router.selectedModelID ? 2 :
                    model.id == OpenRouterProvider.freeRouter ? 1 : 0
                let candidate = ModelRouteCandidate(
                    id: .init(provider: ModelRoutingAdvisor.openRouterProvider, model: model.id),
                    isLocal: false, available: ready, capabilities: capabilities,
                    contextLimit: Int64(model.contextLength), price: .free, quality: preference)
                items.append(.init(candidate: candidate, displayName: model.name, outputLimit: 2048,
                                   currentlySelected: model.id == router.selectedModelID))
            }
        }
        return items
    }
}
