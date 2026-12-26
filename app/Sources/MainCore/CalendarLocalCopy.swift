import Foundation
import MainDomain

package struct CalendarCopyReport: Equatable, Sendable {
    package var saved = 0
    package var duplicates = 0
    package var conflicts = 0
    package var unsupported = 0

    package init() {}
}

extension CalendarReadRow {
    package var copySource: String? { fingerprint.map { "Календарь macOS · " + $0 } }

    package func localDraft(now: Date) throws -> Draft {
        guard let minutes = copyMinutes(now: now), let copySource else { throw DomainError.invalid }
        let clean = title.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
        let name = String(clean.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(180))
        var draft = Draft(name.isEmpty ? "Без названия" : name, kind: .task)
        draft.category = .routine
        draft.sensitivity = .device
        draft.localContext = false
        draft.source = copySource
        draft.observed = now
        draft.booking = Booking(minutes, start: start, type: .fixed)
        try draft.validate()
        return draft
    }
}
