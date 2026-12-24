import AppKit
import SwiftUI
import MainCore
import MainDomain

@MainActor enum M3Smoke {
    static func run(_ client: Client) async {
        let args = CommandLine.arguments
        guard args.count == 4, args[1] == "--smoke-m3", args[3].hasPrefix("lab-m3-"),
              !args[3].contains("/"), !args[3].contains("..") else { exit(64) }
        let project = Bundle.main.bundleURL.deletingLastPathComponent()
        let root = project.appendingPathComponent(".build/" + args[3])
        var step = "init"
        func check(_ condition: Bool) throws { if !condition { throw DomainError.invalid } }
        var window: NSWindow?
        defer { window?.contentView = nil }
        func shot(_ name: String) async throws {
            guard let space = client.workspace else { throw DomainError.storage }
            let view = LibraryView(main: client, panel: client.panel, space: space).environment(\.colorScheme, .dark)
            // AppKit controls (including ScrollView) require a hosted view for a faithful capture.
            if window == nil {
                let hosted = NSHostingView(rootView: view)
                let bounds = NSRect(x: 0, y: 0, width: 830, height: 550)
                window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
                window?.appearance = NSAppearance(named: .darkAqua)
                window?.contentView = hosted
                hosted.frame = bounds
            }
            guard let hosted = window?.contentView else { throw DomainError.storage }
            window?.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            hosted.layoutSubtreeIfNeeded()
            guard let bitmap = hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds) else { throw DomainError.storage }
            hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw DomainError.storage }
            let folder = project.appendingPathComponent("artifacts")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: folder.appendingPathComponent("m3-" + name + ".png"), options: .atomic)
        }
        let marker = "MAIN_M3_PRIVATE"
        do {
            let a = try Workspace.lab(at: root, name: "A")
            let b = try Workspace.lab(at: root, name: "B")
            client.labDevice = "A"
            client.workspace = a
            client.chat.reset(to: client.mock)
            switch args[2] {
            case "stale-pin":
                step = "valid but mismatched TLS certificate"
                await a.sync()
                try check(!a.connected && a.issue == .unavailable && a.records.isEmpty)
            case "online":
                step = "TLS and device"
                await a.sync()
                if let issue = a.issue { throw issue }
                try check(a.connected && a.networked && a.cursor == 0)
                step = "dialogue"
                client.chat.draft = "Мне нужно проверить макет до завтра в 19:00, займёт 45 минут"
                client.submit()
                guard let proof = a.approval else { throw DomainError.missing }
                await client.commit(proof)
                try check(a.record(proof.operation.target)?.current?.booking?.minutes == 45 && a.queue.isEmpty)
                var hidden = Draft(marker + " local")
                hidden.sensitivity = .device
                try await a.confirm(a.propose(.init(.remember, data: hidden)))
                let add = try a.propose(.init(.remember, data: Draft(marker + " fact")))
                try await a.confirm(add)
                step = "second replica"
                await b.sync()
                try check(b.records.count == 2 && b.receivedRows == 2 && b.record(add.operation.target) != nil)
                await b.sync()
                try check(b.receivedRows == 0 && b.records.count == 2)
                do { try await b.backup(); throw DomainError.invalid } catch DomainError.forbidden {}
                step = "simultaneous edits"
                await a.offline()
                let id = add.operation.target
                try await a.confirm(a.propose(.init(.revise, data: Draft("Синяя версия"), existing: a.record(id))))
                try await b.confirm(b.propose(.init(.revise, data: Draft("Зелёная версия"), existing: b.record(id))))
                await a.sync(submit: true)
                guard let conflict = a.queue.first, conflict.issue == .conflict else { throw DomainError.conflict }
                try check(a.record(id)?.current?.text == "Зелёная версия" && a.receivedRows == 1)
                client.openLibrary(.sync)
                try await shot("conflict")
                client.libraryOpen = false
                try await a.discard(conflict.id)
                step = "deletion"
                try await b.confirm(b.propose(.init(.forget, existing: b.record(id))))
                await a.sync()
                try check(a.receivedRows == 1 && a.record(id) == nil && a.cursor == 4 && a.records.count == 2)
            case "offline":
                step = "real disconnection"
                await a.sync()
                try check(!a.connected && a.issue == .unavailable && a.cursor == 4 && a.records.count == 2)
                let delivery = try await a.confirm(a.propose(.init(.remember, data: Draft(marker + " offline"))))
                try check(delivery == .queued && a.queue.count == 1 && a.usableRecords.count == 1)
            case "reconnect":
                step = "restart"
                await a.sync()
                try check(a.connected && a.queue.count == 1 && a.cursor == 4)
                // The gateway drops the first acknowledgement after the server commits.
                await a.sync(submit: true)
                try check(!a.connected && a.queue.count == 1)
                await a.sync()
                try check(a.connected && a.queue.isEmpty && a.cursor == 5)
                await b.sync()
                try check(a.queue.isEmpty && b.cursor == 5 && b.records.count == 2 &&
                          b.records.contains { $0.current?.text == marker + " offline" })
                step = "backup"
                try await a.backup()
                try check(try await a.verifiedBackupCount() == 2 && a.receipt == nil)
                client.openLibrary(.sync)
                try await shot("sync")
                step = "Calendar and Gmail fixtures"
                client.panel.switchTo(.integrations)
                let hub = client.integrations
                for capability in Capability.allCases { hub.allow(capability, true) }
                try hub.readCalendar()
                try hub.readMail()
                try hub.prepare()
                try await shot("services")
                step = "mail approval"
                let preview = try hub.review()
                try await shot("review")
                try check(try await hub.confirm(preview, online: a.connected) == .simulated)
                step = "calendar approval"
                try hub.proposeEvent(in: a)
                guard let change = a.approval else { throw DomainError.missing }
                try await a.confirm(change)
                await b.sync()
                try check(b.record(change.operation.target)?.current?.booking?.type == .fixed && b.cursor == 6)
                try await a.backup()
                client.libraryOpen = false
            case "revoked":
                step = "revocation"
                await b.sync()
                try check(!b.connected && b.issue == .forbidden && b.usableRecords.isEmpty)
                await a.sync()
                try check(a.connected && a.cursor == 6)
            case "rotated":
                step = "replacement device"
                try check(b.records.isEmpty)
                await b.sync()
                try check(b.connected && b.cursor == 6 && b.records.count == 3)
                do { try await b.backup(); throw DomainError.invalid } catch DomainError.forbidden {}
            case "previous":
                step = "previous recovery generation"
                await a.sync()
                try check(a.connected && a.cursor == 5 && a.records.count == 2 && a.journal.count == 5)
            case "burst":
                step = "100 pending writes"
                await a.sync()
                try check(a.connected && a.cursor == 6)
                await a.offline()
                for index in 1...100 {
                    let write = try a.propose(.init(.remember, data: Draft("\(marker) \(index)")))
                    try await a.confirm(write)
                }
                try check(a.queue.count == 100)
                await a.sync(submit: true)
                try check(a.queue.isEmpty && a.connected && a.cursor == 106 && a.receivedRows == 100)
                await b.sync()
                try check(b.cursor == 106 && b.receivedRows == 100 && b.records.count == 103)
            case "restored":
                step = "cold restore"
                await b.sync()
                try check(b.connected && b.cursor == 6 && b.records.count == 3 && b.journal.count == 6 &&
                          b.records.allSatisfy { $0.current?.localContext == false && $0.current?.audience == nil } &&
                          b.records.contains { $0.current?.booking?.type == .fixed } &&
                          b.records.contains { $0.current?.text == marker + " offline" } &&
                          b.records.contains { $0.current?.booking?.minutes == 45 })
            default: throw DomainError.invalid
            }
            await a.offline()
            await b.offline()
            try await Smoke.finish("PASS M3 · " + args[2])
        } catch {
            print("FAIL M3 · \(step) · \(Client.describe(error))")
            exit(1)
        }
    }
}
