import Foundation

/// Reuse all existing application local-command/credential gates. The pure
/// classifier's candidate label can only become MORE restrictive here.
@MainActor package enum ModelAutoRouteHost {
    package static func classify(_ text: String) -> AutoRouteAssessment? {
        let protected = Attachment.suspect(text) || Conversation.blocksRemote(text) ||
            Dialogue.statusQuery(text) || PersonalContext.exactQuery(text) != nil ||
            PersonalContext.candidateQuery(text) != nil || PersonalContext.explicitRecall(text)
        return ModelAutoRouteClassifier.classify(text, protectedByHost: protected)
    }

    package static func suggest(text: String, optIn: AutoRouteOptIn, forceLocal: Bool,
                                local: LocalProvider, openRouter: OpenRouterProvider,
                                budget: ModelBudgetState?) -> AutoRouteSuggestion? {
        guard let assessment = classify(text) else { return nil }
        return ModelAutoRoutePolicy.suggest(assessment: assessment, optIn: optIn,
            forceLocal: forceLocal, personaBytes: Persona.instructions.utf8.count,
            inventory: ModelRoutingInventory.current(local: local, openRouter: openRouter,
                                                     complexity: assessment.complexity),
            budget: budget)
    }
}
