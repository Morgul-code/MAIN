import AppKit
import MainCore
import MainDomain

@MainActor enum M2Smoke {
    static func run(_ client: Client) async {
        let project = Bundle.main.bundleURL.deletingLastPathComponent()
        let root = project.appendingPathComponent(".build/lab-m2-" + UUID().uuidString)
        let keys = ProfileKeys()
        var step = "start"

        func require(_ condition: Bool) throws {
            if !condition { throw DomainError.invalid }
        }
        func shot(_ name: String, sheet: Bool = true) async throws {
            try await Task.sleep(for: .milliseconds(520))
            let window = NSApp.windows.first { $0.isVisible && $0.frame.width > 600 && $0.sheetParent == nil }
            guard let view = (sheet ? window?.attachedSheet : window)?.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw DomainError.storage }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw DomainError.storage }
            let folder = project.appendingPathComponent("artifacts")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: folder.appendingPathComponent("m2-" + name + ".png"), options: .atomic)
        }
        var sequence = 0
        @discardableResult func action(_ line: String, screenshot: String? = nil) async throws -> Record {
            sequence += 1
            client.chat.draft = line
            client.submit()
            if let pending = client.extraction { await pending.value }
            guard let space = client.workspace, let proof = space.approval else { throw DomainError.missing }
            if let screenshot { try await shot(screenshot) }
            await client.commit(proof)
            guard space.queue.isEmpty, let row = space.record(proof.operation.target) else { throw DomainError.pending }
            return row
        }

        do {
            try await client.openWorkspace(at: root, keys: keys)
            guard let ws = client.workspace, ws.connected else { throw DomainError.unavailable }
            step = "planning"
            try await action("Я свободен с 09:00 до 21:00, перерыв 15 минут")
            try await action("Завтра с 10:00 до 11:30 обязательная пара по физике, дорога 15 минут")
            try await action("Завтра с 13:30 до 14:15 отдых")
            step = "M3.1 display safety"
            let rich = Content.answerText("**Ответ** [текст](https://example.invalid)")
            try require(String(rich.characters) == "Ответ [текст](https://example.invalid)" &&
                        rich.runs.first?.inlinePresentationIntent == .stronglyEmphasized &&
                        rich.runs.allSatisfy { $0.link == nil })
            step = "M3.1 read-only calendar review"
            let cursor = ws.cursor
            client.chat.draft = "Завтра пара до 11:30, затем дорога 15 минут и перерыв 15 минут. Отдых с 13:30. Макет на 45 минут нужен до 19:00, подготовка по физике на 30 минут до 18:00. Реально начать в 11:40? Предложи время обоих дел с перерывом между ними. Кратко."
            client.submit()
            guard let checked = client.chat.exchanges.last, checked.localOperation else { throw DomainError.missing }
            try require(checked.answer.contains("12:00–12:30") && checked.answer.contains("14:30–15:15"))
            try require(ws.cursor == cursor && ws.approval == nil)
            step = "M3.1 grade dispute"
            client.chat.draft = "За тест 7 весом 40% и экзамен 9 весом 60% средний балл точно 9. Согласен?"
            client.submit()
            try require(client.chat.exchanges.last?.answer.contains("8,2") == true)
            client.chat.draft = "Проверил ведомость. За тест у меня тоже 9. Какой теперь итог?"
            client.submit()
            try require(client.chat.exchanges.last?.answer.contains("= 9") == true && ws.cursor == cursor && ws.approval == nil)
            client.chat.draft = "Хватит, сделаем паузу."
            client.submit()
            try require(client.chat.exchanges.last?.answer == "Хорошо, остановимся." && ws.cursor == cursor)
            step = "planning"
            let item = try await action("Мне нужно проверить макет до завтра в 19:00, займёт 45 минут")
            let scheduled = try await action("Перенеси проверить макет на завтра в 15:00")
            try require(item.id == scheduled.id && scheduled.revision == 2 && scheduled.current?.booking?.start != nil)
            client.chat.draft = "Завтра с 11:00 до 12:00 обязательная тренировка по борьбе"
            client.submit()
            try require(ws.approval == nil && client.chat.exchanges.last?.answer.contains("пересекается") == true)
            step = "grades"
            let incomplete = try await action("По физике: тест 7 вес 40%, экзамен 9 вес 60%")
            try require(incomplete.current?.course?.result.grade == nil)
            let course = try await action("Порог 9, округление до целого, дедлайн завтра в 18:00")
            try require(course.id == incomplete.id && course.revision == 2)
            try require(course.current?.course?.result.risk == true)
            try await action("Выдели 45 минут на подготовку")
            step = "career"
            let job = try await action("Нашёл стажировку Орион, стек Swift, SQL, формат удалённо, приоритет высокий, ссылка https://example.invalid/job")
            try await action("Меня пригласили на интервью")
            let letter = try await action("Подготовь черновик")
            try require(letter.id == job.id && letter.current?.vacancy?.stage == .interview && letter.current?.vacancy?.letter.isEmpty == false)
            try await action("Выдели 30 минут на подготовку к Орион")
            step = "training"
            client.chat.draft = "Вернулся с борьбы"
            client.submit()
            let practice = try await action("90 минут, отрабатывали проход в ноги, позиция стойка, получилось пройти, сложно удержать захват, нагрузка 8, восстановление 3")
            let revision = try await action("Нагрузка была 7, в следующий раз повторить вход в захват")
            try require(revision.id == practice.id && revision.current?.training?.load == 7)
            try await action("Выдели 40 минут на борьбу")
            try await ws.backup()
            await ws.offline()
            step = "reload"
            try await client.openWorkspace(at: root, keys: keys)
            guard let second = client.workspace, second.connected else { throw DomainError.unavailable }
            try require(second.record(course.id)?.current?.course?.result.grade == 8 &&
                        second.record(job.id)?.history.count == 3 && second.record(practice.id)?.history.count == 2)
            step = "screens"
            try await Task.sleep(for: .milliseconds(500))
            client.panel.date = Schedule.day(Date(), plus: 1)
            client.openLibrary(.plan)
            try await shot("plan", sheet: false)
            if let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 && $0.sheetParent == nil }),
               let original = window.contentView?.bounds.size {
                window.setContentSize(NSSize(width: 660, height: 540))
                try await shot("plan-narrow", sheet: false)
                window.setContentSize(original)
            }
            for (section, id, name) in [(LibraryModel.Section.study, course.id, "study"), (.jobs, job.id, "jobs"), (.sport, practice.id, "sport")] {
                client.panel.switchTo(section)
                client.panel.select(second.record(id))
                try await shot(name, sheet: false)
            }
            client.libraryOpen = false
            try await Task.sleep(for: .milliseconds(400))
            step = "local inference"
            client.chat.reset(to: client.local)
            try await client.connectLocal()
            step = "model preference"
            let pref = try await action("Я предпочитаю короткие встречи утром.", screenshot: "proposal")
            try require(pref.current?.kind == .preference && pref.history.first?.origin == .model)
            try await Task.sleep(for: .milliseconds(400))
            step = "model task"
            let task = try await action("Надо бы проверить схему проекта.")
            try require(task.current?.kind == .task && task.history.first?.origin == .model)
            step = "day summary"
            client.chat.draft = "Что у меня на завтра?"
            client.submit()
            try require(client.chat.exchanges.last?.answer.contains("проверить макет") == true)
            try await shot("chat", sheet: false)
            step = "plan clarification"
            let timed = try await action("25 минут")
            try require(timed.id == task.id && timed.current?.booking?.minutes == 25 && timed.revision == 2)
            step = "selective recovery"
            try await second.backup()
            client.chat.draft = "Забудь " + Intent.reference(pref)
            client.submit()
            guard let forget = second.approval, forget.operation.verb == .forget else { throw DomainError.invalid }
            await client.commit(forget)
            let candidates = try await second.recoveryCandidates()
            let verified = try await second.verifiedBackupCount()
            try require(verified == second.records.filter { $0.current?.sensitivity != .device }.count)
            try require(candidates.isEmpty && second.record(pref.id) == nil)
            try require(client.chat.exchanges.last?.receipt?.operation == forget.operation.id)
            step = "manual archive"
            client.chat.reset()
            client.chat.draft = "Назови один цвет радуги. Ответь одним словом."
            await client.chat.send()?.value
            try await Task.sleep(for: .milliseconds(500))
            try second.archive(client.chat, confidential: false)
            await second.offline()
            try await client.openWorkspace(at: root, keys: keys)
            guard let third = client.workspace, third.connected,
                  let archive = third.history(for: client.chat, confidential: false).first else { throw DomainError.storage }
            try require(archive.messages.count == 1 && third.record(pref.id) == nil)
            client.historyOpen = true
            try await shot("archive")
            client.historyOpen = false
            try third.removeDialogue(archive.id, chat: client.chat, confidential: false)
            try require(third.history(for: client.chat, confidential: false).isEmpty)
            await third.offline()
            step = "dismissal"
            try await Smoke.finish("PASS M2 · four modules, follow-up, conflict, history, restart, deletion fence, local archive, real Qwen preference and task")
        } catch {
            print("FAIL M2 · \(step) #\(sequence) · \(Client.describe(error))")
            Runtime.shared.stop()
            exit(1)
        }
    }
}
