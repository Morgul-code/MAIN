import Foundation
import Testing
@testable import MainCore

struct ChatScrollFollowPolicyTests {
    private func sample(_ top: Double, _ height: Double = 1000, viewport: Double = 300) -> ChatScrollSample {
        .init(top: top, contentHeight: height, viewportHeight: viewport)
    }
    private func identity() -> ChatScrollIdentity {
        .init(conversation: UUID(), lastTurn: UUID())
    }

    @Test func streamingLayoutGrowthFollowsWithoutTreatingContentGrowthAsOwnerScroll() {
        var policy = ChatScrollFollowPolicy()
        #expect(policy.attach(identity()) == .followBottom)
        #expect(policy.observe(sample(700), positionedByUser: false) == .none)
        #expect(policy.observe(sample(700, 1026), positionedByUser: true) == .followBottom)
        #expect(policy.mayFollow && !policy.showJumpButton)
        #expect(policy.observe(sample(726, 1026), positionedByUser: false) == .none)
        // A window resize changes the viewport, not owner intent.
        #expect(policy.observe(sample(726, 1026, viewport: 240), positionedByUser: false) == .followBottom)
        #expect(policy.mayFollow)
    }

    @Test func ownerGestureCancelsPendingFollowAndStreamingCannotResumeIt() {
        var policy = ChatScrollFollowPolicy()
        _ = policy.attach(identity())
        _ = policy.observe(sample(700), positionedByUser: false)
        #expect(policy.observe(sample(700, 1050), positionedByUser: false) == .followBottom)
        #expect(policy.beginUserScroll(sample(700, 1050)) == .release)
        #expect(!policy.mayFollow)
        #expect(policy.observe(sample(600, 1100), positionedByUser: true) == .release)
        #expect(policy.showJumpButton && !policy.followsLatest)
        #expect(policy.observe(sample(580, 1200), positionedByUser: true) == .none)
        #expect(policy.endUserScroll(sample(580, 1200)) == .none)
        for height in stride(from: 1250.0, through: 1800.0, by: 50) {
            #expect(policy.observe(sample(580, height), positionedByUser: true) == .none)
        }
        #expect(policy.showJumpButton && !policy.mayFollow)
        #expect(policy.jumpToLatest() == .followBottom)
        #expect(policy.mayFollow && !policy.showJumpButton)
    }

    @Test func returningNearBottomResumesOnlyAfterGestureAndCanPauseAgain() {
        var policy = ChatScrollFollowPolicy()
        _ = policy.attach(identity())
        _ = policy.observe(sample(700), positionedByUser: false)
        _ = policy.beginUserScroll(sample(700))
        _ = policy.observe(sample(400), positionedByUser: true)
        #expect(policy.showJumpButton)
        _ = policy.endUserScroll(sample(400))
        _ = policy.beginUserScroll(sample(400))
        #expect(policy.observe(sample(660), positionedByUser: true) == .none)
        #expect(policy.followsLatest && !policy.mayFollow)
        // Move away again in the very same gesture, not a new gesture.
        #expect(policy.observe(sample(540), positionedByUser: true) == .release)
        #expect(policy.endUserScroll(sample(540)) == .none)
        #expect(policy.showJumpButton)
        _ = policy.beginUserScroll(sample(540))
        _ = policy.observe(sample(680), positionedByUser: true)
        #expect(policy.endUserScroll(sample(680)) == .followBottom)
        #expect(policy.mayFollow && !policy.showJumpButton)
    }

    @Test func smallNearBottomMovementAndNoMovementDuringGrowthDoNotPause() {
        var policy = ChatScrollFollowPolicy()
        _ = policy.attach(identity())
        _ = policy.observe(sample(700), positionedByUser: false)
        _ = policy.beginUserScroll(sample(700))
        _ = policy.observe(sample(680), positionedByUser: true)
        #expect(policy.followsLatest && !policy.mayFollow)
        #expect(policy.endUserScroll(sample(680)) == .followBottom)
        _ = policy.beginUserScroll(sample(700))
        _ = policy.observe(sample(700, 1200), positionedByUser: true)
        #expect(policy.followsLatest)
        #expect(policy.endUserScroll(sample(700, 1200)) == .followBottom)
    }

