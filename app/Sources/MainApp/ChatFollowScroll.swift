import SwiftUI
import Observation
import MainCore

/// Only pause/resume visibility is observable; frequent geometry samples
/// remain in the private pure policy instead of redrawing the entire room.
@Observable @MainActor final class ChatScrollState {
    @ObservationIgnored private var policy = ChatScrollFollowPolicy()
    private(set) var showJumpButton = false
    var mayFollow: Bool { policy.mayFollow }

    private func update(_ body: (inout ChatScrollFollowPolicy) -> ChatScrollFollowPolicy.Decision) -> ChatScrollFollowPolicy.Decision {
        let decision = body(&policy)
        if showJumpButton != policy.showJumpButton { showJumpButton = policy.showJumpButton }
        return decision
    }

    func attach(_ identity: ChatScrollIdentity) -> ChatScrollFollowPolicy.Decision { update { $0.attach(identity) } }
    func changed(_ identity: ChatScrollIdentity) -> ChatScrollFollowPolicy.Decision { update { $0.newIdentity(identity) } }
    func observe(_ sample: ChatScrollSample, positionedByUser: Bool) -> ChatScrollFollowPolicy.Decision {
        update { $0.observe(sample, positionedByUser: positionedByUser) }
    }
    func begin(_ sample: ChatScrollSample) -> ChatScrollFollowPolicy.Decision { update { $0.beginUserScroll(sample) } }
    func end(_ sample: ChatScrollSample, positionedByUser: Bool) -> ChatScrollFollowPolicy.Decision {
        update { $0.endUserScroll(sample, positionedByUser: positionedByUser) }
    }
    func jump() -> ChatScrollFollowPolicy.Decision { update { $0.jumpToLatest() } }
    func suspend() {
        policy.suspend()
        if showJumpButton != policy.showJumpButton { showJumpButton = policy.showJumpButton }
    }
}

/// Native scroll phase/geometry support (deployment target macOS 26). No
/// drag gesture, mouse monitor, custom keyboard handling, or text-selection
/// interception. One pending follow task per visible pane, never per token.
struct ChatFollowScroll<History: View>: View {
    let scroll: ChatScrollState
    let conversationID: UUID
    let lastTurnID: UUID?
    let content: () -> History

    init(scroll: ChatScrollState, conversationID: UUID, lastTurnID: UUID?,
         @ViewBuilder content: @escaping () -> History) {
        self.scroll = scroll; self.conversationID = conversationID; self.lastTurnID = lastTurnID
        self.content = content
    }

    @State private var position = ScrollPosition()
    @State private var pendingTask: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var visible = false

    private var identity: ChatScrollIdentity { .init(conversation: conversationID, lastTurn: lastTurnID) }

    var body: some View {
        ScrollView {
            content().padding(.bottom, 14)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: ChatScrollSample.self, of: { geometry in
            Self.sample(geometry)
        }, action: { _, next in
            guard visible else { return }
            handle(scroll.observe(next, positionedByUser: position.isPositionedByUser))
        })
        .onScrollPhaseChange { _, phase, context in
            guard visible else { return }
            let sample = Self.sample(context.geometry)
            switch phase {
            case .tracking, .interacting, .decelerating:
                handle(scroll.begin(sample))
            case .idle, .animating:
                handle(scroll.end(sample, positionedByUser: position.isPositionedByUser))
            @unknown default:
                handle(scroll.begin(sample))
            }
        }
        .onAppear {
            visible = true
            handle(scroll.attach(identity), immediate: true)
        }
        .onChange(of: identity) { _, next in
            guard visible else { return }
            handle(scroll.changed(next), immediate: true)
        }
        .onDisappear {
            visible = false
            cancelPending()
            scroll.suspend()
        }
        .overlay(alignment: .bottomTrailing) {
            if scroll.showJumpButton, lastTurnID != nil {
                Button {
                    handle(scroll.jump(), immediate: true)
                } label: {
                    Label("К последнему ответу", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent).tint(Theme.control).controlSize(.small)
                .help("Вернуться к последней реплике и продолжить автопрокрутку")
                .accessibilityLabel("К последнему ответу")
                .padding(.trailing, 14).padding(.bottom, 8)
            }
        }
    }

    nonisolated private static func sample(_ geometry: ScrollGeometry) -> ChatScrollSample {
        .init(top: Double(geometry.visibleRect.minY), contentHeight: Double(geometry.contentSize.height),
              viewportHeight: Double(geometry.visibleRect.height))
    }

    private func handle(_ decision: ChatScrollFollowPolicy.Decision, immediate: Bool = false) {
        switch decision {
        case .none:
            break
        case .release:
            cancelPending()
            // Release the native bottom edge/point, not the user's location.
            if !position.isPositionedByUser { position.isPositionedByUser = true }
        case .restoreOffset(let y):
            cancelPending()
            withoutAnimation { position.scrollTo(y: CGFloat(y)) }
        case .followBottom:
            guard visible, scroll.mayFollow else { return }
            if immediate {
                cancelPending()
                withoutAnimation { position.scrollTo(edge: .bottom) }
            } else {
                // Coalesce updates at roughly twelve per second maximum.
                // A gesture, turn change or disappearance cancels stale work.
                guard pendingTask == nil else { return }
                let ticket = UUID()
                requestID = ticket
                pendingTask = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(80)) }
                    catch { return }
                    guard !Task.isCancelled, requestID == ticket else { return }
                    pendingTask = nil
                    guard visible, scroll.mayFollow else { return }
                    withoutAnimation { position.scrollTo(edge: .bottom) }
                }
            }
        }
    }

    private func cancelPending() {
        requestID = UUID()
        pendingTask?.cancel()
        pendingTask = nil
    }

    private func withoutAnimation(_ action: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, action)
    }
}
