import Foundation
import MainCore
import Testing
@testable import MainApp

@MainActor struct ChatScrollStateTests {
    @Test func nativeAdapterKeepsIndependentObservablePauseAndResume() {
        let a = ChatScrollState(), b = ChatScrollState()
        let idA = ChatScrollIdentity(conversation: UUID(), lastTurn: UUID())
        let idB = ChatScrollIdentity(conversation: UUID(), lastTurn: UUID())
        #expect(a.attach(idA) == .followBottom && b.attach(idB) == .followBottom)
        let bottom = ChatScrollSample(top: 700, contentHeight: 1000, viewportHeight: 300)
        let up = ChatScrollSample(top: 350, contentHeight: 1000, viewportHeight: 300)
        _ = a.observe(bottom, positionedByUser: false)
        _ = b.observe(bottom, positionedByUser: false)
        _ = a.begin(bottom)
        _ = a.observe(up, positionedByUser: true)
        a.suspend()
        #expect(a.showJumpButton && !a.mayFollow && !b.showJumpButton && b.mayFollow)
        #expect(a.attach(idA) == .restoreOffset(350))
        #expect(a.jump() == .followBottom && !a.showJumpButton && a.mayFollow)
    }
}
