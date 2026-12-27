import Foundation
import Testing
@testable import MainCore

struct ForegroundObservationScheduleTests {
    @Test func disabledExplicitStartAndQuietCoalescence() throws {
        var schedule = ForegroundObservationSchedule()
        #expect(schedule.health == .disabled && schedule.nextDue == nil)
        let check1 = schedule.begin(at: 100)
        #expect(check1 == nil)
        schedule.changed(at: 100)
        #expect(schedule.nextDue == nil)
        schedule.start(at: 100)
        #expect(schedule.nextDue == 115)
        schedule.changed(at: 110)
        #expect(schedule.nextDue == 125)
        schedule.changed(at: 123)
        #expect(schedule.nextDue == 138)
        schedule.changed(at: 145)
        #expect(schedule.nextDue == 160)
        schedule.changed(at: 159)
        #expect(schedule.nextDue == 160) // hard coalescence deadline
        let check2 = schedule.begin(at: 159.9)
        #expect(check2 == nil)
        let candidate3 = schedule.begin(at: 160)
        let ticket = try #require(candidate3)
        #expect(schedule.health == .running && schedule.nextDue == nil)
        let check4 = schedule.begin(at: 161)
        #expect(check4 == nil)
        schedule.changed(at: 161)
        let check5 = schedule.finish(ticket, at: 162, success: true)
        #expect(check5)
        #expect(schedule.nextDue == 190) // minimum spacing
        #expect(schedule.lastSuccessful == 162)
    }

    @Test func periodicBudgetCeilingAndExplicitNewSession() throws {
        var schedule = ForegroundObservationSchedule()
        schedule.start(at: 0)
        var time: TimeInterval = 15
        for index in 1...ForegroundObservationSchedule.attemptLimit {
            let candidate6 = schedule.begin(at: time)
            let ticket = try #require(candidate6)
            #expect(schedule.attempts == index)
            let check7 = schedule.finish(ticket, at: time, success: true)
            #expect(check7)
            if index < ForegroundObservationSchedule.attemptLimit {
                #expect(schedule.nextDue == time + ForegroundObservationSchedule.periodic)
                time += ForegroundObservationSchedule.periodic
            }
        }
        #expect(schedule.health == .exhausted && schedule.remaining == 0 && schedule.nextDue == nil)
        let check8 = schedule.begin(at: time + 1000)
        #expect(check8 == nil)
        schedule.start(at: time + 1000)
        #expect(schedule.enabled && schedule.attempts == 0)
    }

    @Test func failureStopsNoRetryAndCancelRejectsLateCompletion() throws {
        var schedule = ForegroundObservationSchedule()
        schedule.start(at: 10)
        let candidate9 = schedule.begin(at: 25)
        let earlier = try #require(candidate9)
        schedule.stop()
        let check10 = schedule.finish(earlier, at: 26, success: true)
        #expect(!check10)
        #expect(schedule.health == .disabled && schedule.nextDue == nil)
        schedule.start(at: 27)
        let candidate11 = schedule.begin(at: 42)
        let current = try #require(candidate11)
        let check12 = schedule.finish(earlier, at: 42, success: true)
        #expect(!check12)
        let check13 = schedule.finish(current, at: 43, success: false)
        #expect(check13)
        #expect(schedule.health == .failed && schedule.nextDue == nil)
        let check14 = schedule.begin(at: 10_000)
        #expect(check14 == nil)
    }

    @Test func invalidOrRegressedMonotonicClockFailsClosed() {
        var schedule = ForegroundObservationSchedule()
        schedule.start(at: .nan)
        #expect(schedule.health == .disabled)
        schedule.start(at: 50)
        schedule.changed(at: 49)
        #expect(schedule.health == .disabled)
        schedule.start(at: 50)
        let check15 = schedule.begin(at: .infinity)
        #expect(check15 == nil)
        #expect(schedule.health == .disabled)
    }
}