    @Test func keyboardOrScrollbarMoveAwayPausesButWindowLayoutAndContentShrinkDoNotResume() {
        var policy = ChatScrollFollowPolicy()
        _ = policy.attach(identity())
        _ = policy.observe(sample(700), positionedByUser: false)
        // A user-positioned scroll without a gesture phase.
        #expect(policy.observe(sample(500), positionedByUser: true) == .release)
        #expect(policy.showJumpButton)
        // Window enlargement and shrinking content can reveal the end but
        // are not implicit permission to resume auto-following.
        #expect(policy.observe(sample(500, 1000, viewport: 500), positionedByUser: true) == .none)
        #expect(policy.observe(sample(400, 900, viewport: 500), positionedByUser: false) == .none)
        #expect(!policy.mayFollow && policy.showJumpButton)
        #expect(policy.observe(sample(350, 900, viewport: 500), positionedByUser: true) == .none)
        #expect(policy.observe(sample(400, 900, viewport: 500), positionedByUser: true) == .followBottom)
        #expect(policy.mayFollow)
    }

    @Test func mainAndPairScopesRemainIndependentAndSamePaneReattachesPausedOffset() {
        let room = identity(), a = identity(), b = identity()
        var main = ChatScrollFollowPolicy(), left = ChatScrollFollowPolicy(), right = ChatScrollFollowPolicy()
        _ = main.attach(room); _ = left.attach(a); _ = right.attach(b)
        for scope in [sample(700)] {
            _ = main.observe(scope, positionedByUser: false)
            _ = left.observe(scope, positionedByUser: false)
            _ = right.observe(scope, positionedByUser: false)
        }
        _ = left.beginUserScroll(sample(700))
        _ = left.observe(sample(350), positionedByUser: true)
        left.suspend()
        #expect(left.attach(a) == .restoreOffset(350))
        #expect(!left.mayFollow && left.showJumpButton)
        #expect(main.mayFollow && right.mayFollow)
        #expect(left.observe(sample(350, 1400), positionedByUser: false) == .none)
        #expect(left.newIdentity(a) == .none)
        let newTurn = ChatScrollIdentity(conversation: a.conversation, lastTurn: UUID())
        #expect(left.newIdentity(newTurn) == .followBottom)
        #expect(left.mayFollow && !left.showJumpButton)
        _ = left.observe(sample(700), positionedByUser: false)
        _ = left.observe(sample(300), positionedByUser: true)
        #expect(left.attach(identity()) == .followBottom)
        #expect(left.mayFollow && right.mayFollow)
    }

    @Test func phaseEndBeforeGeometryCallbackStillHonoursNativeUserPosition() {
        var policy = ChatScrollFollowPolicy()
        _ = policy.attach(identity())
        _ = policy.observe(sample(700), positionedByUser: false)
        // A keyboard/scrollbar movement can deliver an idle/animation-phase
        // geometry before the normal geometry callback.
        #expect(policy.endUserScroll(sample(450, 980), positionedByUser: true) == .release)
        #expect(policy.showJumpButton)
        #expect(policy.observe(sample(450, 1500), positionedByUser: true) == .none)
    }

    @Test func initialPhaseCanDetectOwnerAlreadyMovingAwayAndGeometryIsBounded() {
        var policy = ChatScrollFollowPolicy()
        _ = policy.attach(identity())
        _ = policy.observe(sample(700), positionedByUser: false)
        #expect(policy.beginUserScroll(sample(500)) == .release)
        #expect(policy.showJumpButton)
        #expect(policy.endUserScroll(sample(500)) == .none)
        let invalid = ChatScrollSample(top: .nan, contentHeight: .infinity, viewportHeight: -.infinity)
        #expect(invalid.top == 0 && invalid.distanceToBottom == 0)
        let extreme = ChatScrollSample(top: -1e20, contentHeight: 1e20, viewportHeight: 0)
        #expect(extreme.distanceToBottom == 2_000_000_000)
    }
}
