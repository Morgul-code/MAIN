import Foundation
import MainDomain

package enum ProjectStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case active = "В работе"
    case paused = "На паузе"
    case completed = "Завершён"
    package var id: String { rawValue }
}

package struct ProjectStep: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package var title: String
    package var done: Bool
    package let created: Date
}

package struct ProjectDecision: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package var title, detail: String
    package let created: Date
}

package struct ProjectTextCopy: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package let name, text: String
    package let imported: Date
    package static let maxBytes = 65_536

    package static func acceptsName(_ value: String) -> Bool {
        guard ProjectBoard.singleLine(value, limit: 150), !value.hasPrefix("."),
              !value.contains("/"), !value.contains("\\"), value != ".", value != ".." else { return false }
        let name = value.lowercased()
        let ext = (name as NSString).pathExtension
        let formats: Set<String> = ["txt", "md", "markdown", "json", "yaml", "yml", "swift", "js", "ts", "tsx",
                                    "jsx", "css", "html", "py", "go", "java", "kt", "rs", "sql", "graphql",
                                    "csv", "toml", "xml", "sh", "c", "h", "cpp", "hpp"]
        let blocked = ["credential", "secret", "password", "private_key", "private-key", "access-token", "refresh-token", "id_token", "apikey"]
        return formats.contains(ext) && !blocked.contains(where: name.contains)
    }

    package static func acceptsText(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= maxBytes &&
        ProjectBoard.safeText(value) && !Attachment.suspect(value)
    }

    package init(name: String, text: String, now: Date = Date()) throws {
        guard Self.acceptsName(name), Self.acceptsText(text), ProjectBoard.validDate(now) else { throw DomainError.invalid }
        id = UUID(); self.name = name; self.text = text; imported = now
    }

    func validate(fileContents: Bool = true) throws {
        guard Self.acceptsName(name), !text.isEmpty, text.utf8.count <= Self.maxBytes, ProjectBoard.validDate(imported),
              !fileContents || Self.acceptsText(text) else { throw DomainError.invalid }
    }
}

