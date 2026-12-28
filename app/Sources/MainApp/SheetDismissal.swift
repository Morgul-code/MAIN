import AppKit
import SwiftUI

/// The click must address the sheet or its own parent, not another window,
/// popover, permission dialog, or another application. Only explicitly opted-in
/// read-only / immediately-persisted panels install a monitor.
enum SheetOutsideClick {
    static func shouldDismiss(point: CGPoint, parentFrame: CGRect, sheetFrame: CGRect,
                              isAttachedFrontmost: Bool, isOwnWindow: Bool) -> Bool {
        isAttachedFrontmost && isOwnWindow && parentFrame.contains(point) && !sheetFrame.contains(point)
    }

    /// Consume both halves of the click before closing, so the parent button
    /// underneath cannot receive an unmatched mouse-up after dismissal.
    struct ClickPair {
        private(set) var armed = false
        mutating func down(outside: Bool) -> Bool {
            armed = outside
            return outside
        }
        mutating func up() -> Bool {
            defer { armed = false }
            return armed
        }
    }
}

extension View {
    /// Deliberately opt-in; do not attach to review, approval, credential,
    /// composer, editing or destructive confirmation sheets.
    func dismissOnOutsideSheetClick(_ action: @escaping @MainActor () -> Void) -> some View {
        background(alignment: .topLeading) {
            OutsideSheetClickAnchor(close: action)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Keep native AppKit modality (including keyboard focus and accessibility)
/// rather than drawing a non-modal SwiftUI overlay over an active composer.
private struct OutsideSheetClickAnchor: NSViewRepresentable {
    let close: @MainActor () -> Void
    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.close = close
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.close = close
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.stopMonitoring()
    }

    @MainActor final class MonitorView: NSView {
        var close: (@MainActor () -> Void)?
        private var monitor: Any?
        private var pair = SheetOutsideClick.ClickPair()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            // AppKit local monitors execute on the main thread. They observe
            // app events only and neither install a global hook nor request TCC.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            pair = SheetOutsideClick.ClickPair()
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard event.type == .leftMouseDown || event.type == .leftMouseUp else { return event }
            let outside = isOutside(event)
            if event.type == .leftMouseDown {
                return pair.down(outside: outside) ? nil : event
            }
            guard pair.up() else { return event }
            if outside, let sheet = window {
                // Leave AppKit's event dispatch before changing the SwiftUI
                // presentation binding. The same sheet must still be active.
                Task { @MainActor [weak self, weak sheet] in
                    guard let self, let sheet, self.window === sheet,
                          self.isFrontmost(sheet) else { return }
                    self.close?()
                }
            }
            return nil
        }

        private func isFrontmost(_ sheet: NSWindow) -> Bool {
            guard let parent = sheet.sheetParent else { return false }
            return sheet.isVisible && sheet.isKeyWindow && parent.attachedSheet === sheet &&
                sheet.attachedSheet == nil
        }

        private func isOutside(_ event: NSEvent) -> Bool {
            guard let sheet = window, let parent = sheet.sheetParent,
                  let target = event.window else { return false }
            let point = target.convertPoint(toScreen: event.locationInWindow)
            return SheetOutsideClick.shouldDismiss(point: point, parentFrame: parent.frame,
                sheetFrame: sheet.frame, isAttachedFrontmost: isFrontmost(sheet),
                isOwnWindow: target === sheet || target === parent)
        }
    }
}

/// Consistent hierarchy and explicit close affordance for safe panels.
/// The real Button remains accessible and Esc remains the cancel shortcut.
struct ModalHeading: View {
    let title: String
    let subtitle: String
    let icon: String
    var closeTitle = "Готово"
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.signal)
                .frame(width: 42, height: 42)
                .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 22, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.caption).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(action: close) {
                Label(closeTitle, systemImage: "xmark")
                    .fixedSize()
            }.buttonStyle(PlanActionStyle())
             .keyboardShortcut(.cancelAction)
             .help("Закрыть (Esc)")
        }
    }
}
