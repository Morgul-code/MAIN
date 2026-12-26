import AppKit
import Security
import MainCore
import MainDomain

@MainActor enum M1Smoke {
    // Two separate launches of the signed bundle. No model or normal profile is opened.
    static func restart(_ client: Client) async {
        let arguments = CommandLine.arguments
        guard arguments.count == 4, let id = UUID(uuidString: arguments[3]),
              ["create", "verify"].contains(arguments[2]) else { exit(64) }
        let create = arguments[2] == "create"
        let service = "local.main.m1.restart-test." + id.uuidString
        let root = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".build/restart-" + id.uuidString)
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                     kSecAttrAccount: "development", kSecAttrSynchronizable: false]
        do {
            if create && FileManager.default.fileExists(atPath: root.path) { throw DomainError.duplicate }
            let keys = try ProfileVault.open(service: service, create: create)
            try await client.openWorkspace(at: root, keys: keys)
            guard let ws = client.workspace, ws.connected else { throw DomainError.unavailable }
            if create {
                guard ws.records.isEmpty else { throw DomainError.duplicate }
                try ws.setPreferred(.local)
                // This signed two-process smoke deliberately exercises explicit
                // proposal/approval, not automatic literal task creation.
                try ws.setAutoCreateSimpleTasks(false)
                for command in ["Создай задачу Проверить макет до завтра", "Запомни: Тестовый проект «Орион»",
                                "Завтра с 14:00 до 15:00 обязательная пара",
                                "По физике: тест 8 вес 100%, округление до целого",
                                "Нашёл вакансию Север, стек Swift, формат удалённо",
                                "На борьбе 45 минут, нагрузка 5"] {
                    client.chat.draft = command
                    client.submit()
                    guard let approval = ws.approval else { throw DomainError.invalid }
                    await client.commit(approval)
                }
                client.chat.draft = "Удали задачу Проверить макет"
                client.submit()
                guard ws.approval?.operation.verb == .removeTask else { throw DomainError.invalid }
                client.cancelProposal()
                try FeatureSmoke.startProcessTimer(client, ws)
            }
            guard ws.queue.isEmpty, ws.records.count == 6, ws.preferred == .local,
                  ws.records.contains(where: { $0.current?.booking?.type == .fixed }),
                  ws.records.contains(where: { $0.current?.course?.result.grade == 8 }),
                  ws.records.contains(where: { $0.current?.vacancy?.format == .remote }),
                  ws.records.contains(where: { $0.current?.training?.load == 5 }),
                  ws.records.contains(where: { $0.current?.isTask == true && $0.current?.text == "Проверить макет" }),
                  ws.records.contains(where: { $0.current?.text == "Тестовый проект «Орион»" }),
                  ws.journal.contains(where: { $0.result == .cancelled && $0.verb == .removeTask }),
                  create || client.chat.exchanges.isEmpty else { throw DomainError.damaged }
            if !create {
                client.chat.reset(to: client.local)
                guard let context = await ws.evidence("Тестовый проект Орион", mode: .local, audience: nil,
                                                       session: nil, useVectors: false, isCurrent: { true }),
                      let source = context.sources.first,
                      ws.record(source.id)?.current?.text == "Тестовый проект «Орион»" else { throw DomainError.missing }
                let cursor = ws.cursor, journal = ws.journal.count
                guard let exactRow = ws.record(source.id) else { throw DomainError.missing }
                client.chat.draft = "/сверить " + Intent.reference(exactRow)
                client.submit()
                guard let direct = client.chat.exchanges.last, direct.localOperation, direct.receipt == nil,
                      direct.sources.first?.id == source.id, direct.contextCount == 1,
                      direct.answer.contains("Тестовый проект «Орион»"), !client.chat.streaming
                else { throw DomainError.damaged }
                print("PASS exact saved card in actual chat · no generator")
                client.openMemorySource(source)
                guard client.libraryOpen, client.panel.current?.id == source.id, !client.panel.editing,
                      ws.cursor == cursor, ws.journal.count == journal, ws.queue.isEmpty, ws.approval == nil
                else { throw DomainError.damaged }
                client.libraryOpen = false
                try FeatureSmoke.connected(client, ws)
                try await FeatureSmoke.actionLifecycle(client, ws)
                try await FeatureSmoke.appointmentLifecycle(client, ws)
                await ws.offline()
                try FeatureSmoke.offline(client, ws)
                client.openMemorySource(source)
                guard !client.libraryOpen, client.actionMessage != nil else { throw DomainError.damaged }
                print("PASS local source navigation · matching live version only, no write, no model")
            } else { await ws.offline() }
            if !create {
                // Exercise the real chat entry point after a process restart,
                // using persisted journal metadata with no provider running.
                client.chat.reset(to: client.local)
                guard let saved = ws.journal.first(where: { $0.result == .committed }),
                      let cancelled = ws.journal.first(where: { $0.result == .cancelled }) else { throw DomainError.missing }
                let count = ws.journal.count, cursor = ws.cursor
                for event in [saved, cancelled] {
                    client.chat.draft = "Статус операции №" + event.operation.uuidString
                    client.submit()
                    guard let reply = client.chat.exchanges.last, reply.localOperation, reply.receipt == nil,
                          reply.answer.contains(event.result.rawValue), reply.answer.contains(event.operation.uuidString),
                          !client.chat.streaming, ws.journal.count == count, ws.cursor == cursor, ws.queue.isEmpty,
                          !ws.connected else { throw DomainError.damaged }
                }
                print("PASS local operation status after process restart · no model or new write")
                // No provider is running in this process. Explicit memory
                // recall remains local instead of inventing a stored fact.
                client.chat.draft = "Что ты помнишь о моей глиняной вазе?"
                guard client.canSubmit else { throw DomainError.unavailable }
                client.submit()
                guard let recall = client.chat.exchanges.last, recall.localOperation,
                      recall.answer == PersonalContext.unconfirmedRecall, recall.receipt == nil,
                      recall.sources.isEmpty, !client.chat.streaming,
                      ws.journal.count == count, ws.cursor == cursor, ws.queue.isEmpty, ws.approval == nil
                else { throw DomainError.damaged }
                print("PASS explicit unconfirmed memory after restart · no model or new write")
            }
            if !create && SecItemDelete(query as CFDictionary) != errSecSuccess { throw DomainError.storage }
            print("PASS M1 + M2 process \(arguments[2]) · Keychain, task, memory, preferences, cancellation, four modules")
            NSApp.terminate(nil)
        } catch {
            print("FAIL M1 process \(arguments[2]) · \(Client.describe(error))")
            exit(1)
        }
    }

    static func run(_ client: Client) async {
        let project = Bundle.main.bundleURL.deletingLastPathComponent()
        let root = project.appendingPathComponent(".build/lab-" + UUID().uuidString)
        let keys = ProfileKeys()
        var step = "start"
        func check(_ condition: Bool) throws {
            if !condition { throw DomainError.invalid }
        }
        func act(_ text: String) async throws {
            client.chat.draft = text
            client.submit()
            guard let proposal = client.workspace?.approval else { throw DomainError.invalid }
            await client.commit(proposal)
            try check(client.workspace?.queue.isEmpty == true)
        }
        func capture(_ name: String, sheet: Bool = false) async throws {
            try await Task.sleep(for: .milliseconds(500))
            let window = NSApp.windows.first { $0.isVisible && $0.frame.width > 600 && $0.sheetParent == nil }
            guard let view = (sheet ? window?.attachedSheet : window)?.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw DomainError.storage }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let bytes = bitmap.representation(using: .png, properties: [:]) else { throw DomainError.storage }
            let folder = project.appendingPathComponent("artifacts")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try bytes.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
        }
        do {
            try await client.openWorkspace(at: root, keys: keys)
            guard let first = client.workspace, first.connected else { throw DomainError.unavailable }
            client.chat.reset(to: client.mock)
            // Preserve the manual review fixture even if defaults change.
            try first.setAutoCreateSimpleTasks(false)
            step = "create"
            client.chat.draft = "Создай задачу Проверить макет до завтра в 17:00"
            client.submit()
            guard let create = first.approval else { throw DomainError.invalid }
            try await capture("m1-approval", sheet: true)
            await client.commit(create)
            try await Task.sleep(for: .milliseconds(350))
            try check(first.records.count == 1 && first.records.first?.current?.due != nil)
            try check(client.chat.exchanges.last?.receipt?.operation == create.operation.id)
            try await capture("m32-receipt")
            step = "memory"
            try await act("Запомни: на проекте «Орион» встречи по средам")
            guard let old = first.records.first(where: { $0.current?.isTask == false }), var data = old.current
            else { throw DomainError.invalid }
            data.text = "На проекте «Орион» встречи по четвергам."
            data.category = .projects
            let change = try first.propose(.init(.revise, data: data, existing: old))
            await client.commit(change)
            try check(first.record(old.id)?.history.count == 2)
            step = "restart"
            await first.offline()
            try await client.openWorkspace(at: root, keys: keys)
            guard let second = client.workspace, second.connected else { throw DomainError.unavailable }
            try check(second.records.count == 2)
            step = "complete"
            try await act("Заверши задачу Проверить макет")
            try check(second.records.first(where: { $0.current?.isTask == true })?.current?.done == true)
            step = "screens"
            client.openLibrary(.memories)
            client.panel.select(second.record(old.id))
            try await capture("m1-memory")
            client.panel.switchTo(.tasks)
            client.panel.select(second.records.first { $0.current?.isTask == true })
            try await capture("m1-tasks")
            client.panel.switchTo(.journal)
            try await capture("m1-journal")
            client.panel.switchTo(.sync)
            try await capture("m1-sync")
            client.libraryOpen = false
            try await Task.sleep(for: .milliseconds(500))
            step = "personalized local answer"
            client.chat.reset(to: client.local)
            try await client.connectLocal()
            client.chat.draft = "В какой день проходят встречи проекта Орион? Используй только сведения из памяти."
            client.submit()
            for _ in 0..<600 where client.busy || client.chat.streaming { try await Task.sleep(for: .milliseconds(50)) }
            try check(client.chat.exchanges.last?.state == .complete && client.chat.exchanges.last?.contextCount == 1)
            try await capture("m1-chat")
            let correct = client.chat.exchanges.last?.answer.lowercased().contains("четверг") == true
            print("M33 local retrieval · vectors", second.usedSemanticSearch, "· model", client.local.capabilities.model)
            print("Local answer contains expected day:", correct)
            try check(correct)
            step = "forget"
            try await act("Забудь " + Intent.reference(old))
            try check(second.record(old.id) == nil)
            try check(PersonalContext.retrieve("Орион", records: second.records, mode: .local).ids.isEmpty)
            try check(!client.chat.exchanges.contains { $0.answer.contains("четверг") })
            try await second.backup()
            // Operational lookup excludes the server snapshot while offline.
            // Verify refusal, then lose the connection between review and commit.
            step = "offline task unavailable"
            await second.offline()
            client.chat.draft = "Удали задачу Проверить макет"
            client.submit()
            try check(second.approval == nil && second.queue.isEmpty &&
                      client.chat.exchanges.last?.localOperation == true)
            await client.sync(submit: false)
            step = "pending deletion"
            client.chat.draft = "Удали задачу Проверить макет"
            client.submit()
            guard let removal = second.approval, removal.operation.verb == .removeTask else { throw DomainError.missing }
            await second.offline()
            await client.commit(removal)
            try check(second.queue.count == 1 && second.receipt == nil &&
                      client.chat.exchanges.last?.receipt == nil &&
                      client.chat.exchanges.last?.answer.contains("Исполнение не подтверждено") == true)
            try await capture("m32-pending")
            await client.sync(submit: true)
            try check(second.connected && second.queue.isEmpty && second.records.isEmpty &&
                      second.journal.contains { $0.operation == removal.operation.id && $0.result == .committed })
            try check(try await second.verifiedBackupCount() == 0)
            await second.offline()
            step = "dismissal"
            try await Smoke.finish("PASS M1 packaged server, memory, task, restart, local context, forget, backup")
        } catch {
            print("FAIL M1 \(step) · \(Client.describe(error))")
            Runtime.shared.stop()
            exit(1)
        }
    }
}
