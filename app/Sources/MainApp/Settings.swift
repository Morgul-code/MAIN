import SwiftUI
import MainCore

struct ProviderSettings: View {
    @Bindable var main: Client
    @State private var geminiOpen = false
    private var plan: PlanProvider { main.plan }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Провайдер").font(.title2.bold())
                Spacer()
                if main.busy { ProgressView().controlSize(.small) }
                Button("Готово") { main.settings = false }.keyboardShortcut(.defaultAction).disabled(main.busy)
            }
            Picker("Провайдер", selection: Binding(get: { main.mode }, set: main.change)) {
                ForEach(main.inLab ? [Mode.local, .demo] : [Mode.local, .cloud, .demo], id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }.labelsHidden().pickerStyle(.segmented).disabled(main.busy)
            switch main.mode {
            case .local:
                Label("\(main.local.capabilities.model) · Ollama", systemImage: "desktopcomputer").font(.headline)
                Text("Текст передаётся только на 127.0.0.1:11438. Облако Ollama отключено в сервере MAIN. Смена режима очищает диалог и останавливает запущенный приложением сервер.")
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
            }
            Text("Поиск по смыслу выполняется на Mac. Если доступна EmbeddingGemma, она обрабатывает запрос и записи с разрешением на локальный контекст. Для ChatGPT дополнительно требуется доступ текущей регистрации.")
                .font(.callout).foregroundStyle(Theme.secondary)
            if let error = main.problem {
                Label(error.message, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
            }
            if let notice = main.notice { Text(notice).foregroundStyle(Theme.accent) }
            Divider()
            if !main.inLab && !main.confidential {
                Button("Gemini · экспериментальные модели…") { geminiOpen = true }
                    .disabled(main.locked)
                Text("Отдельные вымышленные тесты. Не изменяет основной провайдер и не использует сведения MAIN.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            Text("По умолчанию переписка временная. Сохранённые вручную диалоги доступны на этом Mac.")
                .font(.callout).foregroundStyle(Theme.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(26).frame(width: 520).background(Theme.background)
        .interactiveDismissDisabled(main.busy)
        .sheet(isPresented: $geminiOpen) { GeminiProbeView(main: main) }
        .alert("Очистить текущий диалог?", isPresented: Binding(
            get: { main.pendingMode != nil }, set: { if !$0 { main.pendingMode = nil } }
        ), presenting: main.pendingMode) { choice in
            Button("Отмена", role: .cancel) {}
            Button("Переключить", role: .destructive) { main.apply(choice, remember: !main.pendingTemporary) }
        } message: { _ in
            Text("Переписка и черновик не переносятся между провайдерами.")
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
            Text("MAIN очистит текущий диалог, запросит отзыв сеанса и удалит локальные токены. Регистрация сохранится для повторного входа.")
        }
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
                    Text("Смена аккаунта очищает переписку и черновик.").font(.caption).foregroundStyle(Theme.secondary)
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
                    Button("Continue with ChatGPT") { main.signIn() }.controlSize(.large)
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
                        }
                        HStack {
                            Button(plan.models.isEmpty ? "Загрузить модели" : "Обновить модели") {
                                main.perform {
                                    try await plan.loadModels()
                                    main.report("model catalog loaded")
                                }
                            }
                            if plan.capabilities.ready && main.chat.exchanges.isEmpty && main.chat.draft.isEmpty {
                                Button("Отправить тест «Ответь словом Готово»") { main.checkPlan() }
                                    .help("Один запрос в пределах плана. Расход кредитов должен быть отключён.")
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
