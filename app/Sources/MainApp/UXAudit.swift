import SwiftUI
import AppKit
import MainCore
import MainDomain

// Explicit window audit. Only captures MAIN's own views using a disposable encrypted profile.
@MainActor enum UXAudit {
    private final class Fixture: AIProvider {
        let capabilities = Capabilities(mode: .local, model: "Qwen · локально", problem: nil)
        func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
            emit("Начни с главной мысли. Затем разбери один пример и оставь пару минут на вопросы.")
        }
    }

    private final class RedesignFixture: AIProvider {
        let capabilities = Capabilities(mode: .local, model: "Qwen · локально", problem: nil)
        func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
            emit("""
            **План подготовки**

            Сначала разбери одну тему и проверь себя на коротком примере.

            - Повтори условия задачи.
            - Напиши небольшое решение.
            - Проверь края массива и пустой ввод.

            ```javascript
            const values = [1, 2, 3];
            const total = values.reduce((a, b) => a + b, 0);
            ```

            После этого сделай короткий перерыв и отметь прогресс.
            """)
        }
    }

    private final class PublicSearchFixture: PublicWebSearchTransport {
        var requests = 0
        func fetch(_ request: URLRequest) async throws -> PublicWebSearchReply {
            requests += 1
            guard request.url?.absoluteString == "https://api.tavily.com/search",
                  request.value(forHTTPHeaderField: "X-Tavily-Access-Mode") == "keyless",
                  request.value(forHTTPHeaderField: "Authorization") == nil else { throw Failure.denied }
            return .init(status: 200, body: Data(#"{"query":"NASA Webb overview","results":[{"title":"Synthetic · James Webb","url":"https://science.nasa.gov/mission/webb/","content":"Synthetic public result for visual audit only; source content was not fetched."}],"usage":{"credits":1}}"#.utf8))
        }
    }

    private final class ExaSearchFixture: PublicWebSearchTransport {
        var requests = 0
        func fetch(_ request: URLRequest) async throws -> PublicWebSearchReply {
            requests += 1
            guard request.url?.absoluteString == "https://api.exa.ai/search",
                  request.value(forHTTPHeaderField: "x-api-key") == "fixture-exa-search-key-not-live",
                  request.value(forHTTPHeaderField: "Authorization") == nil,
                  request.value(forHTTPHeaderField: "X-Tavily-Access-Mode") == nil else { throw Failure.denied }
            return .init(status: 200, body: Data(#"{"results":[{"title":"Synthetic · James Webb","url":"https://science.nasa.gov/mission/webb/","highlights":["Synthetic cached Exa result for visual audit only; source content was not fetched."]}],"costDollars":{"total":0.004}}"#.utf8))
        }
    }

    // The audit never creates a microphone capture session.
    private final class SilentInput: DictationInput {
        func recognize(device: String, started: @escaping @MainActor () -> Void) async throws -> String {
            started()
            try await Task.sleep(for: .seconds(30))
            return ""
        }
        func finish() {}
        func cancel() {}
    }

    static func run() async {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let client = Client(voice: VoiceSession(defaults: defaults, makeInput: { SilentInput() }))
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("artifacts/m5")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer {
                try? FileManager.default.removeItem(at: root)
                defaults.removePersistentDomain(forName: suite)
                ThemePreferences.clearSyntheticAudit()
            }
            try await client.openWorkspace(at: root, keys: ProfileKeys())
            guard let space = client.workspace else { throw Failure.storage }
            client.chat.reset(to: Fixture())
            try space.setAutoArchiveChat(true)
            try await Task.sleep(for: .milliseconds(500))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = NSHostingView(rootView: Content(main: client).preferredColorScheme(.dark).tint(Theme.accent)
                .disclosureGroupStyle(FullWidthDisclosureStyle()))
            window.center()
            window.makeKeyAndOrderFront(nil)
            func shot(_ name: String) async throws {
                try await Task.sleep(for: .milliseconds(550))
                let target = window.attachedSheet ?? window
                guard let view = target.contentView else { throw Failure.input }
                view.layoutSubtreeIfNeeded()
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure.input }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                guard let data = bitmap.representation(using: .png, properties: [:]) else { throw Failure.input }
                try data.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
                print(name, view.bounds.size)
            }
            try await Task.sleep(for: .milliseconds(500))
            window.setContentSize(NSSize(width: 1040, height: 720))
            try await shot("normal")
            window.setContentSize(NSSize(width: 660, height: 540))
            try await shot("narrow")
            if CommandLine.arguments.contains("--safe-modal-dismiss") {
                try await SheetDismissalAudit.run(window: window, client: client, shot: shot)
            }
            if CommandLine.arguments.contains("--engineering-tabs") {
                // Capture the same production sheet at both widths without
                // opening a project folder, starting a job, or calling a model.
                for section in EngineeringToolsSheet.Section.allCases {
                    window.contentView = NSHostingView(rootView:
                        EngineeringToolsSheet(main: client, initialSection: section, close: {})
                            .preferredColorScheme(.dark).tint(Theme.accent)
                    )
                    for width in [780.0, 350.0] {
                        window.setContentSize(NSSize(width: width, height: 660))
                        try await shot("engineering-tabs-\(Int(width))-\(section.rawValue)")
                    }
                }
                window.contentView = NSHostingView(rootView: Content(main: client).preferredColorScheme(.dark).tint(Theme.accent)
                    .disclosureGroupStyle(FullWidthDisclosureStyle()))
                window.setContentSize(NSSize(width: 660, height: 540))
                print("Captured engineering tools tab layouts (visual review required)")
            }
            if CommandLine.arguments.contains("--direct-task") {
                guard space.connected else { throw Failure.storage }
                var local = Draft("Синтетическая задача на Mac", kind: .task)
                local.sensitivity = .device; local.category = .projects
                local.due = Date().addingTimeInterval(-3600)
                var ordinary = Draft("Синтетическая задача локальной базы", kind: .task)
                ordinary.category = .projects
                ordinary.due = Date().addingTimeInterval(-7200)
                let first = try space.propose(Mutation(.createTask, data: local))
                guard try await space.confirm(first) == .device else { throw Failure.input }
                let second = try space.propose(Mutation(.createTask, data: ordinary))
                guard try await space.confirm(second) == .saved,
                      let deviceRow = space.record(first.operation.target),
                      let databaseRow = space.record(second.operation.target) else { throw Failure.input }
                client.openLibrary(.tasks)
                try await Task.sleep(for: .milliseconds(500))
                client.panel.search = "Синтетическая задача"
                client.panel.category = .projects
                client.panel.taskScope = .today
                window.setContentSize(NSSize(width: 660, height: 540))
                try await shot("direct-task-before")
                guard await client.requestVisibleTaskCompletion(deviceRow, in: space),
                      client.libraryOpen, client.panel.current == nil, !client.panel.editing,
                      client.panel.taskScope == .today, client.panel.category == .projects,
                      client.panel.search == "Синтетическая задача", space.approval == nil,
                      !client.confirming, window.attachedSheet == nil,
                      space.record(deviceRow.id)?.current?.done == true,
                      space.record(databaseRow.id)?.current?.done == false else { throw Failure.input }
                try await shot("direct-task-after")
                guard await client.requestVisibleTaskCompletion(databaseRow, in: space),
                      client.libraryOpen, client.panel.current == nil, client.panel.taskScope == .today,
                      client.panel.search == "Синтетическая задача", client.panel.category == .projects,
                      space.record(databaseRow.id)?.current?.done == true,
                      space.receipt?.delivery == .saved, space.queue.isEmpty, space.approval == nil,
                      !client.confirming, window.attachedSheet == nil else { throw Failure.input }
                client.panel.taskScope = .completed
                window.setContentSize(NSSize(width: 1040, height: 720))
                try await shot("direct-task-completed")
                guard let done = space.record(deviceRow.id),
                      await client.requestVisibleTaskCompletion(done, in: space),
                      client.libraryOpen, client.panel.current == nil,
                      client.panel.taskScope == .completed, space.record(deviceRow.id)?.current?.done == false,
                      space.record(databaseRow.id)?.current?.done == true,
                      client.panel.search == "Синтетическая задача", space.approval == nil,
                      !client.confirming, window.attachedSheet == nil else { throw Failure.input }
                try await shot("direct-task-reopened")
                print("PASS direct task native UI: local device + ordinary local IPC, same list/filter, completed/reopened, no review sheet")
            }
            if CommandLine.arguments.contains("--public-web-search") {
                client.openLibrary(.integrations)
                try await shot("web-search-service")
                let fixture = PublicSearchFixture()
                let controller = PublicWebSearchController(main: client, space: space, transport: fixture)
                let search = PublicWebSearchView(controller: controller)
                window.contentView = NSHostingView(rootView: search.preferredColorScheme(.dark).tint(Theme.accent))
                window.setContentSize(NSSize(width: 660, height: 540))
                controller.query = "NASA Webb overview"
                try await shot("web-search-ready")
                controller.prepare()
                guard fixture.requests == 0, controller.preview != nil, client.chat.draft.isEmpty else { throw Failure.input }
                try await shot("web-search-confirm")
                await controller.perform(ownerConfirmedExactQuery: true)
                guard fixture.requests == 1, controller.result?.sources.count == 1,
                      controller.selected.isEmpty, client.chat.draft.isEmpty, client.chat.exchanges.isEmpty else { throw Failure.input }
                controller.selectAll()
                window.setContentSize(NSSize(width: 1040, height: 720))
                try await shot("web-search-result")
                guard try controller.stageInComposer(), client.chat.draft.contains("Synthetic public result"),
                      client.chat.exchanges.isEmpty, fixture.requests == 1 else { throw Failure.input }
                window.contentView = NSHostingView(rootView: Content(main: client).preferredColorScheme(.dark).tint(Theme.accent)
                    .disclosureGroupStyle(FullWidthDisclosureStyle()))
                try await shot("web-search-draft")
                print("PASS public web search UI: one synthetic reviewed request, sources selected, draft only, no model call")
            }
            if CommandLine.arguments.contains("--public-web-search-exa") {
                client.openLibrary(.integrations)
                try await shot("exa-search-service")
                let fixture = ExaSearchFixture()
                let controller = PublicWebSearchController(main: client, space: space, transport: fixture)
                controller.mode = .exaStarterKey
                let search = PublicWebSearchView(controller: controller)
                window.contentView = NSHostingView(rootView: search.preferredColorScheme(.dark).tint(Theme.accent))
                window.setContentSize(NSSize(width: 660, height: 540))
                controller.query = "NASA Webb overview"
                try await shot("exa-search-opt-in")
                controller.confirmedFree = true
                let key = try PublicWebSearchCredential(key: "fixture-exa-search-key-not-live", mode: .exaStarterKey, confirmedFreeNoPayment: true)
                controller.prepare(authorizedCredential: key)
                guard fixture.requests == 0, controller.preview != nil, client.chat.draft.isEmpty else { throw Failure.input }
                window.setContentSize(NSSize(width: 1040, height: 720))
                try await shot("exa-search-confirm")
                await controller.perform(ownerConfirmedExactQuery: true)
                guard fixture.requests == 1, controller.result?.sources.count == 1,
                      controller.result?.service == .exa, controller.result?.reportedMicroDollars == 4000,
                      controller.selected.isEmpty, client.chat.draft.isEmpty, client.chat.exchanges.isEmpty else { throw Failure.input }
                controller.selectAll()
                try await shot("exa-search-result")
                guard try controller.stageInComposer(), client.chat.draft.contains("Synthetic cached Exa result"),
                      client.chat.exchanges.isEmpty, fixture.requests == 1 else { throw Failure.input }
                window.contentView = NSHostingView(rootView: Content(main: client).preferredColorScheme(.dark).tint(Theme.accent)
                    .disclosureGroupStyle(FullWidthDisclosureStyle()))
                try await shot("exa-search-draft")
                print("PASS Exa Lite UI: one synthetic reviewed request, cached source and cost estimate, draft only, no model call")
            }
            if CommandLine.arguments.contains("--themes") {
                window.setContentSize(NSSize(width: 1040, height: 720))
                let preferences = ThemePreferences.shared
                let originalConversation = client.chat.conversationID
                let sample = "Синтетический незавершённый черновик"
                client.chat.draft = sample
                for palette in ThemePalette.allCases {
                    preferences.palette = palette
                    preferences.decoration = true
                    preferences.animate = false
                    try await shot("palette-" + palette.rawValue + "-chat")
                    guard client.chat.draft == sample, client.chat.conversationID == originalConversation else {
                        throw Failure.input
                    }
                }
                client.chat.draft = ""
                client.openLibrary(.plan)
                for palette in ThemePalette.allCases {
                    preferences.palette = palette
                    try await shot("palette-" + palette.rawValue + "-plan")
                }
                client.libraryOpen = false
                preferences.palette = .cyan
            }
            if CommandLine.arguments.contains("--modules") {
                // All records are ephemeral and synthetic; no service sheet is opened.
                for (title, kind) in [("Составить план подготовки", Kind.task),
                                      ("Подготовить заметки", Kind.task),
                                      ("Предпочитаю короткие ответы", Kind.fact),
                                      ("Подготовиться к интервью", Kind.goal)] {
                    let draft = Draft(title, kind: kind)
                    let op = try space.propose(.init(draft.isTask ? .createTask : .remember, data: draft))
                    try await space.confirm(op)
                }
                for width in [660.0, 1040.0] {
                    window.setContentSize(NSSize(width: width, height: width < 800 ? 540 : 720))
                    for section in [LibraryModel.Section.today, .plan, .memories, .journal, .tasks, .study, .jobs, .sport, .projects, .automations, .integrations, .sync] {
                        client.openLibrary(section)
                        try await shot("modules-\(Int(width))-\(section)")
                        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                            isARepeat: false, keyCode: 53) else { throw Failure.input }
                        window.sendEvent(event)
                        try await Task.sleep(for: .milliseconds(150))
                        guard !client.libraryOpen else { print("Esc failed", section); throw Failure.input }
                    }
                }
            }
            if CommandLine.arguments.contains("--redesign") {
                client.libraryOpen = false
                client.chat.reset(to: RedesignFixture())
                for width in [660.0, 1040.0] {
                    window.setContentSize(NSSize(width: width, height: width < 800 ? 540 : 720))
                    try await shot("redesign-\(Int(width))-empty")
                }
                client.chat.draft = "Как подготовиться к короткому собеседованию?"
                await client.chat.send()?.value
                guard !client.chat.exchanges.isEmpty else { throw Failure.input }
                let identity = client.chat.conversationID
                let draft = "Синтетический незавершённый черновик"
                client.chat.draft = draft
                for width in [660.0, 1040.0] {
                    window.setContentSize(NSSize(width: width, height: width < 800 ? 540 : 720))
                    try await shot("redesign-\(Int(width))-history")
                    guard client.chat.draft == draft, client.chat.conversationID == identity else { throw Failure.input }
                }
            }
            if CommandLine.arguments.contains("--extended") {
                for title in ["Как подготовиться к выступлению?", "Идеи для проекта", "План короткой презентации"] {
                    client.chat.reset()
                    client.chat.draft = title
                    await client.chat.send()?.value
                    try space.archive(client.chat, confidential: false)
                }
                try await shot("chat")
                client.panel.start(nil, confidential: false)
                client.panel.draft.text = "Предпочитаю короткие ответы"
                client.panel.propose(in: space)
                if let approval = space.approval { await client.commit(approval) }
                for section in [LibraryModel.Section.plan, .memories, .journal, .tasks, .study, .jobs, .sport, .sync] {
                    client.openLibrary(section)
                    try await Task.sleep(for: .milliseconds(150))
                    try await shot(String(describing: section))
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                        isARepeat: false, keyCode: 53) else { throw Failure.input }
                    window.sendEvent(event)
                    try await Task.sleep(for: .milliseconds(150))
                    guard !client.libraryOpen else { print("Esc failed", section); throw Failure.input }
                    print("Esc OK", section)
                }
                client.libraryOpen = false
                try await Task.sleep(for: .milliseconds(450))
                client.voiceConsent = true
                try await shot("talk")
                client.voiceConsent = false
                client.toggleDictation()
                try await shot("recording")
                guard client.voice.phase == .recording else { throw Failure.input }
                client.interrupt()
                client.historyOpen = true
                try await shot("archive")
                client.historyOpen = false
                try await Task.sleep(for: .milliseconds(500))
                client.voice.engine = .piper
                client.voiceSettings = true
                try await shot("voice")
                client.voiceSettings = false
                try await Task.sleep(for: .milliseconds(500))
                client.openSettings()
                try await shot("settings")
                client.settings = false
                try await Task.sleep(for: .milliseconds(500))
                window.setContentSize(NSSize(width: 1040, height: 720))
                client.openLibrary(.memories)
                try await shot("memory-wide")
                client.panel.start(nil, confidential: false)
                try await shot("editor")
                client.panel.select(nil)
                client.libraryOpen = false
                try await shot("chat-wide")
            }
        } catch { print("FAIL UX audit", error); exit(1) }
        exit(0)
    }
}
