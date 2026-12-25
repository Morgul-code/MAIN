import Foundation
import Testing
@testable import MainCore

struct FocusSessionTests {
    @Test func countdownPauseResumeAndFinish() {
        let start = ContinuousClock().now
        var timer = FocusSession()
        let id = UUID()
        #expect(timer.snapshot(at: start).state == .idle)
        let transition1 = timer.start(minutes: 25, taskID: id, revision: 3, at: start)
        #expect(transition1)
        let transition2 = timer.start(minutes: 5, at: start)
        #expect(!transition2)
        let thirty = start.advanced(by: .seconds(30))
        #expect(timer.snapshot(at: thirty).seconds == 1470)
        let transition3 = timer.pause(at: thirty)
        #expect(transition3)
        let later = start.advanced(by: .seconds(150))
        #expect(timer.snapshot(at: later).seconds == 1470)
        #expect(timer.snapshot(at: later).state == .paused)
        let transition4 = timer.resume(at: later)
        #expect(transition4)
        let end = later.advanced(by: .seconds(1470))
        #expect(timer.snapshot(at: end).state == .finished)
        #expect(timer.snapshot(at: end).seconds == 0)
        #expect(timer.snapshot(at: end).taskID == id)
        #expect(timer.snapshot(at: end).taskRevision == 3)
        let transition5 = timer.resume(at: end)
        #expect(!transition5)
        let transition6 = timer.pause(at: end)
        #expect(!transition6)
        let transition7 = timer.start(minutes: 5, at: end)
        #expect(!transition7)
        timer.reset()
        #expect(timer.snapshot(at: end).state == .idle && timer.snapshot(at: end).taskID == nil)
    }

    @Test func boundsAndNoSilentOverwrite() {
        let start = ContinuousClock().now
        var timer = FocusSession()
        let transition8 = timer.start(minutes: 0, at: start)
        #expect(!transition8)
        let transition9 = timer.start(minutes: 181, at: start)
        #expect(!transition9)
        let transition10 = timer.start(minutes: 10, taskID: UUID(), at: start)
        #expect(!transition10)
        let transition11 = timer.start(minutes: 10, revision: 1, at: start)
        #expect(!transition11)
        let transition12 = timer.start(minutes: 10, taskID: UUID(), revision: -1, at: start)
        #expect(!transition12)
        let transition13 = timer.pause(at: start)
        #expect(!transition13)
        let transition14 = timer.start(minutes: 1, at: start)
        #expect(transition14)
        #expect(timer.snapshot(at: start.advanced(by: .milliseconds(500))).seconds == 60)
        #expect(timer.snapshot(at: start.advanced(by: .seconds(59))).label == "00:01")
        #expect(timer.snapshot(at: start.advanced(by: .seconds(120))).label == "00:00")
        #expect(timer.snapshot(at: start.advanced(by: .seconds(-10))).seconds == 60)
    }
}
