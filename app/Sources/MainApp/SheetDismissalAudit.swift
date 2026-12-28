import AppKit
import MainCore

/// Opt-in local GUI audit, invoked only from --ux-audit --safe-modal-dismiss.
/// Posts synthetic mouse events into this application's own AppKit event
/// queue. This is not a global event tap or a hardware/physical click test.
@MainActor enum SheetDismissalAudit {
    static func run(window: NSWindow, client: Client, shot: (String) async throws -> Void) async throws {
        guard window.attachedSheet == nil, !client.settings, !client.voiceSettings else { throw Failure.input }
        let originalDraft = client.chat.draft
        let draft = "Синтетический черновик проверки закрытия панели"
        let conversation = client.chat.conversationID
        client.chat.draft = draft
        defer {
            client.voiceSettings = false
            client.settings = false
            client.chat.draft = originalDraft
        }
        window.setContentSize(NSSize(width: 1040, height: 720))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        client.voiceSettings = true
        let voice = try await waitForSheet(window)
        try await shot("voice-settings-polished")
        let voicePoint = try outsidePoint(parent: window, sheet: voice)

        // Exercise the real event queue, view-hosted monitor and presentation
        // binding. A down alone doesn't close; the paired up does.
        try post(.leftMouseDown, at: voicePoint, target: window, number: 9101)
        try await Task.sleep(for: .milliseconds(150))
        guard client.voiceSettings, window.attachedSheet === voice else { throw Failure.input }
        try post(.leftMouseUp, at: voicePoint, target: window, number: 9102)
        for _ in 0..<30 {
            if !client.voiceSettings && window.attachedSheet == nil { break }
            try await Task.sleep(for: .milliseconds(60))
        }
        guard !client.voiceSettings, window.attachedSheet == nil,
              client.chat.draft == draft, client.chat.conversationID == conversation,
              !client.newChat else { throw Failure.input }

        // Ordinary provider settings can contain a not-yet-saved credential
        // or other draft. They must not inherit outside dismissal.
        client.settings = true
        let protected = try await waitForSheet(window)
        let protectedPoint = try outsidePoint(parent: window, sheet: protected)
        try post(.leftMouseDown, at: protectedPoint, target: window, number: 9103)
        try post(.leftMouseUp, at: protectedPoint, target: window, number: 9104)
        try await Task.sleep(for: .milliseconds(300))
        guard client.settings, window.attachedSheet === protected,
              client.chat.draft == draft, client.chat.conversationID == conversation,
              !client.newChat else { throw Failure.input }
        client.settings = false
        for _ in 0..<30 {
            if window.attachedSheet == nil { break }
            try await Task.sleep(for: .milliseconds(60))
        }
        guard window.attachedSheet == nil else { throw Failure.input }
        print("PASS safe modal AppKit synthetic event dispatch: outside closes voice only; draft retained; provider sheet stays open")
    }

    private static func waitForSheet(_ window: NSWindow) async throws -> NSWindow {
        for _ in 0..<30 {
            if let sheet = window.attachedSheet, sheet.sheetParent === window, sheet.isKeyWindow {
                return sheet
            }
            try await Task.sleep(for: .milliseconds(60))
        }
        throw Failure.input
    }

    private static func outsidePoint(parent: NSWindow, sheet: NSWindow) throws -> CGPoint {
        // Use the area of the chat rail, away from titlebar traffic lights.
        let points = [
            CGPoint(x: parent.frame.minX + 104, y: parent.frame.maxY - 112),
            CGPoint(x: parent.frame.minX + 32, y: parent.frame.midY),
            CGPoint(x: parent.frame.maxX - 32, y: parent.frame.midY)
        ]
        guard let point = points.first(where: { parent.frame.contains($0) && !sheet.frame.contains($0) })
        else { throw Failure.input }
        return point
    }

    private static func post(_ type: NSEvent.EventType, at screenPoint: CGPoint,
                             target: NSWindow, number: Int) throws {
        guard let event = NSEvent.mouseEvent(with: type,
            location: target.convertPoint(fromScreen: screenPoint), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
            context: nil, eventNumber: number, clickCount: 1,
            pressure: type == .leftMouseDown ? 1 : 0) else { throw Failure.input }
        NSApp.postEvent(event, atStart: false)
    }
}
