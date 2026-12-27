import Foundation

/// A bounded vertical geometry snapshot. Quantized to two points so minor
/// layout noise does not trigger redundant SwiftUI state changes. No chat
/// messages, provider data or user activity are retained here.
package struct ChatScrollSample: Equatable, Sendable {
    package let top: Int
    package let contentHeight: Int
    package let viewportHeight: Int
    package var distanceToBottom: Int { max(0, contentHeight - top - viewportHeight) }

    package init(top: Double, contentHeight: Double, viewportHeight: Double) {
        func quantize(_ value: Double) -> Int {
            guard value.isFinite else { return 0 }
            let bounded = min(1_000_000_000, max(-1_000_000_000, value))
            return Int((bounded / 2).rounded()) * 2
        }
        self.top = quantize(top)
        self.contentHeight = max(0, quantize(contentHeight))
        self.viewportHeight = max(0, quantize(viewportHeight))
    }
}

package struct ChatScrollIdentity: Equatable, Sendable {
    package let conversation: UUID
    package let lastTurn: UUID?
    package init(conversation: UUID, lastTurn: UUID?) {
        self.conversation = conversation; self.lastTurn = lastTurn
    }
}

/// Pure independent follow policy for the main scroll view and each pair
/// pane. Geometry growth is not evidence that the owner scrolled away.
/// User phase and offset movement take precedence over streamed content.
package struct ChatScrollFollowPolicy: Equatable, Sendable {
    package enum Decision: Equatable, Sendable {
        case none
        case followBottom
        case release
        case restoreOffset(Int)
    }

    package static let resumeThreshold = 64
    package static let leaveThreshold = 96
    package static let followDrift = 4

    package private(set) var followsLatest = true
    package private(set) var userIsScrolling = false
    private var identity: ChatScrollIdentity?
    private var sample: ChatScrollSample?
    private var gestureOrigin: Int?

    package init() {}
    package var mayFollow: Bool { followsLatest && !userIsScrolling }
    package var showJumpButton: Bool { !followsLatest }

    /// Reattaching the same conversation (e.g. switching compact pair panes)
    /// preserves an independent paused offset. A different turn/conversation
    /// starts at the latest answer by deliberate user navigation.
    package mutating func attach(_ next: ChatScrollIdentity) -> Decision {
        if identity != next { return newIdentity(next) }
        userIsScrolling = false; gestureOrigin = nil
        if followsLatest { return .followBottom }
        if let sample { return .restoreOffset(max(0, sample.top)) }
        return .release
    }

    package mutating func newIdentity(_ next: ChatScrollIdentity) -> Decision {
        guard identity != next else { return .none }
        identity = next
        followsLatest = true
        userIsScrolling = false
        gestureOrigin = nil
        sample = nil
        return .followBottom
    }

    /// Immediately release a pinned edge, even during the tracking phase,
    /// so programmatic scrolling never fights mouse/trackpad interaction.
    package mutating func beginUserScroll(_ next: ChatScrollSample) -> Decision {
        if !userIsScrolling {
            userIsScrolling = true
            gestureOrigin = sample?.top ?? next.top
        }
        _ = observe(next, positionedByUser: true)
        return .release
    }

    package mutating func endUserScroll(_ next: ChatScrollSample, positionedByUser: Bool = false) -> Decision {
        guard userIsScrolling else { return observe(next, positionedByUser: positionedByUser) }
        _ = observe(next, positionedByUser: true)
        userIsScrolling = false
        gestureOrigin = nil
        return followsLatest && next.distanceToBottom > Self.followDrift ? .followBottom : .none
    }

    package mutating func observe(_ next: ChatScrollSample, positionedByUser: Bool) -> Decision {
        let prior = sample
        sample = next
        let distance = next.distanceToBottom
        if userIsScrolling {
            let origin = gestureOrigin ?? next.top
            gestureOrigin = max(origin, next.top)
            // A sequence of small wheel/trackpad deltas may cross the
            // threshold even if no individual callback moves very far.
            if followsLatest, distance > Self.leaveThreshold,
               next.top < origin - Self.followDrift {
                followsLatest = false
                return .release
            }
            if !followsLatest, distance <= Self.resumeThreshold,
               next.top > (prior?.top ?? origin) {
                followsLatest = true
                // Do not move the scroll view while the owner is interacting.
            }
            return .none
        }

        guard let prior else {
            return mayFollow && distance > Self.followDrift ? .followBottom : .none
        }
        let stableViewport = abs(prior.viewportHeight - next.viewportHeight) <= 2
        let stableContent = abs(prior.contentHeight - next.contentHeight) <= 2
        // Some scroll mechanisms report user-positioned geometry without a
        // full gesture phase (keyboard, scroll bar, accessibility). Require
        // actual upward movement, not a changing reply height.
        if positionedByUser, followsLatest, stableViewport,
           next.top < prior.top, distance > Self.leaveThreshold {
            followsLatest = false
            return .release
        }
        if positionedByUser, !followsLatest, stableViewport, stableContent,
           next.top > prior.top, distance <= Self.resumeThreshold {
            followsLatest = true
            return .followBottom
        }
        // Streaming content/layout changes may briefly put a following
        // viewport further than the threshold. Only a user move can pause it.
        if mayFollow, distance > Self.followDrift,
           (!stableContent || !stableViewport) {
            return .followBottom
        }
        return .none
    }

    package mutating func jumpToLatest() -> Decision {
        followsLatest = true
        userIsScrolling = false
        gestureOrigin = nil
        return .followBottom
    }

    package mutating func suspend() {
        // If a pane vanishes mid-gesture, retain the reading position rather
        // than automatically jumping when that same pane is shown again.
        if userIsScrolling, let sample, sample.distanceToBottom > Self.leaveThreshold {
            followsLatest = false
        }
        userIsScrolling = false
        gestureOrigin = nil
    }
}
