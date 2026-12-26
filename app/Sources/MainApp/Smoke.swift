import SwiftUI
import MainCore

// An opt-in integration check of the packaged app. Synthetic inputs, local and demo only.
@MainActor enum Smoke {
    // SwiftUI can still be dismissing the final confirmation sheet when storage has finished.
    // Wait until AppKit can process a normal terminate event.
    static func finish(_ summary: String) async throws {
        try await Task.sleep(for: .milliseconds(500))
        for _ in 0..<40 {
            guard NSApp.modalWindow != nil || NSApp.windows.contains(where: { $0.attachedSheet != nil }) else {
                FileHandle.standardOutput.write(Data((summary + "\n").utf8))
                NSApp.terminate(nil)
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure.busy
    }

    static func run(_ client: Client) async {
        let chat = client.chat
        func snapshot(_ name: String) throws {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }),
                  let view = window.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { throw Failure.provider }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let image = bitmap.representation(using: .png, properties: [:]) else { throw Failure.provider }
            let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("artifacts")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try image.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
        }
        do {
            try await Task.sleep(for: .milliseconds(500))
            guard client.mode == .local && client.local.capabilities.ready else { throw Failure.localMissing }
            try snapshot("welcome")
            chat.draft = "У меня 15 минут на подготовку к уроку. Предложи два коротких шага."
            await chat.send()?.value
            guard chat.exchanges.last?.state == .complete else { throw Failure.interrupted }
            try await Task.sleep(for: .milliseconds(350))
            try snapshot("dialogue")
            chat.draft = "Напиши длинный рассказ про маяк."
            let request = chat.send()
            for _ in 0..<150 {
                if chat.exchanges.last?.answer.isEmpty == false { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard chat.streaming, chat.exchanges.last?.answer.isEmpty == false else { throw Failure.interrupted }
            chat.stop()
            await request?.value
            guard chat.exchanges.last?.state == .failed(.cancelled) else { throw Failure.interrupted }
            chat.draft = "Ответь одним словом. Какого цвета обычно трава?"
            await chat.send()?.value
            guard chat.exchanges.last?.state == .complete else { throw Failure.interrupted }
            try await Task.sleep(for: .milliseconds(350))
            try snapshot("restart")
            client.apply(.demo)
            chat.draft = "/ошибка"
            await chat.send()?.value
            guard chat.exchanges.last?.state == .failed(.offline) else { throw Failure.provider }
            try await Task.sleep(for: .milliseconds(350))
            try snapshot("error")
            chat.reset() // The synthetic failed request leaves a draft; do not prompt on test exit.
            try await finish("PASS local • cancel • restart • isolated demo failure")
        } catch {
            print("FAIL \(Failure.safe(error).message)")
            Runtime.shared.stop()
            exit(1)
        }
    }
}
