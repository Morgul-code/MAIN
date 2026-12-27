import Foundation

/// Deliberately tiny *manual* metadata interchange, not a phone or bank feed.
package enum ManualObservationSource: String, CaseIterable, Identifiable, Sendable {
    case mobile, finance
    package var id: String { rawValue }
    package var source: ObservationSource { self == .mobile ? .mobile : .finance }
    package var kinds: Set<ObservationKind> { self == .mobile ? [.deadline, .appointment] : [.deadline] }
}

package struct ManualObservationRow: Equatable, Hashable, Sendable {
    package let kind: ObservationKind
    package let observedAt: Date
    package let dueAt: Date?
    package let startsAt: Date?
    package let endsAt: Date?
}

/// The parsed preview contains only typed dates/kinds. No free text, amounts,
/// contacts, identifiers or underlying document may enter this contract.
/// The initializer is private; only the strict parser can populate a preview.
package struct ManualObservationImport: Equatable, Sendable {
    package let source: ManualObservationSource
    package let rows: [ManualObservationRow]
    private init(source: ManualObservationSource, rows: [ManualObservationRow]) {
        self.source = source; self.rows = rows
    }
    package static let maximumBytes = 8192
    package static let maximumRows = 32
    package static func parse(_ text: String, source: ManualObservationSource, now: Date = Date()) throws -> Self {
        guard ObservationEvent.validDate(now), text.utf8.count <= maximumBytes,
              text.utf8.allSatisfy({ $0 == 10 || $0 == 13 || (32...126).contains($0) }) else {
            throw ObservationIssue.invalid
        }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        guard lines.first == "MAIN-METADATA-v1", (2...maximumRows + 1).contains(lines.count) else {
            throw ObservationIssue.invalid
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        func date(_ field: String) throws -> Date {
            guard field.utf8.count == 20,
                  let value = formatter.date(from: field),
                  formatter.string(from: value) == field,
                  ObservationEvent.validDate(value) else { throw ObservationIssue.invalid }
            return value
        }
        var rows: [ManualObservationRow] = []
        for line in lines.dropFirst() {
            let fields = line.components(separatedBy: " ")
            guard (3...4).contains(fields.count),
                  let kind = ObservationKind(rawValue: fields[0]), source.kinds.contains(kind) else {
                throw ObservationIssue.invalid
            }
            let observed = try date(fields[1])
            guard observed <= now, now.timeIntervalSince(observed) <= 30 * 86_400 else { throw ObservationIssue.invalid }
            let item: ManualObservationRow
            if kind == .deadline, fields.count == 3 {
                let due = try date(fields[2])
                guard abs(due.timeIntervalSince(observed)) <= 365 * 86_400 else { throw ObservationIssue.invalid }
                item = .init(kind: kind, observedAt: observed, dueAt: due, startsAt: nil, endsAt: nil)
            } else if kind == .appointment, fields.count == 4 {
                let start = try date(fields[2]), end = try date(fields[3])
                guard start < end, end.timeIntervalSince(start) <= 7 * 86_400,
                      abs(start.timeIntervalSince(observed)) <= 365 * 86_400 else { throw ObservationIssue.invalid }
                item = .init(kind: kind, observedAt: observed, dueAt: nil, startsAt: start, endsAt: end)
            } else { throw ObservationIssue.invalid }
            guard !rows.contains(item) else { continue }
            rows.append(item)
        }
        return .init(source: source, rows: rows)
    }
}

package struct ManualObservationPage: Sendable {
    package let source: ManualObservationSource
    package let grant: ObservationGrant?
    package let entries: [ObservationJournalEntry]
    package let profile: UUID
    package let generation: Int
    package var pending: [ObservationJournalEntry] { entries.filter { !$0.acknowledged } }
}
