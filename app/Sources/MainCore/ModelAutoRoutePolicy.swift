import Foundation

/// A privacy hint is not permission. Only a narrow apparently generic
/// request may become a free-cloud candidate, and only after the owner
/// separately opts in. Unclassified requests remain local by default.
package enum AutoRoutePrivacy: String, Sendable {
    case protected, unclassified, genericCandidate
}

package struct AutoRouteAssessment: Equatable, Sendable {
    package let workload: ModelWorkload
    package let complexity: ModelComplexity
    package let privacy: AutoRoutePrivacy
    package let inputBytes: Int
}

package struct AutoRouteOptIn: Equatable, Sendable {
    package let enabled: Bool
    package let ownerAllowsNonPersonalFreeCloud: Bool
    package init(enabled: Bool = false, ownerAllowsNonPersonalFreeCloud: Bool = false) {
        self.enabled = enabled
        self.ownerAllowsNonPersonalFreeCloud = ownerAllowsNonPersonalFreeCloud
    }
}

package enum ModelAutoRouteClassifier {
    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// No LLM, catalog request, filesystem, memory lookup or persisted
    /// text. Classification is a conservative heuristic, not a PII guarantee.
    package static func classify(_ raw: String, protectedByHost: Bool = false) -> AutoRouteAssessment? {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...4000).contains(q.count), raw.utf8.count <= 32_000,
              raw.unicodeScalars.allSatisfy({
                  !CharacterSet.controlCharacters.contains($0) || ["\n", "\t", "\r"].contains(String($0))
              }) else { return nil }

        let memory = matches(q, #"\b(?:вспомни|запомни|памят\w*|что ты помнишь|что ты знаешь обо мне|remember|recall|my memory)\b"#)
        let service = matches(q, #"\b(?:gmail|todoist|календар\w*|почт\w*|письм\w*|дедлайн\w*|расписани\w*|проект\w*\s+main|приложени\w*\s+main|задач\w*\s+main|calendar|email|inbox|deadline)\b"#)
        let personal = matches(q, #"\b(?:я|меня|мне|мной|мой|моя|моё|мое|мои|моим|моей|моего|моих|моём|моем|наш|наша|наше|наши|наших|у меня|для меня|i|me|my|mine|we|our|ours|личн\w*|конфиденциал\w*|приватн\w*|частн\w*|секрет\w*|парол\w*|паспорт\w*|телефон\w*|адрес\w*|кредит\w*|зарплат\w*|банк\w*|болит|болезн\w*|здоровь\w*|симптом\w*|оценк\w*|успеваем\w*|фио|имя|фамили\w*|отчеств\w*|дата рождения|контакт\w*|аккаунт\w*|профил\w*|клиент\w*|customer\w*|employee\w*|contact\w*|account\w*|birthdate|name[d]?|private|confidential|password|credential|token|secret|salary|diagnosis|medical|financial)\b"#)
        let riskyIdentifier = matches(q, #"(?:https?://|file://|(?:^|\s)(?:~/|/(?:Users|home|private|tmp|var|etc|opt|Library|root)/|[a-z]:\\)|[\p{L}\p{N}._%+-]+@[\p{L}\p{N}.-]+\.[\p{L}]{2,}|(?:\+?\d[\s()\-]*){10,}|(?:api[_-]?key|authorization|access_token|refresh_token|secret)\s*["']?\s*[:=]|(?:AIza|sk-|ghp_|github_pat_)[a-z0-9._-]{8,}|-----BEGIN|bearer\s+\S+)"#)
        // A pasted code/log/data block or a named person is not a narrow
        // generic request, even if it contains technical terms. Route it
        // locally; the ordinary manual provider flow remains separate.
        let dataLike = q.utf8.count > 500 || q.contains(where: \.isNewline) ||
            q.contains("~~~") || q.contains("```") || q.contains("{") || q.contains("}")
        let possibleName = matches(q, #"(?-i:\b[А-ЯЁ][а-яё]{2,}\s+[А-ЯЁ][а-яё]{2,}\b)"#)
        let localCommand = q.hasPrefix("/") || matches(q, #"\b(?:не отправляй|не передавай|не сохраняй|только локально|без облака|между нами|создай задачу|добавь задачу|напомни|запиши в|отправь письмо|удали запись|перенеси встречу|local only|do not upload|do not send)\b"#)
        let technical = matches(q, #"\b(?:алгоритм\w*|структур\w* данных|код\w*|программ\w*|javascript|typescript|python|swift|java|kotlin|rust|golang|sql|postgresql|react|svelte|promise\w*|event loop|rabbitmq|http|json|graphql|git|docker|linux|компилятор\w*|класс\w*|функци\w*|бинарн\w* поис\w*|рекурси\w*|алгебр\w*|математик\w*|теорем\w*|физик\w*|геометри\w*|хими\w*|algorithm\w*|code|function\w*|programming|compiler\w*|math\w*|theorem\w*)\b"#)
        let publicInstruction = matches(q, #"^(?:объясни|сравни|расскажи|покажи|приведи|реши|найди|вычисли|напиши|реализуй|спроектируй|проанализируй|проверь|что такое|как работает|чем отличается|почему|explain|compare|show|give|solve|calculate|write|implement|design|analy[sz]e|test|what is|how does|why)\b"#)
        let arithmetic = matches(q, #"^[\d\s+\-*/().,×÷=^%?]+$"#) && matches(q, #"[+\-*/×÷=^%]"#)
        let codeRequest = technical && matches(q, #"\b(?:напиши|реализуй|спроектируй|исправь|допиши|код|программ\w*|write|implement|debug|refactor|code|programming)\b"#)
        let testing = technical && matches(q, #"\b(?:тест\w*|регресси\w*|unit test\w*|test\w*|benchmark\w*)\b"#)
        let planning = service || localCommand || matches(q, #"\b(?:план\w*|запланируй|распланируй|plan\w*|schedule\w*)\b"#)
        let analysis = matches(q, #"\b(?:анализ\w*|сравни|объясни|чем отличается|проанализируй|analy[sz]\w*|compare|explain)\b"#)
        let workload: ModelWorkload = if memory { .memory }
            else if localCommand || service { .planning }
            else if testing { .testing }
            else if codeRequest { .coding }
            else if planning { .planning }
            else if analysis { .analysis }
            else { .conversation }

        let complex = matches(q, #"\b(?:архитектур\w*|отказоустойчив\w*|транзакци\w*|распредел[её]н\w*|оптимиз\w*|отлад\w*|многопоточ\w*|асинхрон\w*|architect\w*|distributed|concurren\w*|debug\w*|optimi[sz]\w*|trade.?off\w*|security)\b"#)
        let complexity: ModelComplexity
        if q.utf8.count > 900 || q.split(whereSeparator: \.isNewline).count > 5 || complex { complexity = .difficult }
        else if q.utf8.count > 220 || codeRequest || testing || (analysis && technical) { complexity = .moderate }
        else { complexity = .simple }

        let privacy: AutoRoutePrivacy
        if protectedByHost || memory || service || personal || riskyIdentifier || localCommand || possibleName {
            privacy = .protected
        } else if !dataLike && ((technical && publicInstruction) || arithmetic) {
            privacy = .genericCandidate
        } else { privacy = .unclassified }
        return .init(workload: workload, complexity: complexity, privacy: privacy, inputBytes: raw.utf8.count)
    }
}

package struct AutoRouteSuggestion: Equatable, Sendable {
    package let assessment: AutoRouteAssessment
    package let plan: ModelRoutePlan
    package let recommendation: ModelRouteRecommendation
}

package enum ModelAutoRoutePolicy {
    /// Preview only. Personal contour is never relabeled engineering simply
    /// because the request mentions code. Select once from actual inventory
    /// and re-evaluate at the owner's button; never dispatch or retry.
    package static func suggest(assessment: AutoRouteAssessment, optIn: AutoRouteOptIn,
                                forceLocal: Bool, personaBytes: Int,
                                inventory: [ModelRouteInventoryItem], budget: ModelBudgetState?,
                                at: Date = Date()) -> AutoRouteSuggestion? {
        guard optIn.enabled, (1...32_000).contains(assessment.inputBytes),
              (0...128_000).contains(personaBytes) else { return nil }
        let localPlan = ModelRoutePlan(contour: .personal, workload: assessment.workload,
            complexity: assessment.complexity, permitCloudRecommendation: false, forceLocal: true,
            // Planning estimate only. The local context limit is 4096; be
            // conservative for long prompts rather than truncate owner text.
            inputTokens: Int64(assessment.inputBytes + 2048), outputTokens: 512)
        let local = ModelRoutingAdvisor.preview(localPlan, inventory: inventory, budget: budget, at: at)
        let localSuggestion = AutoRouteSuggestion(assessment: assessment, plan: localPlan, recommendation: local)
        let allowCloud = !forceLocal && optIn.ownerAllowsNonPersonalFreeCloud && assessment.privacy == .genericCandidate
        guard allowCloud else { return localSuggestion }
        if assessment.complexity == .simple, local.item != nil { return localSuggestion }
        let cloudPlan = ModelRoutePlan(contour: .personal, workload: assessment.workload,
            complexity: assessment.complexity, permitCloudRecommendation: true, forceLocal: false,
            // Full Persona plus request text/framing; ordinary transport
            // independently computes the actual serialized-byte reservation.
            inputTokens: Int64(personaBytes + assessment.inputBytes + 768), outputTokens: 2048)
        let cloud = ModelRoutingAdvisor.preview(cloudPlan, inventory: inventory, budget: budget, at: at)
        if cloud.item?.candidate.isLocal == false {
            return .init(assessment: assessment, plan: cloudPlan, recommendation: cloud)
        }
        // This is a preview preference before any provider selection or
        // network request. No fallback or automatic resend after failure.
        if local.item != nil { return localSuggestion }
        return .init(assessment: assessment, plan: cloudPlan, recommendation: cloud)
    }
}
