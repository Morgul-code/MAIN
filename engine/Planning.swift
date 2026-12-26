import Foundation

package enum BlockType: String, Codable, CaseIterable, Sendable {
    case flexible = "Гибкий", fixed = "Обязательный", rest = "Отдых"
}

package struct Booking: Codable, Equatable, Sendable {
    package var minutes: Int
    package var start: Date?
    package var type: BlockType
    package var travel = 0
    // Nil keeps the legacy symmetric travel contract and encoding.
    package var returnTravel: Int?
    package var travelBack: Int { returnTravel ?? travel }
    package var travelDescription: String {
        travelBack == travel ? "дорога \(travel) мин в каждую сторону" : "дорога туда \(travel) мин, обратно \(travelBack) мин"
    }
    package var reason = ""
    package var related: UUID?
    package var relatedRevision: Int?
    package var earliest: Date?
    // A hard prerequisite means actual completion, not a predicted finish time.
    package var after: UUID?
    package init(_ minutes: Int, start: Date? = nil, type: BlockType = .flexible) {
        self.minutes = minutes
        self.start = start
        self.type = type
    }
    package var end: Date? { start?.addingTimeInterval(Double(minutes) * 60) }
    package var fixed: Bool { type != .flexible }
    func validate() throws {
        guard (5...720).contains(minutes), (0...180).contains(travel), (0...180).contains(travelBack),
              !fixed || (start != nil && after == nil), (related == nil) == (relatedRevision == nil),
              relatedRevision.map({ $0 > 0 }) ?? true, reason.count <= 240, reason.utf8.count <= 960,
              [start, earliest].compactMap({ $0 }).allSatisfy({ (0...7258118400).contains($0.timeIntervalSince1970) })
        else { throw DomainError.invalid }
    }
}

package struct DayRules: Codable, Equatable, Sendable {
    package var from = 9 * 60
    package var until = 21 * 60
    package var buffer = 15
    package var focus: MemoryCategory = .education
    package var maximum = 3
    package init() {}
    func validate() throws {
        guard (0...1439).contains(from), (1...1440).contains(until), from + 30 <= until,
              (0...90).contains(buffer), (1...10).contains(maximum) else { throw DomainError.invalid }
    }
}

