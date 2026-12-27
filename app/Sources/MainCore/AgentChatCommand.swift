import Foundation

/// Reserve only explicit work requests, not ordinary conversation mentioning
/// the assistant. The goal stays on Mac even when the selected chat is cloud.
package struct AgentChatCommand: Equatable, Sendable {
    package let goal: String
    package let executeRequested: Bool

    private static let explicit = #"(?i)^\s*(?:/автопилот|/agentloop|автопилот|агент\s+мэйн)(?:\b|$)[\s:,-]*"#
    private static let natural = #"(?i)^\s*(?:(?:мэйн|main)[, ]+)?(?:спланируй(?:\s+мне)?\s+(?:мой\s+)?(?:день|неделю)(?:\b|$)|(?:проверь|посмотри|разбери|проанализируй)\s+(?:(?:мои|мой|текущие|текущий)\s+)?(?:задачи|дела|проекты|план|память|почту|входящие|gmail|todoist|календарь)\b[^\n]{0,180}\b(?:и|затем)\s+(?:составь|предложи|спланируй|объясни|выдели|расставь|создай|добавь|заверши|переименуй|отметь)\b|(?:учти|используй)\s+(?:мою\s+)?память\b[^\n]{0,180}\b(?:и|затем)\s+(?:составь|предложи|спланируй|создай|добавь)\b)"#

    private static let completeProjectStep = #"(?i)^\s*(?:(?:мэйн|main)[, ]+)?(?:заверши|закрой|отметь|выполни)\s+шаг\s+[^\n]{2,240}\bпроект(?:а|е)\b\s+[^\n]{2,120}$"#

    package var wantsProjectStepCompletion: Bool {
        executeRequested && goal.range(of: Self.completeProjectStep, options: .regularExpression) != nil
    }

    package var requestsMemory: Bool {
        goal.range(of: #"(?i)\b(?:учти|используй|посмотри|найди|возьми|прочитай)\b[^\n]{0,40}\bпамят\w*"#,
                                        options: .regularExpression) != nil
    }

    package var requestedServices: Set<String> {
        var result = Set<String>()
        let sources = [
            ("gmail", #"(?i)\b(?:gmail|почт[ауеы]|входящ\w* письм\w*)\b"#),
            ("todoist", #"(?i)\b(?:todoist|to-doist|тудуист|тодоист)\b"#),
            ("calendar", #"(?i)\b(?:calendar|календар(?:ь|я|е|ю|[её]м))\b"#)
        ]
        for (name, pattern) in sources where goal.range(of: pattern, options: .regularExpression) != nil { result.insert(name) }
        return result
    }

    package var wantsServiceRead: Bool {
        goal.range(of: #"(?i)\b(?:покажи|прочитай|проверь|посмотри|разбери|проанализируй|спланируй|составь|учти|используй|найди|узнай|что|какие|сколько)\b"#, options: .regularExpression) != nil
    }

    /// A one-day, read-only plan may combine the explicitly named schedules.
    /// Never silently extend a generic request to an external service.
    package var wantsDayContext: Bool {
        guard !executeRequested, wantsServiceRead,
              requestedServices.isSubset(of: ["todoist", "calendar"]),
              goal.range(of: #"(?i)\b(?:памят\w*|недел\w*|завтра|послезавтра)\b"#, options: .regularExpression) == nil else { return false }
        return goal.range(of: #"(?i)\b(?:спланируй(?:\s+мне)?\s+(?:мой\s+)?день|(?:план|планирование)\s+(?:на\s+)?сегодня|план\s+(?:моего\s+)?дня)\b"#,
                          options: .regularExpression) != nil
    }

    package var explicitlyLocalWrite: Bool {
        goal.range(of: #"(?i)\b(?:локальн\w*|на\s+mac|на\s+маке|в\s+main|в\s+мэйне)\b"#, options: .regularExpression) != nil
    }

    /// Avoid interpreting a local project/file request as a normal cloud
    /// turn in isolated work-pair or optional preview surfaces.
    package static func blocksIsolatedProjectRead(_ text: String) -> Bool {
        text.range(of: #"(?i)^\s*(?:покажи|прочитай|посмотри|разбери|проанализируй)\s+(?:проект|файл)\s+"#, options: .regularExpression) != nil
    }

    package static func isFollowup(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"(?i)^(?:ну\s+|давай\s+|а\s+)*(?:продолжай|продолжим|что\s+(?:дальше|следующее)|что\s+мне\s+делать\s+дальше|с\s+чего\s+начать|из\s+чего\s+начать|какой\s+следующий\s+шаг|дальше)[.!?]*$"#, options: .regularExpression) != nil
    }

    package enum NaturalCreation: Equatable, Sendable {
        case literalProject(String), literalTask(String), modelPlan(String), clarify
    }

    /// Narrow imperative ingress. Exact ordinary task creation continues
    /// through the existing SimpleTask/Mission route. Mere discussion,
    /// questions, quoted instructions and hypothetical examples are not writes.
    package static func naturalCreation(_ source: String) -> NaturalCreation? {
        var goal = source.trimmingCharacters(in: .whitespacesAndNewlines)
        goal = goal.replacingOccurrences(of: #"(?i)^(?:(?:мэйн|майн|main|пожалуйста)[, ]+|можешь[ ]+)+"#, with: "", options: .regularExpression)
        let quotedTask = try? NSRegularExpression(pattern: #"(?i)^(?:создай|добавь|запиши)\s+(?:мне\s+)?(?:новую\s+)?задачу[: ,]+(?:«([^«»\n]{2,180})»|"([^"\n]{2,180})")(?:\s+(?:в MAIN|в Мэйне|в Майне|локально))?$"#)
        let literalTask = quotedTask?.firstMatch(in: goal, range: NSRange(goal.startIndex..., in: goal))
        let project = goal.range(of: #"(?i)^(?:создай|добавь|заведи|организуй)\s+(?:(?:мне|новый)\s+){0,2}проект\b"#, options: .regularExpression) != nil
        let directPlural = goal.range(of: #"(?i)^(?:создай|добавь|запиши)\s+(?:мне\s+)?(?:(?:несколько|список|набор)\s+)?задач(?:и)?\b"#, options: .regularExpression) != nil
        let planAndWrite = goal.range(of: #"(?i)^(?:составь|разбей|спланируй|придумай|предложи)\b[^\n]{2,350}\b(?:и|затем|потом)\s+(?:создай|добавь|запиши)\s+(?:мне\s+)?задач(?:и)?\b"#, options: .regularExpression) != nil && goal.range(of: #"(?i)\bпроект\w*\b"#, options: .regularExpression) != nil
        guard project || directPlural || planAndWrite || literalTask != nil else { return nil }
        guard goal.count <= 1200, !AgentMissionModelContract.suspect(goal),
              goal.range(of: #"(?i)\b(?:github|gitlab|todoist|gmail|drive|календар[ьяею]|почт[ауеы]|внешн\w*|удали|отправь|опубликуй|запусти|синхронизируй)\b"#,
                         options: .regularExpression) == nil,
              goal.range(of: #"(?i)\b(?:не\s+(?:создавай|добавляй|записывай)|если|представь|допустим)\b"#, options: .regularExpression) == nil else { return .clarify }
        if let literalTask, let span = [1, 2].compactMap({ Range(literalTask.range(at: $0), in: goal) }).first {
            return .literalTask(String(goal[span]))
        }
        goal = goal.replacingOccurrences(of: #"(?i)[ ,]+(?:в MAIN|в Мэйне|в Майне|локально)[.!]?$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if goal.hasSuffix("?") { return .clarify }
        if directPlural || planAndWrite {
            let topicless = goal.range(of: #"(?i)^(?:создай|добавь|запиши)\s+(?:мне\s+)?(?:(?:несколько|список|набор)\s+)?задач(?:и)?[.!]?$"#, options: .regularExpression) != nil
            return goal.count > 16 && !topicless ? .modelPlan(goal) : .clarify
        }
        let planning = goal.range(of: #"(?i)\b(?:и|затем|потом)\s+(?:(?:разбей|распланируй|распиши|составь|придумай|предложи)\b[^\n]{0,160}\b(?:задач\w*|шаг\w*|план)|(?:создай|добавь|запиши)\s+(?:мне\s+)?(?:(?:в него|к нему|для него)\s+)?(?:несколько\s+|список\s+|набор\s+)?задач(?:и)?\b)"#, options: .regularExpression) != nil
        return planning ? .modelPlan(goal) : .literalProject(goal)
    }

    package static func matches(_ text: String) -> Bool {
        naturalCreation(text) != nil || text.range(of: explicit, options: .regularExpression) != nil ||
        text.range(of: natural, options: .regularExpression) != nil ||
        text.range(of: completeProjectStep, options: .regularExpression) != nil || AgentRemoteChatCommand.matchesPriority(text) || AgentRemoteChatCommand.matchesDeadline(text)
    }

    package static func parse(_ text: String, armed: Bool = false) -> Self? {
        guard (armed || matches(text)), text.utf8.count <= 8_000 else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = trimmed.range(of: explicit, options: .regularExpression)
        let raw = prefix.map { String(trimmed[$0.upperBound...]) } ?? trimmed
        let goal = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...1200).contains(goal.count), !AgentMissionModelContract.suspect(goal),
              !goal.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }) else { return nil }
        // Explicit create verbs alone are not blanket consent. The loop
        // separately checks literal exact owner action + stored write opt-in.
        let execute = AgentRemoteChatCommand.matchesPriority(goal) || AgentRemoteChatCommand.matchesDeadline(goal) || goal.range(of: #"(?i)\b(?:создай|добавь|запиши|выполни|заверши|переименуй|отметь|закрой)\b"#, options: .regularExpression) != nil
        return .init(goal: goal, executeRequested: execute)
    }
}


package enum AgentRemoteChatCommand {
    private static let lead = #"(?i)^\s*(?:/облачный-агент|/cloud-agent|облачный\s+агент)(?:\b|$)[\s:,-]*"#
    package static func matches(_ text: String) -> Bool { text.range(of: lead, options: .regularExpression) != nil }
    package struct ExistingIntent: Equatable, Sendable {
        package let tool, title: String
        package let value: String?
    }

    private static let quoted = #"(«[^«»\n]{2,180}»|"[^"\n]{2,180}")"#
    package static func matchesCompletion(_ goal: String) -> Bool {
        goal.range(of: #"(?i)^\s*(?:заверши|закрой|отметь выполненной)\b"#, options: .regularExpression) != nil
    }
    package static func matchesPriority(_ goal: String) -> Bool {
        goal.range(of: #"(?i)^\s*(?:установи|поменяй|измени)\s+приоритет\s+задачи\b"#, options: .regularExpression) != nil
    }
    package static func matchesDeadline(_ goal: String) -> Bool {
        goal.range(of: #"(?i)^\s*(?:установи|поменяй|измени)\s+срок\s+задачи\b"#, options: .regularExpression) != nil
    }
    package static func matchesExisting(_ goal: String) -> Bool {
        matchesCompletion(goal) || matchesPriority(goal) || matchesDeadline(goal) || goal.range(of: #"(?i)^\s*(?:переименуй\b|добавь\s+шаг\b|отметь\s+выполненным\b)"#, options: .regularExpression) != nil
    }

    private static func literal(_ raw: String, limit: Int = 180) -> String? {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.hasPrefix("«") && title.hasSuffix("»") || title.hasPrefix("\"") && title.hasSuffix("\"") {
            title = String(title.dropFirst().dropLast())
        }
        guard (2...limit).contains(title.count), title == title.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.contains("«"), !title.contains("»"), !title.contains("\""),
              !title.hasPrefix("#"), !title.hasPrefix("/"), !title.contains(";"),
              title.range(of: #"(?i)\b(?:и|затем|потом)\s+(?:создай|добавь|заверши|закрой|удали|отправь|переименуй|запиши)\b"#, options: .regularExpression) == nil,
              title.range(of: #"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#, options: .regularExpression) == nil,
              !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              AgentMissionModelContract.remoteInput(title) == title else { return nil }
        return title
    }
    private static func captures(_ goal: String, _ pattern: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: goal, range: NSRange(goal.startIndex..., in: goal)) else { return nil }
        let fields = (1..<match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: goal).map { String(goal[$0]) }
        }
        return fields.count == match.numberOfRanges - 1 ? fields : nil
    }
    /// One explicitly named existing task; only the owner-provided title
    /// may be echoed. Two-field edits require quoted literal names, never
    /// fuzzy discovery or inferred identifiers.
    package static func completionTitle(_ goal: String) -> String? {
        let pattern = #"(?i)^\s*(?:заверши|закрой|отметь выполненной)\s+задачу\s+([^\n]{2,180})$"#
        guard let fields = captures(goal, pattern), fields.count == 1 else { return nil }
        return literal(fields[0])
    }
    package static func priorityIntent(_ goal: String) -> ExistingIntent? {
        let pattern = #"(?i)^\s*(?:установи|поменяй|измени)\s+приоритет\s+задачи\s+"# + quoted + #"\s*(?::|на)\s*(низкий|обычный|высокий)$"#
        guard let fields = captures(goal, pattern), fields.count == 2,
              let title = literal(fields[0]), AgentTaskPriority(literal: fields[1]) != nil else { return nil }
        return .init(tool: "set_task_priority", title: title, value: fields[1])
    }
    package static func deadlineIntent(_ goal: String) -> ExistingIntent? {
        let pattern = #"(?i)^\s*(?:установи|поменяй|измени)\s+срок\s+задачи\s+"# + quoted + #"\s*(?::|на)\s*([0-9]{2}\.[0-9]{2}\.[0-9]{4} [0-9]{2}:[0-9]{2})(?: МСК)?$"#
        guard let fields = captures(goal, pattern), fields.count == 2,
              let title = literal(fields[0]), AgentTaskDeadline(literal: fields[1]) != nil else { return nil }
        return .init(tool: "set_task_deadline", title: title, value: fields[1])
    }
    package static func existingIntent(_ goal: String) -> ExistingIntent? {
        if let deadline = deadlineIntent(goal) { return deadline }
        if let priority = priorityIntent(goal) { return priority }
        if let title = completionTitle(goal) {
            return .init(tool: "complete_task", title: title, value: nil)
        }
        let rename = #"(?i)^\s*переименуй\s+задачу\s+"# + quoted + #"\s+в\s+"# + quoted + "$"
        if let fields = captures(goal, rename), fields.count == 2,
           let title = literal(fields[0]), let value = literal(fields[1]), title != value {
            return .init(tool: "rename_task", title: title, value: value)
        }
        let finishStep = #"(?i)^\s*(?:заверши|закрой|отметь выполненным)\s+шаг\s+"# + quoted + #"\s+в\s+проекте\s+"# + quoted + "$"
        let addStep = #"(?i)^\s*добавь\s+шаг\s+"# + quoted + #"\s+в\s+проект\s+"# + quoted + "$"
        for (tool, pattern) in [("complete_project_step", finishStep), ("add_project_step", addStep)] {
            if let fields = captures(goal, pattern), fields.count == 2,
               let value = literal(fields[0]), let title = literal(fields[1], limit: 80) {
                return .init(tool: tool, title: title, value: value)
            }
        }
        return nil
    }

    package static func goal(_ text: String) -> String? {
        guard let range = text.range(of: lead, options: .regularExpression) else { return nil }
        let goal = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard AgentMissionModelContract.remoteInput(goal) == goal,
              !matchesExisting(goal) || existingIntent(goal) != nil,
              goal.range(of: #"(?i)\b(?:gmail|todoist|календар\w*|почт\w*|памят\w*|файл\w*|личн\w*)\b"#, options: .regularExpression) == nil
        else { return nil }
        return goal
    }
}

package struct AgentImageChatCommand: Equatable, Sendable {
    package let prompt: String
    package let cloud: Bool
    private static let lead = #"(?i)^\s*(?:(?:/изображение|/image|создай\s+изображение|сгенерируй\s+изображение)(?:\s+(облако|cloudflare))?)(?:\b|$)[\s:,-]*"#
    package static func matches(_ text: String) -> Bool { text.range(of: lead, options: .regularExpression) != nil }
    package static func parse(_ text: String) -> Self? {
        guard let regex = try? NSRegularExpression(pattern: lead),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        let cloud = match.range(at: 1).location != NSNotFound
        let prompt = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, prompt.count <= 1000, prompt.utf8.count <= (cloud ? 2048 : 4000), !AgentMissionModelContract.suspect(prompt) else { return nil }
        return .init(prompt: prompt, cloud: cloud)
    }
}
