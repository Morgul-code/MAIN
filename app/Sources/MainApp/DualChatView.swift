import AppKit
import SwiftUI
import MainCore

/// Two real, isolated conversations. An explicit local archive setting
/// can preserve ordinary histories/drafts across MAIN restarts.
struct DualChatView: View {
    let pair: DualChatPair
    let namespace: ProfileNamespace
    let embedded: Bool
    let onClose: (() -> Void)?
    let main: Client?
    @State private var pairVoice: PairVoiceController
    @State private var leftScroll = ChatScrollState()
    @State private var rightScroll = ChatScrollState()

    init(pair: DualChatPair, namespace: ProfileNamespace, referenceVoice: VoiceSession,
         main: Client? = nil, embedded: Bool = false, onClose: (() -> Void)? = nil) {
        self.pair = pair; self.namespace = namespace; self.embedded = embedded; self.onClose = onClose; self.main = main
        _pairVoice = State(initialValue: PairVoiceController(referenceVoice: referenceVoice))
    }
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var manualKeyOpen = false
    @State private var resetOpen = false
    @State private var notice: String?
    @State private var compactLane = "A"
    @State private var archiveNotice: String?
    @State private var disableArchiveOpen = false

    private var profileScope: UUID? {
        guard let main, !main.locked, !main.confidential, !main.inLab else { return nil }
        return main.workspace?.navigationIdentity
    }
    private var profileReady: Bool {
        guard let main else { return true }
        return !main.locked && !main.inLab && !main.confidential && pair.boundProfile == profileScope
    }
    private var storage: Workspace? {
        guard let main, let space = main.workspace, profileReady, !main.confidential, !main.inLab, !space.networked else { return nil }
        return space
    }
    private var usesGemini: Bool { pair.left.selected.isGemini || pair.right.selected.isGemini || pair.hasGeminiKey || pair.hasDeferredCloudHistory }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 9) {
                Image(systemName: "rectangle.split.2x1").font(.title2).foregroundStyle(Theme.accent)
                    .padding(8).background(Theme.control.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Рабочая пара").font(.headline)
                    Text("Независимые чаты · обмен через черновики")
                        .font(.caption2).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button { close() } label: { Label("К обычному чату", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                    .help("Остановить запросы и вернуться в MAIN; обычная переписка хранится согласно настройке ниже")
            }.padding(.horizontal, 12).padding(.vertical, 9)
            if profileReady && usesGemini { cloudConnection }
            if profileReady { archiveControls }
            HStack(spacing: 6) {
                Image(systemName: "info.circle").foregroundStyle(Theme.secondary)
                Text("Без основной памяти и операций · отдельный контекст каждой модели")
                    .font(.caption2).foregroundStyle(Theme.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }.padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            if profileReady {
            GeometryReader { geo in
                if geo.size.width >= 540 {
                    HStack(spacing: 0) {
                        DualChatLaneView(namespace: namespace, pair: pair, lane: pair.left, target: pair.right, voice: pairVoice, followScroll: leftScroll, onConfigureRouter: { try configureRouter($0, lane: pair.left) }, onReset: { saveArchive(removing: pair.left) })
                        Divider()
                        DualChatLaneView(namespace: namespace, pair: pair, lane: pair.right, target: pair.left, voice: pairVoice, followScroll: rightScroll, onConfigureRouter: { try configureRouter($0, lane: pair.right) }, onReset: { saveArchive(removing: pair.right) })
                    }
                } else {
                    VStack(spacing: 0) {
                        Picker("Панель", selection: $compactLane) {
                            Text("A · " + pair.left.selected.rawValue).tag("A")
                            Text("B · " + pair.right.selected.rawValue).tag("B")
                        }.pickerStyle(.segmented).padding(6)
                        if compactLane == "A" {
                            DualChatLaneView(namespace: namespace, pair: pair, lane: pair.left, target: pair.right, voice: pairVoice, followScroll: leftScroll, onConfigureRouter: { try configureRouter($0, lane: pair.left) }, onReset: { saveArchive(removing: pair.left) })
                        } else {
                            DualChatLaneView(namespace: namespace, pair: pair, lane: pair.right, target: pair.left, voice: pairVoice, followScroll: rightScroll, onConfigureRouter: { try configureRouter($0, lane: pair.right) }, onReset: { saveArchive(removing: pair.right) })
                        }
                    }
                }
            }.frame(maxHeight: .infinity)
            } else {
                VStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(archiveNotice ?? "Открываю независимые беседы текущего профиля…")
                        .font(.callout).foregroundStyle(Theme.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.background)
        .frame(minWidth: embedded ? 0 : 660, idealWidth: embedded ? nil : 1040,
               minHeight: embedded ? 0 : 540, idealHeight: embedded ? nil : 690)
        .modifier(PairVoiceLifecycle(controller: pairVoice))
        .task(id: profileScope) {
            guard main != nil else { return }
            pairVoice.stop()
            guard let profile = profileScope else { if pair.boundProfile != nil { pair.invalidateProfile() }; return }
            do {
                let current = main?.workspace
                try pair.bindProfile(profile, archive: current?.savedWorkPair(confidential: false))
                for lane in [pair.left, pair.right] {
                    lane.bindPassiveUsageDispatch { [weak main] meter in
                        guard let main, let space = main.workspace, !main.confidential,
                              !main.inLab, space.navigationIdentity == profile else { return }
                        main.bindPassiveUsage(meter)
                    }
                    lane.bindOpenRouterDispatch { [weak main] router in
                        guard let main, let space = main.workspace, !main.locked, !main.confidential,
                              !main.inLab, !space.networked, space.navigationIdentity == profile else { throw Failure.denied }
                        router.bindBudget(to: space, contour: .engineering, module: .engineering)
                    }
                }
                archiveNotice = nil
            } catch {
                archiveNotice = "Не удалось восстановить историю текущего профиля."
                return
            }
            while !Task.isCancelled {
                _ = saveArchive(quiet: true)
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            _ = saveArchive(quiet: true)
        }
        .onDisappear { pairVoice.stop(); pair.stopAll(); _ = saveArchive(quiet: true); key = "" }
        .confirmationDialog("Сбросить подключение Gemini и его чаты?", isPresented: $resetOpen, titleVisibility: .visible) {
            Button("Сбросить чаты Gemini в паре", role: .destructive) {
                if pairVoice.activeLane?.selected.isGemini == true { pairVoice.stop() }
                guard saveArchive(excludingGemini: true) else { return }
                pair.resetGemini()
                notice = "Чаты Gemini и локальная копия его ключа в рабочей паре очищены."
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Удалятся Gemini-диалоги и черновики обеих панелей, включая их сохранённые копии. OpenRouter, локальные чаты и ключ в Связке ключей не изменятся.")
        }
    }

    private func close() {
        pairVoice.stop(); pair.stopAll(); key = ""
        guard saveArchive() else { return }
        if let onClose { onClose() } else { dismiss() }
    }

    private func configure(_ value: String) throws {
        if let space = storage {
            let authorization = try space.workPairGeminiAuthorization(value, confidential: false)
            try pair.configureGemini(authorization)
        } else { try pair.configureGemini(value) }
        _ = saveArchive(quiet: true)
    }

    private func configureRouter(_ value: String, lane: DualChatLane) throws {
        if let space = storage {
            let authorization = try space.workPairOpenRouterAuthorization(value, lane: lane.label, confidential: false)
            try pair.configureOpenRouter(authorization, lane: lane)
        } else { try lane.configureOpenRouter(value) }
        _ = saveArchive(quiet: true)
    }

    private func keyError(_ error: Error) -> String {
        if (error as? Failure) == .identity, pair.hasDeferredCloudHistory {
            return "Архив облачных чатов связан с другим ключом. Подключите прежний ключ или явно сбросьте сохранённые облачные чаты."
        }
        return Failure.safe(error).message
    }

    /// Checkpoint every few seconds, on deliberate close and before deleting
    /// any saved session. Only explicit opt-in permits the encrypted write.
    @discardableResult private func saveArchive(quiet: Bool = false, excludingCloud: Bool = false, excludingGemini: Bool = false,
                                                  removing lane: DualChatLane? = nil) -> Bool {
        guard let space = storage, space.workPairPersistenceEnabled else { return true }
        guard !space.busy, space.approval == nil, pair.boundProfile == space.navigationIdentity else {
            if !quiet { archiveNotice = "Сначала дождитесь окончания локальной операции. Архив пока не изменён." }
            return false
        }
        do {
            let item = try pair.checkpoint(profile: space.navigationIdentity, excludingCloud: excludingCloud, excludingGemini: excludingGemini, removing: lane)
            try space.saveWorkPair(item.archive, profile: space.navigationIdentity, confidential: false)
            let message = item.omitted == 0 ? "Обычные чаты и черновики сохраняются только на Mac."
                : "Сохранено только допустимое содержимое. Не перенесено реплик/черновиков: \(item.omitted) (секреты, защищённые данные, незавершённые ответы или лимит)."
            if archiveNotice != message { archiveNotice = message }
            return true
        } catch {
            let message = "Не удалось обновить защищённую копию. Последний сохранённый архив не заменён."
            if archiveNotice != message { archiveNotice = message }
            return false
        }
    }

    private var archiveControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let space = storage {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield").foregroundStyle(Theme.accent)
                    if space.workPairPersistenceEnabled {
                        Text("Локальный архив · 30 дней").font(.caption.weight(.semibold))
                        Button("Сохранить сейчас") { _ = saveArchive() }.disabled(space.busy || space.approval != nil)
                        Button("Отключить…") { disableArchiveOpen = true }
                            .disabled(space.busy || space.approval != nil)
                            .confirmationDialog("Отключить архив и удалить сохранённые копии?", isPresented: $disableArchiveOpen) {
                                Button("Отключить и удалить копии", role: .destructive) {
                                    do {
                                        try space.setWorkPairPersistence(false, confidential: false)
                                        pair.forgetDeferredArchive()
                                        archiveNotice = "Сохранённая копия удалена. Текущая переписка в памяти приложения остаётся."
                                    } catch { archiveNotice = "Не удалось удалить сохранённые копии." }
                                }
                                Button("Отмена", role: .cancel) {}
                            } message: { Text("Автоматическое сохранение прекратится. Чаты в других разделах MAIN и ключи не изменятся.") }
                    } else {
                        Text("История только до выхода из MAIN.").font(.caption)
                        Button("Включить сохранение на Mac") {
                            do {
                                try space.setWorkPairPersistence(true, confidential: false)
                                _ = saveArchive()
                            } catch { archiveNotice = "Не удалось включить локальное сохранение." }
                        }.buttonStyle(.bordered).disabled(space.busy || space.approval != nil)
                    }
                    Spacer(minLength: 0)
                }.controlSize(.small)
                Text("Локальные, Gemini- и OpenRouter-чаты отдельно для обеих панелей. Облачные архивы открываются только прежним ключом. Секреты, вложения, локальные операции и незавершённые ответы не сохраняются.")
                    .font(.caption2).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("В текущем режиме локальный архив недоступен. Переписка остаётся в памяти приложения.")
                    .font(.caption2).foregroundStyle(Theme.secondary)
            }
            if let archiveNotice {
                Text(verbatim: archiveNotice).font(.caption2).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.horizontal, 12).padding(.vertical, 6).background(Theme.rail)
    }

    private var cloudConnection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Circle().fill(pair.geminiConfirmed ? Color.green : Theme.warning).frame(width: 7, height: 7)
                Text(pair.geminiConfirmed ? "Gemini · Free tier" : "Gemini").font(.caption.weight(.semibold))
                if !pair.hasGeminiKey {
                    Button("Из Связки ключей") {
                        do {
                            guard let stored = try GeminiKeychain(namespace: namespace).load() else {
                                notice = "Сохранённого ключа нет. Подключите Gemini в настройках или введите ключ для этой пары."
                                return
                            }
                            try configure(stored); notice = nil
                        } catch { notice = keyError(error) }
                    }.disabled(pair.busy)
                    Button { manualKeyOpen = true } label: { Image(systemName: "key") }
                        .help("Ввести ключ только для рабочей пары").disabled(pair.busy)
                        .popover(isPresented: $manualKeyOpen) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Ключ Gemini · только для этой пары").font(.headline)
                                SecureField("API-ключ", text: $key).textFieldStyle(.roundedBorder)
                                Button("Применить") {
                                    do { try configure(key); key = ""; manualKeyOpen = false; notice = nil }
                                    catch { notice = keyError(error) }
                                }.buttonStyle(.borderedProminent).disabled(!GeminiProbe.isValidKey(key) || pair.busy)
                            }.padding(14).frame(width: 300).onDisappear { key = "" }
                        }
                } else if !pair.geminiConfirmed {
                    Button("Подтверждаю Free tier") { pair.allowGeminiFree(true); notice = nil }
                        .buttonStyle(.borderedProminent).disabled(pair.busy)
                }
                Spacer(minLength: 0)
                if pair.hasGeminiKey {
                    Menu {
                        if pair.geminiConfirmed {
                            Button("Отозвать согласие") {
                                if pairVoice.activeLane?.selected.isGemini == true { pairVoice.stop() }
                                pair.allowGeminiFree(false)
                            }
                        }
                        Button("Сменить ключ (сбросить облачные чаты)…", role: .destructive) {
                            resetOpen = true
                        }.disabled(pair.busy)
                        Link("Проверить тариф", destination: URL(string: "https://aistudio.google.com/api-keys")!)
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help("Подключение Gemini для обеих панелей")
                } else {
                    if pair.hasDeferredCloudHistory {
                        Button("Сбросить сохранённые чаты…", role: .destructive) { resetOpen = true }
                            .disabled(pair.busy)
                    }
                    Link("Тариф и ключ", destination: URL(string: "https://aistudio.google.com/api-keys")!).font(.caption2)
                }
            }.controlSize(.small)
            if pair.hasDeferredCloudHistory {
                Text("Для восстановления облачных чатов подключите тот же ключ Gemini. Согласие Free tier будет отдельным; запросы пока не отправляются.")
                    .font(.caption2).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
            }
            if !pair.geminiConfirmed {
                Text("Одно согласие на обе панели этого аккаунта: без биллинга, только неперсональные данные. Google может использовать текст. MAIN не проверяет тариф.")
                    .font(.caption2).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Общий ключ, независимая история. Send отправляет текущий чат в Google; не вводите личные данные.")
                    .font(.caption2).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            if let notice {
                Text(verbatim: notice).font(.caption2).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.horizontal, 12).padding(.vertical, 6).background(Theme.panel.opacity(0.5))
    }
}

private struct DualChatLaneView: View {
    let namespace: ProfileNamespace
    let pair: DualChatPair
    @Bindable var lane: DualChatLane
    let target: DualChatLane
    let voice: PairVoiceController
    let followScroll: ChatScrollState
    let onConfigureRouter: (String) throws -> Void
    let onReset: () -> Bool
    @State private var message: String?
    @State private var refreshing: Task<Void, Never>?
    @State private var resetPrompt = false
    @State private var resetRouterPrompt = false

    private var chat: Dialogue { lane.dialogue }
    private var colour: Color { lane.label == "A" ? Theme.accent : Theme.signal }
    private var deferred: Bool { (lane.selected.isGemini && pair.hasDeferredCloudHistory) ||
        (lane.selected == .openRouter && lane.hasDeferredRouterHistory) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            connection
            Divider()
            history
            composer
        }
        .padding(9)
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(lane.label == "A" ? Theme.rail.opacity(0.36) : Theme.panel.opacity(0.22))
        .onChange(of: lane.selected) { message = nil }
        .onDisappear { voice.stop(lane: lane); refreshing?.cancel(); refreshing = nil }
        .alert("Очистить этот чат?", isPresented: $resetPrompt) {
            Button("Отмена", role: .cancel) {}
            Button("Очистить", role: .destructive) {
                voice.stop(lane: lane)
                guard onReset() else { message = "Не удалось удалить сохранённую копию. Чат не очищен."; return }
                lane.resetSelected(); message = nil
            }
        } message: {
            Text("Удалятся только реплики и черновик выбранной модели в панели \(lane.label). Другие панели и модели не изменятся.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(lane.label)
                    .font(.caption.weight(.heavy)).foregroundStyle(Theme.background)
                    .frame(width: 26, height: 26).background(colour, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Панель \(lane.label)")
                Text("Чат \(lane.label)").font(.headline)
                Spacer(minLength: 3)
                Button { copyTranscript() } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.bordered)
                    .disabled(chat.exchanges.isEmpty && !chat.hasDraft)
                    .help("Копировать весь диалог этой панели")
                    .accessibilityLabel("Копировать чат панели \(lane.label)")
                Menu {
                    Button { copyTranscript() } label: { Label("Копировать этот чат", systemImage: "doc.on.doc") }
                        .disabled(chat.exchanges.isEmpty && !chat.hasDraft)
                    Button(role: .destructive) { resetPrompt = true } label: { Label("Очистить этот чат", systemImage: "trash") }
                        .disabled(lane.busy || (chat.exchanges.isEmpty && !chat.hasDraft))
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Действия панели \(lane.label)")
            }
            Picker("Модель панели \(lane.label)", selection: Binding(
                get: { lane.selected }, set: { voice.stop(lane: lane); _ = lane.choose($0) }
            )) {
                ForEach(DualChatModel.allCases) { model in Text(model.rawValue).tag(model) }
            }.labelsHidden().pickerStyle(.menu).disabled(lane.busy)
                .accessibilityLabel("Модель панели \(lane.label)")
            HStack(spacing: 6) {
                Circle().fill(chat.provider.capabilities.ready && (lane.selected != .openRouter || lane.routerSelectionReady) ? Color.green : Theme.warning).frame(width: 7, height: 7)
                Text(lane.selected == .openRouter ? "OpenRouter · только Free" : lane.selected.isGemini ? "Gemini · внешний сервис" : "Ollama · только Mac")
                    .font(.caption).foregroundStyle(Theme.secondary)
                Spacer(minLength: 0)
                Text("\(chat.exchanges.filter { $0.state == .complete }.count) ответов")
                    .font(.caption2).foregroundStyle(Theme.secondary)
            }
        }
    }

    @ViewBuilder private var connection: some View {
        if let router = lane.openRouter {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    if !router.hasKey {
                        Button("Подключить сохранённый ключ") {
                            do {
                                guard let key = try OpenRouterKeychain(namespace: namespace).load() else {
                                    message = "Сначала сохраните OpenRouter API-ключ в настройках MAIN."; return
                                }
                                try onConfigureRouter(key); message = nil
                            } catch {
                                message = (error as? Failure) == .identity
                                    ? "Архив связан с прежним ключом этой панели. Подключите тот же ключ или явно удалите архив."
                                    : "Не удалось подключить сохранённый ключ."
                            }
                        }.disabled(lane.busy)
                    } else {
                        Button(router.connected ? "Обновить Free" : "Проверить Free") {
                            refreshing?.cancel()
                            refreshing = Task { @MainActor in
                                do { try await lane.refreshOpenRouter(); message = nil }
                                catch is CancellationError { return }
                                catch { message = Failure.safe(error).message }
                            }
                        }.disabled(lane.busy)
                        Button { resetRouterPrompt = true } label: { Image(systemName: "key.slash") }
                            .help("Отключить ключ и очистить только OpenRouter-чат этой панели")
                            .disabled(lane.busy)
                    }
                    if lane.hasDeferredRouterHistory {
                        Button("Удалить архив…") { resetRouterPrompt = true }
                            .disabled(lane.busy)
                    }
                    Spacer(minLength: 0)
                    if lane.checking { ProgressView().controlSize(.small) }
                }.controlSize(.small)
                if router.connected {
                    Picker("Бесплатная модель", selection: Binding(
                        get: { lane.preferredRouterModelID ?? router.selectedModelID },
                        set: { id in
                            voice.stop(lane: lane)
                            do { try lane.chooseOpenRouter(id); message = nil }
                            catch { message = "Перед сменой модели очистите этот чат. Выбирайте только проверенные бесплатные модели." }
                        })) {
                            if let preferred = lane.preferredRouterModelID, !router.models.contains(where: { $0.id == preferred }) {
                                Text(preferred + " · не подтверждена").tag(preferred)
                            }
                            ForEach(router.models) { model in Text(model.name + " · " + model.id).tag(model.id) }
                        }.controlSize(.small).disabled(lane.busy || router.catalogNeedsRefresh || !chat.exchanges.isEmpty || chat.hasDraft)
                }
                if !lane.openRouterDispatchBound {
                    Text("Инженерный бюджет не подключён. Отправка отключена.")
                        .font(.caption2).foregroundStyle(Theme.warning)
                }
                if let issue = router.lastIssue { Text(issue).font(.caption2).foregroundStyle(Theme.warning) }
                if lane.hasDeferredRouterHistory {
                    Text("Локальный архив ожидает прежнего ключа. По сети ничего не отправлено.")
                        .font(.caption2).foregroundStyle(Theme.warning)
                } else if router.hasKey && !lane.routerSelectionReady {
                    Text("История открыта, но прежняя модель ещё не подтверждена. Проверьте бесплатный каталог; если модель недоступна, скопируйте нужное и очистите чат для выбора другой.")
                        .font(.caption2).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
                }
                Text("Только неперсональный текст. При включённом локальном архиве история и черновик сохраняются отдельно для этой панели. Для смены конкретной модели очистите чат.")
                    .font(.caption2).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }.confirmationDialog("Отключить OpenRouter и очистить этот чат?", isPresented: $resetRouterPrompt) {
                Button("Отключить и очистить", role: .destructive) {
                    voice.stop(lane: lane)
                    guard onReset() else { message = "Не удалось удалить сохранённую копию. Чат не очищен."; return }
                    lane.resetOpenRouter()
                }
                Button("Отмена", role: .cancel) {}
            } message: { Text("Ключ основной настройки и другая панель не изменятся.") }
        } else if let local = lane.local {
            HStack(spacing: 6) {
                if lane.checking { ProgressView().controlSize(.small) }
                if !local.capabilities.ready {
                    Text("Проверьте установку выбранной модели.")
                        .font(.caption2).foregroundStyle(Theme.warning)
                } else {
                    Text("Модель подключена").font(.caption2).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
                Button("Проверить") {
                    refreshing?.cancel()
                    refreshing = Task { @MainActor in
                        do {
                            try await lane.checkLocal { try await Runtime.shared.start() }
                            message = nil
                        } catch is CancellationError {
                            return
                        } catch {
                            message = Failure.safe(error).message
                        }
                    }
                }
                .controlSize(.small)
                .disabled(lane.busy || pair.left.checking || pair.right.checking)
            }
        }
    }

    private var history: some View {
        ChatFollowScroll(scroll: followScroll, conversationID: chat.conversationID,
                         lastTurnID: chat.exchanges.last?.id) {
                LazyVStack(alignment: .leading, spacing: 13) {
                    if chat.exchanges.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.title2).foregroundStyle(colour.opacity(0.75))
                            Text("Независимый чат").font(.headline)
                            Text("Задайте этой модели вопрос или передайте ответ соседней модели. Можно переключаться между моделями и возвращаться к своим репликам.")
                                .font(.callout).foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }.padding(.vertical, 16)
                    }
                    ForEach(chat.exchanges) { item in
                        messageCard(item)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: .infinity)
    }

    private func messageCard(_ item: Exchange) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("ВЫ").font(.caption2.bold()).foregroundStyle(Theme.secondary)
                    Spacer()
                    Button { copy(item.prompt) } label: { Image(systemName: "doc.on.doc").font(.caption) }
                        .buttonStyle(.plain).help("Копировать вопрос")
                        .accessibilityLabel("Копировать вопрос панели \(lane.label)")
                }
                Text(verbatim: item.prompt).textSelection(.enabled).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 11))
            HStack(spacing: 5) {
                Text(item.localOperation ? "НА MAC" : item.modelLabel ?? lane.selected.rawValue)
                    .font(.caption2.bold()).foregroundStyle(colour)
                Spacer()
                if !item.answer.isEmpty {
                    if item.state == .complete && !item.withheld {
                        Button { voice.read(item, in: lane) } label: { Image(systemName: "speaker.wave.2").font(.caption) }
                            .buttonStyle(.plain).help("Озвучить ответ")
                            .disabled(!voice.canUse(lane))
                            .accessibilityLabel("Озвучить ответ панели \(lane.label)")
                    }
                    Button { copy(item.answer) } label: { Image(systemName: "doc.on.doc").font(.caption) }
                        .buttonStyle(.plain).help("Копировать ответ")
                        .accessibilityLabel("Копировать ответ панели \(lane.label)")
                }
            }
            if !item.answer.isEmpty {
                if item.localOperation {
                    Text(verbatim: item.answer).textSelection(.enabled).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } else { ReadableAnswer(source: item.answer).font(.callout) }
            }
            switch item.state {
            case .streaming:
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("Ожидаю ответ…").font(.caption).foregroundStyle(Theme.secondary)
                }
            case .complete:
                if !item.localOperation && !item.withheld && item.contextCount == 0 && !item.answer.isEmpty {
                    Button {
                        do {
                            try pair.transfer(from: lane, answerID: item.id)
                            message = "Ответ добавлен в черновик \(target.label). Проверьте его и отправьте вручную."
                        } catch { message = (error as? DualChatPair.TransferIssue)?.errorDescription ?? "Не удалось передать ответ." }
                    } label: {
                        Label("В черновик \(target.label)", systemImage: lane.label == "A" ? "arrow.right" : "arrow.left")
                            .font(.caption.weight(.medium))
                    }.buttonStyle(.bordered).controlSize(.small).tint(colour)
                        .disabled(target.busy)
                        .help("Передать только этот завершённый ответ. Запрос модели не отправляется.")
                }
            case .failed(let issue):
                Text(issue.message).font(.caption).foregroundStyle(Theme.warning)
                Button("Вернуть вопрос") { chat.draft = item.prompt }
                    .buttonStyle(.link).font(.caption)
                    .disabled(chat.hasDraft || lane.busy)
            }
        }
        .padding(.bottom, 7)
    }

    private var composer: some View {
        @Bindable var session = lane.dialogue
        return VStack(alignment: .leading, spacing: 7) {
            if let message {
                HStack(alignment: .top) {
                    Text(verbatim: message).font(.caption).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { self.message = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Закрыть сообщение")
                }
            }
            if deferred {
                Text("Сохранённые облачные реплики и черновик ожидают подключения прежнего ключа.")
                    .font(.caption2).foregroundStyle(Theme.warning)
            }
            TextEditor(text: $session.draft)
                .font(.callout)
                .scrollContentBackground(.hidden)
                .padding(5)
                .frame(minHeight: 62, idealHeight: 85, maxHeight: 112)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.stroke))
                .accessibilityLabel("Черновик панели \(lane.label)")
                .disabled(deferred)
            PairVoiceControls(controller: voice, lane: lane).disabled(deferred)
            HStack {
                Text("\(chat.draft.count) / 4 000")
                    .font(.caption2).foregroundStyle(chat.draft.count > 4000 ? Theme.warning : Theme.secondary)
                Spacer()
                if chat.streaming {
                    Button { voice.stop(lane: lane); lane.stop() } label: { Label("Стоп", systemImage: "stop.circle") }
                        .buttonStyle(.bordered)
                } else {
                    Button {
                        do { message = nil; try voice.sendDraft(in: lane) }
                        catch { message = Failure.safe(error).message }
                    } label: { Label("Отправить", systemImage: "arrow.up") }
                        .buttonStyle(.borderedProminent).tint(Theme.control)
                        .disabled(deferred || !lane.canDispatch || lane.busy || voice.capturing(in: lane))
                        .accessibilityLabel("Отправить в панель \(lane.label)")
                }
            }.controlSize(.small)
        }
    }

    private func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        message = "Скопировано."
    }

    private func copyTranscript() {
        let body = chat.transcript
        let current = chat.hasDraft ? "\n\nЧерновик:\n" + chat.draft : ""
        copy("Панель \(lane.label) · \(lane.selected.rawValue)\n\n" + body + current)
    }
}
