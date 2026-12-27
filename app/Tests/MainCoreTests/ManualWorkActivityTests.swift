import Foundation
import Testing
@testable import MainCore

struct ManualWorkActivityTests {
    @Test func explicitManualSwitchAggregatesWholeMinutesWithoutSequence() throws {
        var activity = ManualWorkActivity()
        #expect(activity.state == .idle && activity.digest == nil)
        activity.select(.study, at: 5)
        #expect(activity.state == .idle)
        activity.begin(at: 10, category: .development)
        activity.select(.study, at: 75) // 65 seconds development
        activity.select(.development, at: 135) // 60 seconds study
        activity.select(.development, at: 145) // same selected category
        activity.finish(at: 195) // development totals 125 s
        let digest = try #require(activity.digest)
        #expect(activity.state == .finished && digest.valid && digest.totalMinutes == 3)
        #expect(digest.buckets == [.init(category: .development, minutes: 2), .init(category: .study, minutes: 1)])
        let json = String(decoding: try JSONEncoder().encode(digest), as: UTF8.self)
        #expect(!json.contains("session") && !json.contains("seconds") && !json.contains("bundle"))
    }

    @Test func capAndPartialMinutesNoFakeActivity() {
        var activity = ManualWorkActivity()
        activity.begin(at: 0, category: .reading)
        #expect(activity.remaining(at: 60) == 1740)
        activity.select(.other, at: 1900)
        #expect(activity.state == .finished && activity.digest?.totalMinutes == 30)
        #expect(activity.digest?.buckets == [.init(category: .reading, minutes: 30)])
        activity.begin(at: 2000, category: .planning)
        activity.finish(at: 2059)
        #expect(activity.state == .finished && activity.digest == nil)
    }

    @Test func fifteenMinuteCapCannotBeExtendedByAnotherStartOrDuplicateCategory() {
        var activity = ManualWorkActivity()
        activity.begin(at: 100, category: .development, length: .fifteen)
        activity.select(.development, at: 160)
        activity.begin(at: 170, category: .reading, length: .thirty)
        #expect(activity.category == .development && activity.remaining(at: 160) == 840)
        activity.select(.study, at: 700)
        activity.finish(at: 10_000)
        #expect(activity.state == .finished && activity.digest?.totalMinutes == 15)
        #expect(activity.digest?.buckets == [.init(category: .development, minutes: 10), .init(category: .study, minutes: 5)])
        activity.select(.other, at: 10_001)
        #expect(activity.digest?.totalMinutes == 15)
        activity.discard()
        #expect(activity.digest == nil)
        activity.begin(at: 20_000, category: .reading)
        #expect(activity.remaining(at: 20_000) == 1800)
    }

    @Test func discardedOrInvalidSessionCannotBeSaved() {
        var activity = ManualWorkActivity()
        activity.begin(at: 100, category: .study)
        activity.select(.reading, at: 170)
        activity.discard()
        #expect(activity.state == .idle && activity.digest == nil)
        activity.begin(at: 200, category: .development)
        activity.finish(at: 199)
        #expect(activity.state == .idle && activity.digest == nil)
        activity.begin(at: 300, category: .development)
        activity.finish(at: 400)
        #expect(activity.digest != nil)
        activity.discard()
        #expect(activity.digest == nil)
    }

    @Test func journalValidatesDigestAndLegacyEventDecodesWithoutField() throws {
        #expect(WorkActivityDigest(buckets: [.init(category: .reading, minutes: 31)]) == nil)
        #expect(WorkActivityDigest(buckets: [.init(category: .reading, minutes: 20), .init(category: .study, minutes: 20)]) == nil)
        #expect(WorkActivityDigest(buckets: [.init(category: .study, minutes: 1), .init(category: .study, minutes: 2)]) == nil)
        let digest = try #require(WorkActivityDigest(buckets: [.init(category: .study, minutes: 2)]))
        let scope = ObservationScope(source: .macActivity, id: UUID())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let valid = ObservationEvent(id: UUID(), scope: scope, subject: UUID(), kind: .activity,
                                     observedAt: now, activityDigest: digest)
        #expect(valid.valid)
        let invalid = ObservationEvent(id: UUID(), scope: scope, subject: UUID(), kind: .activity, observedAt: now)
        #expect(!invalid.valid)
        let other = ObservationEvent(id: UUID(), scope: .init(source: .calendar, id: UUID()), subject: UUID(),
                                     kind: .activity, observedAt: now, activityDigest: digest)
        #expect(!other.valid)
        let legacy = ObservationEvent(id: UUID(), scope: .init(source: .todoist, id: UUID()), subject: UUID(),
                                      kind: .taskChanged, observedAt: now)
        let encoded = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(ObservationEvent.self, from: encoded)
        #expect(decoded == legacy && decoded.activityDigest == nil && decoded.valid)
    }
}