package struct ProjectItem: Identifiable, Codable, Equatable, Sendable {
    package let id: UUID
    package private(set) var revision: Int
    package private(set) var title, goal: String
    package private(set) var status: ProjectStatus
    package let created: Date
    package private(set) var updated: Date
    package private(set) var steps: [ProjectStep]
    package private(set) var decisions: [ProjectDecision]
    package private(set) var files: [ProjectTextCopy]
    /// Stable references only. No copies of original records/chat messages,
    /// permission flags, provider credentials or model context.
    package private(set) var recordIDs: [UUID]
    package private(set) var chatIDs: [UUID]

    fileprivate init(title: String, goal: String, now: Date) {
        id = UUID(); revision = 1; self.title = title; self.goal = goal; status = .active
        created = now; updated = now; steps = []; decisions = []; files = []; recordIDs = []; chatIDs = []
    }

    fileprivate func validate(fileContents: Bool = true) throws {
        guard revision > 0, revision < Int.max,
              ProjectBoard.singleLine(title, limit: 80), ProjectBoard.paragraph(goal, limit: 1500, optional: true),
              ProjectBoard.validDate(created), ProjectBoard.validDate(updated), created <= updated,
              steps.count <= 100, decisions.count <= 40, files.count <= 12, recordIDs.count <= 100, chatIDs.count <= 40,
              ProjectBoard.unique(steps.map(\.id)), ProjectBoard.unique(decisions.map(\.id)),
              ProjectBoard.unique(files.map(\.id)), ProjectBoard.unique(recordIDs), ProjectBoard.unique(chatIDs)
        else { throw DomainError.invalid }
        guard steps.allSatisfy({ ProjectBoard.singleLine($0.title, limit: 180) && ProjectBoard.validDate($0.created) }),
              decisions.allSatisfy({ ProjectBoard.singleLine($0.title, limit: 120) && ProjectBoard.paragraph($0.detail, limit: 4000) && ProjectBoard.validDate($0.created) }),
              Set(files.map { $0.name.lowercased() }).count == files.count else { throw DomainError.invalid }
        for file in files { try file.validate(fileContents: fileContents) }
    }

    fileprivate mutating func apply(_ edit: ProjectEdit, allowedRecords: Set<UUID>, allowedChats: Set<UUID>, now: Date) throws {
        guard ProjectBoard.validDate(now), now >= created, revision < Int.max - 1 else { throw DomainError.invalid }
        switch edit {
        case .details(let name, let purpose):
            title = ProjectBoard.clean(name); goal = ProjectBoard.clean(purpose)
        case .status(let next): status = next
        case .addStep(let title):
            let title = ProjectBoard.clean(title)
            guard steps.count < 100 else { throw DomainError.limit }
            guard !steps.contains(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }) else { throw DomainError.duplicate }
            steps.append(.init(id: UUID(), title: title, done: false, created: now))
        case .editStep(let id, let title):
            guard let index = steps.firstIndex(where: { $0.id == id }) else { throw DomainError.missing }
            let title = ProjectBoard.clean(title)
            guard !steps.contains(where: { $0.id != id && $0.title.caseInsensitiveCompare(title) == .orderedSame }) else { throw DomainError.duplicate }
            steps[index].title = title
        case .stepDone(let id, let done):
            guard let index = steps.firstIndex(where: { $0.id == id }) else { throw DomainError.missing }
            steps[index].done = done
        case .removeStep(let id):
            guard steps.contains(where: { $0.id == id }) else { throw DomainError.missing }
            steps.removeAll { $0.id == id }
        case .addDecision(let title, let detail):
            guard decisions.count < 40 else { throw DomainError.limit }
            decisions.insert(.init(id: UUID(), title: ProjectBoard.clean(title), detail: ProjectBoard.clean(detail), created: now), at: 0)
        case .editDecision(let id, let title, let detail):
            guard let index = decisions.firstIndex(where: { $0.id == id }) else { throw DomainError.missing }
            decisions[index].title = ProjectBoard.clean(title); decisions[index].detail = ProjectBoard.clean(detail)
        case .removeDecision(let id):
            guard decisions.contains(where: { $0.id == id }) else { throw DomainError.missing }
            decisions.removeAll { $0.id == id }
        case .addFile(let file):
            guard files.count < 12 else { throw DomainError.limit }
            guard !files.contains(where: { $0.id == file.id || $0.name.caseInsensitiveCompare(file.name) == .orderedSame }) else { throw DomainError.duplicate }
            try file.validate(); files.append(file)
        case .removeFile(let id):
            guard files.contains(where: { $0.id == id }) else { throw DomainError.missing }
            files.removeAll { $0.id == id }
        case .linkRecord(let id):
            guard allowedRecords.contains(id) else { throw DomainError.forbidden }
            guard !recordIDs.contains(id) else { throw DomainError.duplicate }
            guard recordIDs.count < 100 else { throw DomainError.limit }
            recordIDs.append(id)
        case .unlinkRecord(let id):
            guard recordIDs.contains(id) else { throw DomainError.missing }
            recordIDs.removeAll { $0 == id }
        case .linkChat(let id):
            guard allowedChats.contains(id) else { throw DomainError.forbidden }
            guard !chatIDs.contains(id) else { throw DomainError.duplicate }
            guard chatIDs.count < 40 else { throw DomainError.limit }
            chatIDs.append(id)
        case .unlinkChat(let id):
            guard chatIDs.contains(id) else { throw DomainError.missing }
            chatIDs.removeAll { $0 == id }
        }
        revision += 1
        updated = max(updated, now)
        // Existing file values are immutable; new files were already checked.
        try validate(fileContents: false)
    }

    /// Count only linked currently visible, confirmed tasks; missing and
    /// unauthorized records stay unknown, never falsely marked done.
    package func progress(visible: [Record]) -> ProjectProgress {
        let linked = Set(recordIDs)
        let authorized = visible.filter { linked.contains($0.id) && !$0.deleted && $0.current != nil }
        let counts = Dictionary(grouping: authorized, by: \.id)
        let unique = counts.values.compactMap { $0.count == 1 ? $0.first?.current : nil }
        let tasks = unique.filter(\.isTask)
        let knownIDs = Set(counts.filter { $0.value.count == 1 }.keys)
        return .init(done: steps.filter(\.done).count + tasks.filter(\.done).count,
                     total: steps.count + tasks.count,
                     unavailableLinks: linked.subtracting(knownIDs).count)
    }
}

