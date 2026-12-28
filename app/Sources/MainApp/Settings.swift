import SwiftUI
import AppKit
import MainCore

struct ProviderSettings: View {
    @Bindable var main: Client
    @State private var voiceOpen = false
    @State private var appearanceOpen = false
    @State private var observationOpen = false
    @State private var budgetsOpen = false
    @State private var engineeringOpen = false
    @State private var routingOpen = false
    @State private var autoRouteOpen = false
    @State private var diagnostics = false
    @State private var geminiOpen = false
    @State private var geminiKey = ""
    @State private var geminiReplaceKey = false
    @State private var geminiNotice: String?
    @State private var localCommandCopied = false
    private var plan: PlanProvider { main.plan }

    private var modes: [Mode] {
        let options: [Mode] = main.inLab || main.confidential ? [.local] : [.local, .cloud, .gemini, .openrouter]
        return main.mode == .demo ? options + [.demo] : options
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Настройки").font(.title2.bold())
                    Text("MAIN \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev") · M6.18")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                if main.busy { ProgressView().controlSize(.small) }
                Button { voiceOpen = true } label: { Label("Голос…", systemImage: "waveform") }
                Button("Готово") { main.settings = false }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
            VStack(alignment: .leading, spacing: 16) {
            DisclosureGroup("Внешний вид · " + ThemePreferences.shared.palette.title, isExpanded: $appearanceOpen) {
                AppearanceSettingsView().padding(.top, 8)
            }.disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel))
            Picker("Провайдер", selection: Binding(get: { main.mode }, set: main.change)) {
                ForEach(modes, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }.labelsHidden().pickerStyle(.segmented).tint(Theme.control).disabled(main.busy)
            switch main.mode {
            case .local:
                Label("Локальная модель · Ollama", systemImage: "desktopcomputer").font(.headline)
                Picker("Модель", selection: Binding(get: { main.local.model }, set: main.setLocalModel)) {
                    ForEach(LocalProvider.Model.allCases) { model in
                        Text(model.title + (main.local.installed.contains(model) ? " · установлена" : main.local.catalogReachable ? " · не установлена" : "")).tag(model)
                    }
                }.disabled(main.locked)
                Text("Вес модели: " + main.local.model.download + ". Для 9B может потребоваться больше свободной памяти; 4B рекомендуется для Mac 16 ГБ.")
                    .font(.caption).foregroundStyle(Theme.secondary)
                if !main.local.capabilities.ready {
                    Text(main.local.connectionDetail).font(.callout).foregroundStyle(Theme.warning).textSelection(.enabled)
                    if let detail = Runtime.shared.diagnostic { Text(verbatim: detail).font(.caption).foregroundStyle(Theme.warning).textSelection(.enabled) }
                    DashboardCard(tint: Theme.warning) {
                        Text(main.local.catalogReachable ? "Установка модели" : "Проверка локального сервера").font(.headline)
                        Text("Модели загружаются отдельно. MAIN проверит зафиксированную версию и контрольные суммы; уже установленная модель не удаляется.")
                            .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                        let directory = Bundle.main.bundleURL.deletingLastPathComponent().path
                        let shellPath = "'" + directory.replacingOccurrences(of: "'", with: "'\\''") + "'"
                        let command = "cd " + shellPath + " && scripts/local.sh pull " + main.local.model.rawValue
                        Button {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(command, forType: .string)
                            localCommandCopied = true
                        } label: { Label(localCommandCopied ? "Команда скопирована" : "Скопировать команду установки", systemImage: localCommandCopied ? "checkmark" : "doc.on.doc") }
                            .buttonStyle(PlanActionStyle(primary: true))
                        Text("Вставьте команду в Терминал. Если сервер ещё не работает, сначала запустите scripts/local.sh serve в отдельной вкладке.")
                            .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("Текст передаётся только на 127.0.0.1:11438. Облако Ollama отключено в сервере MAIN. Смена провайдера очищает текущий диалог и останавливает запущенный приложением сервер.")
                    .foregroundStyle(Theme.secondary)
                if main.local.capabilities.ready && !main.busy {
                    Label("Локальная модель найдена", systemImage: "checkmark.circle").foregroundStyle(Theme.accent)
                }
                Button("Проверить подключение") { main.perform { try await main.connectLocal() } }
                    .disabled(main.busy)
            case .demo:
                Label("Демо без модели", systemImage: "testtube.2").font(.headline)
                Text("Ответы берутся из встроенных сценариев. Введите /ошибка для имитации потери сети или /лимит для проверки отказа по квоте.")
            case .cloud: cloud
            case .gemini: geminiSettings
            case .openrouter:
                OpenRouterSettingsView(provider: main.openRouter, vault: main.openRouterVault,
                                       onSessionChanged: main.openRouterSessionChanged,
                                       allowSessionChanges: (!main.openRouter.hasKey && main.chat.exchanges.allSatisfy({ $0.localOperation })) ||
                                           (!main.chat.hasDraft && main.chat.exchanges.isEmpty &&
                                           !(main.workspace.map { main.chat.hasOpenRouterTemporaryChats(profile: $0.navigationIdentity) } ?? false)),
                                       workspace: main.workspace,
                                       selectModel: { id in
                    guard let space = main.workspace, !main.locked, !main.confidential, !main.inLab else { throw Failure.denied }
                    let result = try main.chat.switchOpenRouterModel(to: id, profile: space.navigationIdentity,
                        confidential: false, archived: main.archive, select: { try main.openRouter.choose(id) })
                    if !result.blocked {
                        main.voice.stop(); main.voice.clearPreview()
                        main.localTaskNavigation = nil; main.conversation = Conversation()
                        space.search.clear()
                    }
                    return result.notice
                }, onInitialCredential: {
                    // There was no active provider session; retain the
                    // unsent draft and any local-only display rows.
                    main.voice.stop(); main.voice.clearPreview()
                    main.localTaskNavigation = nil; main.conversation = Conversation()
                    main.workspace?.search.clear()
                })
                    .disabled(main.locked || main.confidential || main.inLab)
            }
            if !main.inLab && !main.confidential && main.mode != .demo {
                Button { main.settings = false; main.cloudflarePreviewOpen = true } label: {
                    Label("Cloudflare GPT-OSS · отдельный диалог", systemImage: "cloud")
                }.buttonStyle(PlanActionStyle()).disabled(main.locked)
            }
            if !main.inLab && !main.confidential && main.mode != .demo, let space = main.workspace, !space.networked {
                HStack {
                    Button { budgetsOpen = true } label: { Label("Лимиты моделей", systemImage: "gauge.with.dots.needle.67percent") }
                    Button { observationOpen = true } label: { Label("Наблюдение", systemImage: "waveform.path.ecg") }
                }.buttonStyle(PlanActionStyle()).disabled(main.locked)
                HStack {
                    Button { routingOpen = true } label: { Label("Подбор модели", systemImage: "point.3.filled.connected.trianglepath.dotted") }
                    Button { engineeringOpen = true } label: { Label("Инженерный контур", systemImage: "hammer") }
                }.buttonStyle(PlanActionStyle()).disabled(main.locked)
                Button { autoRouteOpen = true } label: { Label("Умный выбор для нового диалога", systemImage: "sparkles") }
                    .buttonStyle(PlanActionStyle()).disabled(main.locked)
                AgentChatPermissions(space: space, main: main)
            }
            Text("Поиск по смыслу выполняется на Mac. Если доступна EmbeddingGemma, она обрабатывает запрос и записи с разрешением на локальный контекст. Для ChatGPT дополнительно требуется доступ текущей регистрации.")
                .font(.callout).foregroundStyle(Theme.secondary)
            if let error = main.problem {
                Label(error.message, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
            }
            if let notice = main.notice { Text(notice).foregroundStyle(Theme.accent) }
            Divider()
            DisclosureGroup("Диагностика", isExpanded: $diagnostics) {
                VStack(alignment: .leading, spacing: 10) {
                    Button("Демо без модели") { main.change(to: .demo, temporary: true) }
                    if !main.confidential, main.workspace != nil {
                        Button("Тестовая задача на Mac…") { main.settings = false; main.proposeTask() }
                    }
                    #if DEBUG
                    if !main.inLab && !main.confidential {
                        Button("Проверки Gemini…") { geminiOpen = true }
                    }
                    #endif
                    if main.mode == .cloud && plan.capabilities.ready && !main.chat.hasDraft && main.chat.exchanges.isEmpty {
                        Button("Отправить тест «Ответь словом Готово»") { main.checkPlan() }
                    }
                }.padding(.top, 8).disabled(main.locked)
            }
            }.padding(.trailing, 8)
            }
        }
        .padding(22).frame(width: 570, height: 465).background(Theme.background)
        .interactiveDismissDisabled(main.busy)
        .onChange(of: main.local.model) { localCommandCopied = false }
        .sheet(isPresented: $voiceOpen) { VoiceSettings(voice: main.voice) }
        .sheet(isPresented: $budgetsOpen) {
            VStack(alignment: .leading) {
                HStack {
                    Text("Бюджеты интеллекта").font(.title2.bold())
                    Spacer()
                    Button("Готово") { budgetsOpen = false }.keyboardShortcut(.cancelAction)
                }.padding()
                if let space = main.workspace, !main.confidential, !main.inLab, !space.networked {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            ModelBudgetSettingsView(workspace: space).disabled(main.locked)
                            DashboardCard(tint: Theme.signal) { ProviderUsageTelemetryView(main: main) }
                        }.padding()
                    }
                }
            }.frame(width: 720, height: 620).background(Theme.background)
        }
        .sheet(isPresented: $observationOpen) {
            VStack(alignment: .leading) {
                HStack {
                    Spacer()
                    Button("Готово") { observationOpen = false }.keyboardShortcut(.cancelAction)
                }.padding()
                if let space = main.workspace, !main.confidential, !main.inLab, !space.networked {
                    ObservationDashboardView(space: space, confidential: main.confidential, openTasks: {
                        observationOpen = false
                        main.settings = false
                        main.openLibrary(.tasks)
                    })
                }
            }.frame(width: 760, height: 620).background(Theme.background)
        }
        .sheet(isPresented: $engineeringOpen) {
            VStack(alignment: .leading) {
                HStack {
                    Spacer()
                    Button("Готово") { engineeringOpen = false }.keyboardShortcut(.cancelAction)
                }.padding()
                if let space = main.workspace, !main.confidential, !main.inLab, !space.networked {
                    TabView {
                        EngineeringReadInspectorView(space: space, confidential: main.confidential, reviewer: main.engineeringReviewer, selectedModel: { main.local.model })
                            .tabItem { Label("Локальный обзор", systemImage: "folder") }
                        EngineeringDashboardView(space: space, confidential: main.confidential)
                            .tabItem { Label("Симуляция поручений", systemImage: "hammer") }
                    }
                }
            }.frame(width: 780, height: 660).background(Theme.background)
        }
        .sheet(isPresented: $routingOpen) {
            ModelRoutingAdvisorView(main: main, close: { routingOpen = false })
        }
        .sheet(isPresented: $autoRouteOpen) {
            ModelAutoRouteDraftView(main: main, close: { autoRouteOpen = false })
        }
        .sheet(isPresented: $geminiOpen) { GeminiProbeView(main: main) }
        .alert("Очистить текущий диалог?", isPresented: Binding(
            get: { main.pendingMode != nil }, set: { if !$0 { main.pendingMode = nil } }
        ), presenting: main.pendingMode) { choice in
            Button("Отмена", role: .cancel) {}
            Button("Переключить", role: .destructive) { main.apply(choice, remember: !main.pendingTemporary) }
        } message: { _ in
            Text("Переписка и незаписанные временные черновики не переносятся между провайдерами. Сохранённые диалоги останутся в истории.")
        }
        .alert("Вы используете план ChatGPT", isPresented: Binding(
            get: { plan.showWelcome }, set: { if !$0 { plan.dismissWelcome() } }
        )) {
            Button("Понятно") { plan.dismissWelcome() }
        } message: {
            Text("Запросы расходуют общий лимит плана. В настройках ChatGPT проверьте лимиты и отключите использование кредитов для приложений.")
        }
        .alert("Выйти из ChatGPT на этом Mac?", isPresented: $main.leave) {
            Button("Отмена", role: .cancel) {}
            Button("Выйти", role: .destructive) { main.signOut() }
        } message: {
            Text("MAIN удалит текущий черновик и диалог, запросит отзыв сеанса и удалит локальные токены. Регистрация сохранится для повторного входа.")
        }
    }

    @ViewBuilder private var geminiSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Gemini API · Free tier", systemImage: "sparkles").font(.headline)
            Picker("Модель", selection: Binding(get: { main.gemini.model }, set: main.setGeminiModel)) {
                ForEach(GeminiProbe.Model.allCases) { Text($0.title).tag($0) }
            }
            VStack(alignment: .leading, spacing: 5) {
                Label(main.gemini.hasKey ? "API-ключ загружен" : "API-ключ не загружен",
                      systemImage: main.gemini.hasKey ? "checkmark.circle.fill" : "key")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(main.gemini.hasKey ? Theme.success : Theme.warning)
                Text(main.gemini.hasKey ? (main.geminiSavedKeyLoaded
                    ? "Ключ сохранён в Связке ключей macOS. Значение скрыто."
                    : "Ключ действует только до закрытия приложения. Значение скрыто.")
                    : "Введите ключ или загрузите сохранённый из Связки ключей.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            if main.chat.hasDraft { Text("Перед сменой ключа завершите черновик или откройте новый чат.").foregroundStyle(Theme.warning) }
            Group {
                if !main.gemini.hasKey || geminiReplaceKey {
                    SecureField(main.gemini.hasKey ? "Новый API-ключ Gemini" : "Введите API-ключ Gemini", text: $geminiKey)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Только на этот сеанс") { configureGemini(save: false) }
                            .disabled(!GeminiProbe.isValidKey(geminiKey))
                        Button("Сохранить на Mac") { configureGemini(save: true) }
                            .disabled(!GeminiProbe.isValidKey(geminiKey))
                        if main.gemini.hasKey {
                            Button("Отмена") { geminiKey = ""; geminiReplaceKey = false }
                        }
                    }.font(.caption)
                } else {
                    Button("Заменить ключ…") { geminiReplaceKey = true }.font(.caption)
                }
                if !main.geminiSavedKeyLoaded {
                    Button("Загрузить сохранённый ключ") {
                        do {
                            guard try main.loadSavedGeminiCredential() else { geminiNotice = "Нет сохранённого ключа."; return }
                            main.chat.reset(); main.conversation = Conversation()
                            geminiKey = ""; geminiReplaceKey = false
                            geminiNotice = main.notice ?? "Ключ загружен."
                        } catch { geminiNotice = GeminiProbe.Issue.keychain.message }
                    }.font(.caption)
                    Button("Перенести ключ из предыдущей версии…") {
                        do {
                            guard let key = try GeminiKeychain().load() else { geminiNotice = "В старой версии нет сохранённого ключа."; return }
                            try main.configureGeminiCredential(key, save: true)
                            main.chat.reset(); main.conversation = Conversation()
                            geminiKey = ""; geminiReplaceKey = false
                            geminiNotice = main.notice ?? "Ключ скопирован в Связку этого профиля. Старая запись не удалена."
                        } catch { geminiNotice = GeminiProbe.Issue.keychain.message }
                    }.font(.caption).help("Чтение старого ключа и запись в новый отдельный профиль. Не удаляет исходную запись.")
                }
                Button("Удалить локальный ключ", role: .destructive) {
                    do { try main.clearGeminiCredential(); geminiNotice = "Ключ удалён на этом Mac." }
                    catch { geminiNotice = GeminiProbe.Issue.keychain.message }
                    main.chat.reset(); main.conversation = Conversation()
                    geminiKey = ""; geminiReplaceKey = false
                }.font(.caption)
            }.disabled(main.chat.hasDraft)
            if let space = main.workspace {
                Toggle("При запуске загружать сохранённый ключ Gemini", isOn: Binding(
                    get: { space.geminiLoadSavedKey }, set: main.setGeminiLoadKey
                )).help("Только локальная Связка ключей. Сохранённое подтверждение Free tier относится к этому ключу; при запуске никаких сетевых запросов.")
            }
            if let geminiNotice { Text(geminiNotice).font(.caption).foregroundStyle(Theme.secondary) }
            Text("Google может использовать данные Free tier для улучшения моделей. Вводите только вымышленные или неперсональные данные. При отправке Google получит вопрос, выбранные изображения, извлечённый текст и до 24 предыдущих доступных обычных пар реплик (недавних и относящихся к вопросу) в пределах бюджета запроса. Прошлые вложения и записи памяти MAIN не передаются. Приложение не может проверить биллинг.")
                .font(.callout).foregroundStyle(Theme.secondary)
            Toggle(main.geminiSavedKeyLoaded ? "Free tier без биллинга подтверждён для этого ключа"
                   : "Подтверждаю Free tier без биллинга на этот сеанс", isOn: Binding(
                get: { main.gemini.confirmed }, set: { value in
                    main.setGeminiFree(value)
                    geminiNotice = main.notice
                }
            )).disabled(!main.gemini.hasKey)
            if main.geminiSavedKeyLoaded {
                Text("Подтверждение сохраняется на Mac между запусками и сменами модели. Отзови его здесь, если включишь биллинг. MAIN не проверяет тариф автоматически. Новый ключ требует отдельного подтверждения.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            Text("Предпросмотр полного запроса: кнопка с глазом рядом с отправкой.")
                .font(.caption).foregroundStyle(Theme.secondary)
            Link("Проверить ключ и тариф в Google AI Studio ↗", destination: URL(string: "https://aistudio.google.com/api-keys")!)
            GeminiProxySettings(provider: main.gemini)
        }.disabled(main.locked || main.confidential || main.inLab)
    }

    private func configureGemini(save: Bool) {
        do {
            try main.configureGeminiCredential(geminiKey, save: save)
            main.chat.reset(); main.conversation = Conversation()
            geminiKey = ""; geminiReplaceKey = false
            geminiNotice = main.notice ?? (save ? "Ключ сохранён на Mac." : "Ключ загружен только на этот сеанс.")
        } catch { geminiNotice = GeminiProbe.Issue.keychain.message }
    }

    @ViewBuilder private var cloud: some View {
        if !plan.restored {
            Button("Повторить доступ к Связке ключей") { main.restore() }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if !plan.registrations.isEmpty {
                    Picker("Регистрация", selection: Binding(get: { plan.selected ?? -1 }, set: { index in
                        do {
                            main.workspace?.search.clear()
                            try plan.select(index < 0 ? nil : index)
                            main.conversation = Conversation()
                            main.chat.reset()
                            main.notice = nil
                            main.problem = nil
                            if plan.remembered { main.perform { try await plan.resumeIfAllowed() } }
                        } catch { main.problem = .safe(error) }
                    })) {
                        ForEach(plan.registrations, id: \.self) { i in Text("ChatGPT №\(i + 1)").tag(i) }
                        Text("Другой аккаунт").tag(-1)
                    }
                    .disabled(main.chat.hasDraft)
                    Text("Смена аккаунта очищает переписку. Сначала завершите черновик.").font(.caption).foregroundStyle(Theme.secondary)
                }
                HStack {
                    Label(plan.loggedIn ? "Вход выполнен" : "Нет активного сеанса",
                          systemImage: plan.loggedIn ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                    Spacer()
                    if plan.loggedIn { Button("Выйти…") { main.leave = true } }
                }
                if !plan.loggedIn || !plan.permitted {
                    Text("Для доступа к плану разрешите его использование в системном браузере. История и память ChatGPT не импортируются.")
                        .foregroundStyle(Theme.secondary)
                    Button("Continue with ChatGPT") { main.signIn() }.controlSize(.large).disabled(main.chat.hasDraft)
                } else {
                    Text("Используется общий лимит ChatGPT. Проверьте, что расход кредитов для приложений отключён. MAIN не видит эту настройку.")
                        .foregroundStyle(Theme.secondary)
                    Toggle("Я проверил настройки и разрешаю расход лимита плана", isOn: Binding(
                        get: { plan.confirmed }, set: { enabled in
                            if !enabled && plan.remembered { main.setRemember(false) }
                            plan.allowIncludedUsage(enabled)
                        }
                    ))
                    if plan.confirmed {
                        Toggle("Запомнить разрешение для этой регистрации на Mac", isOn: Binding(
                            get: { plan.remembered }, set: main.setRemember
                        ))
                        Text("При запуске загрузится каталог моделей. Сообщения отправляются только по вашей команде.")
                            .font(.caption).foregroundStyle(Theme.secondary)
                        if !plan.models.isEmpty {
                            Picker("Модель", selection: Binding(get: { plan.selectedModel?.slug ?? "" }, set: { slug in
                                if let model = plan.models.first(where: { $0.slug == slug }) {
                                    plan.choose(model)
                                    if plan.remembered { main.setRemember(true) }
                                }
                            })) {
                                ForEach(plan.models, id: \.slug) { item in Text(item.display_name).tag(item.slug) }
                            }
                            ModelReasoningControl(main: main, compact: false)
                            Text("Уровень применяется к обычному чату до смены модели или обновления каталога. Высокие уровни расходуют больше лимита плана; явный режим ограничен 16 384 выходными токенами, включая размышления. Плата дополнительно не включается MAIN.")
                                .font(.caption).foregroundStyle(Theme.secondary)
                        }
                        HStack {
                            Button(plan.models.isEmpty ? "Загрузить модели" : "Обновить модели") {
                                main.perform {
                                    try await plan.loadModels()
                                    main.report("model catalog loaded")
                                }
                            }
                        }
                    }
                }
                Link("Лимиты и кредиты в ChatGPT ↗", destination: Client.usageURL)
            }.disabled(main.busy)
            if main.authorizing {
                HStack {
                    Text("Ожидаю вход в браузере…")
                    Spacer()
                    Button("Отменить вход") { main.cancelSignIn() }
                }
            }
        }
    }
}
