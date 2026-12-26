import AppKit
import SwiftUI
import MainCore
import MainDomain

// Explicit signed-bundle diagnostic. Uses a unique pasteboard and throwaway
// encrypted profiles, never the owner's clipboard, microphone or API key.
@MainActor enum M42Smoke {
    static func run(_ client: Client) async {
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("m42-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let file = root.appendingPathComponent("Орбита.md")
            try Data("Вымышленная станция находится на орбите.".utf8).write(to: file)
            let image = NSImage(size: NSSize(width: 128, height: 96), flipped: false) { rect in
                NSColor.systemTeal.setFill()
                rect.fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 38, dy: 22)).fill()
                return true
            }
            guard let tiff = image.tiffRepresentation, board.setData(tiff, forType: .tiff) else { throw Failure.input }
            print("Synthetic paste")
            let chat = client.chat
            chat.reset(to: client.local)
            chat.draft = "Сравни материалы"
            guard client.pasteFiles(board) else { throw Failure.input }
            board.releaseGlobally()
            await client.importing?.value
            if let message = client.actionMessage { print(message) }
            guard client.fileIssue == .images, !client.canSubmit else { throw Failure.denied }
            print("Synthetic drop")
            guard client.dropFiles([NSItemProvider(object: file as NSURL)]) else { throw Failure.input }
            await client.importing?.value
            if let message = client.actionMessage { print(message) }
            guard chat.attachments.count == 2, chat.attachments.last?.text != nil, chat.exchanges.isEmpty else { throw Failure.input }
            let bounds = NSRect(x: 0, y: 0, width: 940, height: 720)
            let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            let view = NSHostingView(rootView: Content(main: client).preferredColorScheme(.dark).tint(Theme.accent))
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = view
            view.frame = bounds
            window.displayIfNeeded()
            defer { window.contentView = nil }
            try await Task.sleep(for: .milliseconds(350))
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure.provider }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let snapshot = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("m42-smoke.png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: snapshot, options: .atomic)

            print("Synthetic document")
            let provider = Fixture()
            let doc = chat.attachments[1]
            chat.reset(to: provider)
            chat.attachments = [doc]
            chat.draft = "Объясни текст кратко"
            client.submit()
            for _ in 0..<100 where chat.streaming { try await Task.sleep(for: .milliseconds(15)) }
            guard provider.received, chat.exchanges.last?.state == .complete else { throw Failure.provider }
            let keys = ProfileKeys()
            let first = root.appendingPathComponent("one")
            let ws = try Workspace(directory: first, keys: keys, server: Offline())
            try ws.archive(chat, confidential: false)
            let id = chat.conversationID
            let reopened = try Workspace(directory: first, keys: keys, server: Offline())
            let other = try Workspace(directory: root.appendingPathComponent("two"), keys: ProfileKeys(), server: Offline())
            chat.reset()
            try reopened.resumeDialogue(id, chat: chat, confidential: false)
            guard chat.exchanges.first?.attachments == [doc], chat.attachments.isEmpty,
                  other.history(for: chat, confidential: false).isEmpty else { throw Failure.storage }
            if CommandLine.arguments.contains("--piper") {
                var count = 0
                try await PiperRenderer.render(SpokenText.prepare(SpokenText.sample), speed: 1) { count += $0.count }
                guard count > 22050 else { throw Failure.input }
                print("Piper PCM bytes", count)
            }
            print("PASS M4.2 paste, drop, unsupported images, mock, archive restart and profile isolation")
        } catch {
            print("FAIL M4.2", error)
            exit(1)
        }
        exit(0)
    }

    private final class Fixture: AIProvider {
        let capabilities = Capabilities(mode: .local, model: "Синтетический тест", problem: nil)
        var received = false
        func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
            received = messages.last?.content.contains("Вымышленная станция") == true
            emit("Тестовая реплика.")
        }
    }

    private actor Offline: ServerConnection {
        func configure(_ grants: Grants) {}
        func disconnect() {}
        func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
    }
}