package struct ProjectProgress: Equatable, Sendable {
    package let done, total, unavailableLinks: Int
    package var fraction: Double? { total == 0 ? nil : Double(done) / Double(total) }
}

package enum ProjectEdit: Sendable {
    case details(String, String), status(ProjectStatus)
    case addStep(String), editStep(UUID, String), stepDone(UUID, Bool), removeStep(UUID)
    case addDecision(String, String), editDecision(UUID, String, String), removeDecision(UUID)
    case addFile(ProjectTextCopy), removeFile(UUID)
    case linkRecord(UUID), unlinkRecord(UUID), linkChat(UUID), unlinkChat(UUID)
}

/// Local-project metadata within the encrypted Workspace replica.
/// Mutations validate the entire candidate and only then replace state.
package struct ProjectBoard: Codable, Equatable, Sendable {
    package private(set) var projects: [ProjectItem] = []
    package static let maxEncodedBytes = 1_000_000

    package init() {}

    static func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    static func validDate(_ date: Date) -> Bool { (0...7258118400).contains(date.timeIntervalSince1970) }
    static func unique(_ ids: [UUID]) -> Bool { Set(ids).count == ids.count }
    static func safeText(_ text: String) -> Bool {
        !text.unicodeScalars.contains {
            (CharacterSet.controlCharacters.contains($0) && ![9,10,13].contains($0.value)) ||
            (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value)
        }
    }
    static func singleLine(_ text: String, limit: Int) -> Bool {
        paragraph(text, limit: limit) && !text.contains(where: \.isNewline) && !text.contains("\t")
    }
    static func paragraph(_ text: String, limit: Int, optional: Bool = false) -> Bool {
        (optional || !clean(text).isEmpty) && text.count <= limit && text.utf8.count <= limit * 8 && safeText(text)
    }

    func validate(fileContents: Bool = true) throws {
        guard projects.count <= 16, Self.unique(projects.map(\.id)) else { throw DomainError.invalid }
        guard Set(projects.map { $0.title.lowercased() }).count == projects.count else { throw DomainError.duplicate }
        for item in projects { try item.validate(fileContents: fileContents) }
        guard try Codec.encode(self).count <= Self.maxEncodedBytes else { throw DomainError.limit }
    }

    package mutating func create(title: String, goal: String, now: Date = Date()) throws -> UUID {
        guard projects.count < 16 else { throw DomainError.limit }
        var copy = self
        let item = ProjectItem(title: Self.clean(title), goal: Self.clean(goal), now: now)
        copy.projects.insert(item, at: 0)
        try copy.validate(fileContents: false)
        self = copy
        return item.id
    }

    package mutating func change(_ id: UUID, revision: Int, edit: ProjectEdit,
                                 allowedRecords: Set<UUID> = [], allowedChats: Set<UUID> = [], now: Date = Date()) throws {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { throw DomainError.missing }
        guard projects[index].revision == revision else { throw DomainError.conflict }
        var copy = self
        try copy.projects[index].apply(edit, allowedRecords: allowedRecords, allowedChats: allowedChats, now: now)
        try copy.validate(fileContents: false)
        self = copy
    }

    package mutating func remove(_ id: UUID, revision: Int) throws {
        guard let item = projects.first(where: { $0.id == id }) else { throw DomainError.missing }
        guard item.revision == revision else { throw DomainError.conflict }
        projects.removeAll { $0.id == id }
    }
}