// The same interval checks run during preview, client approval and server commit.
package enum Schedule {
    package static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Moscow")!
        return c
    }
    package static func day(_ date: Date, plus: Int = 0) -> Date {
        let c = calendar
        return c.date(byAdding: .day, value: plus, to: c.startOfDay(for: date))!
    }
    package static func rules(_ records: [Record]) -> DayRules {
        records.compactMap { $0.current?.rules }.first ?? DayRules()
    }
    package static func minute(_ time: Date) -> Int {
        let c = calendar
        return c.component(.hour, from: time) * 60 + c.component(.minute, from: time)
    }
    package static func overlaps(_ one: Booking, _ two: Booking, gap: Int) -> Bool {
        guard let a = one.start, let b = two.start, let endA = one.end, let endB = two.end else { return false }
        let afterB = Double(two.travelBack + one.travel + gap) * 60
        let afterA = Double(one.travelBack + two.travel + gap) * 60
        return a < endB.addingTimeInterval(afterB) && b < endA.addingTimeInterval(afterA)
    }
    // Completing a lesson at its end does not remove the return trip or break.
    // A task finished before its planned start must not reserve a future slot.
    package static func returning(_ draft: Draft, now: Date, gap: Int) -> Booking? {
        guard draft.done, let block = draft.booking, let end = block.end, end <= now,
              now < end.addingTimeInterval(Double(block.travelBack + gap) * 60) else { return nil }
        return block
    }
    package static func fits(_ b: Booking, due: Date?, rules: DayRules) -> Bool {
        guard let start = b.start, let end = b.end else { return false }
        if let due, end > due { return false }
        if let earliest = b.earliest, start < earliest { return false }
        if b.fixed { return true }
        let midnight = day(start)
        return start >= midnight.addingTimeInterval(Double(rules.from + b.travel) * 60) &&
            end <= midnight.addingTimeInterval(Double(rules.until - b.travelBack) * 60)
    }

    package static func validate(_ op: Mutation, records: [Record], now: Date) throws {
        let prior = records.first { $0.id == op.target }?.current
        let others = records.filter { $0.id != op.target }
        try op.data?.validate()
        if op.data?.rules != nil || prior?.rules != nil {
            let rules = op.data?.rules ?? DayRules()
            guard !others.contains(where: { $0.current?.rules != nil }) else { throw DomainError.duplicate }
            var busy = others.compactMap { $0.current.flatMap { returning($0, now: now, gap: rules.buffer) } }
            var counts: [Date: Int] = [:]
            for other in others {
                guard let d = other.current, !d.done, let b = d.booking, let end = b.end, end > now else { continue }
                guard fits(b, due: d.due, rules: rules),
                      !busy.contains(where: { overlaps(b, $0, gap: rules.buffer) }) else { throw DomainError.collision }
                if !b.fixed, let start = b.start {
                    counts[day(start), default: 0] += 1
                    if counts[day(start), default: 0] > rules.maximum { throw DomainError.outside }
                }
                busy.append(b)
            }
        }
        guard let draft = op.data else { return }
        if draft.isTask {
            for other in others where other.current?.booking?.after == op.target {
                guard let next = other.current, next.sensitivity == draft.sensitivity,
                      draft.done || (!next.done && next.booking?.start == nil) else { throw DomainError.dependency }
            }
        }
        if let id = draft.booking?.after {
            guard let before = others.first(where: { $0.id == id })?.current, before.isTask,
                  before.sensitivity == draft.sensitivity, before.done || (!draft.done && draft.booking?.start == nil)
            else { throw DomainError.dependency }
            var visited: Set<UUID> = [op.target]
            var cursor: UUID? = id
            while let next = cursor {
                guard visited.insert(next).inserted, let item = records.first(where: { $0.id == next })?.current
                else { throw DomainError.dependency }
                cursor = item.booking?.after
            }
        }
        if let old = prior?.booking, old.fixed {
            guard draft.booking?.start == old.start, draft.booking?.type == old.type,
                  draft.booking?.minutes == old.minutes, draft.booking?.travel == old.travel, draft.booking?.travelBack == old.travelBack else { throw DomainError.fixed }
        }
        if let prior, prior.booking?.related != draft.booking?.related { throw DomainError.forbidden }
        if (draft.kind.structured || prior?.kind == .goal) && others.contains(where: {
            $0.current?.booking?.related == op.target && ($0.current?.sensitivity != draft.sensitivity ||
                $0.current?.category != draft.category || prior?.kind != draft.kind)
        }) { throw DomainError.forbidden }
        guard let b = draft.booking else { return }
        if b.fixed && draft.done && (b.end ?? .distantFuture) > now { throw DomainError.fixed }
        if let id = b.related {
            guard let parent = others.first(where: { $0.id == id }), let source = parent.current, (source.active || draft.done),
                  source.category == draft.category, source.sensitivity == draft.sensitivity,
                  draft.done || (source.review.map({ $0 > now }) ?? true),
                  [.course, .job, .workout, .goal].contains(source.kind), draft.audience == nil else { throw DomainError.forbidden }
            // A proposed time depends on the source as well as the task itself.
            // Recheck both at commit, including after a second device edits the source.
            if prior == nil || (!draft.done && b.start != nil) {
                guard parent.revision == b.relatedRevision else { throw DomainError.conflict }
                guard source.vacancy?.stage != .closed, source.vacancy?.stage != .offer,
                      draft.due == (source.course?.deadline ?? source.vacancy?.deadline) || source.training != nil || source.kind == .goal
                else { throw DomainError.invalid }
            } else if prior?.booking?.relatedRevision != b.relatedRevision {
                throw DomainError.forbidden
            }
            if !draft.done, let limit = source.course?.deadline ?? source.vacancy?.deadline,
               let end = b.end, end > limit { throw DomainError.outside }
        }
        guard !draft.done, let start = b.start else { return }
        if prior?.booking?.start != start && !b.fixed && start < now.addingTimeInterval(Double(b.travel * 60)) {
            throw DomainError.outside
        }
        let policy = rules(records)
        guard fits(b, due: draft.due, rules: policy) else { throw DomainError.outside }
        var flexible = 0
        for item in others {
            guard let d = item.current, let occupied = d.done ? returning(d, now: now, gap: policy.buffer) : d.booking
            else { continue }
            if !occupied.fixed && (occupied.end ?? .distantPast) > now && occupied.start.map({ day($0) == day(start) }) == true { flexible += 1 }
            if overlaps(b, occupied, gap: policy.buffer) { throw DomainError.collision }
        }
        if !b.fixed && flexible >= policy.maximum { throw DomainError.outside }
    }
}
