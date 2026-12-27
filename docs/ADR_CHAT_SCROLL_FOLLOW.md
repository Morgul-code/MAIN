# ADR — Respect owner scrolling while streaming

The main chat and each independent pair panel use the same local follow policy, but separate state. The macOS 26 target supports native SwiftUI [scroll geometry](https://developer.apple.com/documentation/swiftui/scrollgeometry), [scroll phases](https://developer.apple.com/documentation/swiftui/scrollphase) and [scroll position](https://developer.apple.com/documentation/swiftui/scrollposition). No custom mouse/keyboard event interception is introduced, and message selection, code/message copy and voice controls are unchanged.

Following starts on a new conversation or new turn ID, not on changes to streamed answer text. While following, content growth/viewport changes trigger a coalesced bottom scroll at no more than one pending task per pane and roughly 80 ms between requests. Native tracking/interacting/decelerating releases the pinned edge and cancels pending automatic work. An actual upward owner move beyond 96 points from the end pauses follow; a deliberate return within 64 points or the visible “К последнему ответу” button resumes it. Growth, resizing or shrinkage alone is not owner intent and does not unpause a reading position. Keyboard/scrollbar movement can also be detected via native user-positioned geometry.

State is transient and bounded, with no message contents and no network/storage. Reopening the same paused conversation restores its visible offset on a best-effort basis; a different conversation or turn resets to the end. Separate pair controllers survive compact A/B view reattachment. Both message stacks use lazy layout to avoid constructing the entire transcript on each chunk.

Pure Swift tests exercise growth, gesture cancellation, manual return/jump, near-bottom hysteresis, same-identity reattachment, new-turn reset and independent panes. The observable adapter is tested without UI. Native visual/gesture verification remains separate.


## Native manual acceptance (synthetic chat only)

- Stream a long mock response in the main chat; wheel/trackpad upward past the threshold. New text must continue without moving the reading position. Click **К последнему ответу**, then verify following resumes.
- In the pair, stream in A while reviewing earlier B messages. B must not move because A changes. Pause A; switch to compact layout and back to A, confirming approximate earlier offset returns.
- Select and copy older text; scroll a wide Markdown table horizontally and read/copy a code block. Vertical scrolling must not fight selection or the horizontal scroller.
- Send a new user turn or open another conversation; latest reply should be shown. No additional confirmation should appear.
