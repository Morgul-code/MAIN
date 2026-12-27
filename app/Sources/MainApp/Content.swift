import SwiftUI
import AppKit
import MainCore
import MainDomain

struct Content: View {
    @Bindable var main: Client
    @Environment(\.dismissWindow) private var dismissWindow
    @FocusState private var focused: Bool
    @State private var copied = false
    @State private var workPair = DualChatPair()
    @State private var mainScroll = ChatScrollState()
    @State private var reviewedContextOpen = false
    private var chat: Dialogue { main.chat }
    private var status: Capabilities { chat.provider.capabilities }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                if !main.workPairOpen || main.libraryOpen || geo.size.width >= 900 {
                    ChatRail(main: main)
                        .frame(width: geo.size.width < 850 ? 188 : 232)
                    Divider()
                }
                if main.libraryOpen, let space = main.workspace {
                    LibraryView(main: main, panel: main.panel, space: space)
                } else if main.workPairOpen && !main.confidential && !main.inLab {
                    DualChatView(pair: workPair, namespace: main.profileNamespace, referenceVoice: main.voice, main: main, embedded: true, onClose: {
                        workPair.stopAll(); main.workPairOpen = false; focused = true
                    })
                } else {
                    room
                }
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .onChange(of: main.workspace?.navigationIdentity) { _, id in if workPair.boundProfile != id { workPair.invalidateProfile() } }
        .dismissalConfirmationDialog("Закрыть MAIN? Несохранённые черновики будут очищены; сохранённая рабочая пара остаётся в локальном архиве.", shouldPresent: chat.hasDraft || main.panel.editing || workPair.occupied) {
            Button("Закрыть без сохранения", role: .destructive) {
                main.interrupt()
                workPair.stopAll()
                chat.reset()
                main.panel.select(nil)
                dismissWindow(id: "main")
            }
            Button("Продолжить работу", role: .cancel) {}
        }
        .sheet(isPresented: $reviewedContextOpen) {
            if let space = main.workspace, let scope = chat.reviewedContextScope(profile: space.navigationIdentity) {
                ReviewedContextView(main: main, space: space, scope: scope)
            }
        }
        .sheet(isPresented: $main.commandHelpOpen) { CommandHelpView() }
        .sheet(isPresented: $main.commandPaletteOpen) { CommandPaletteView(main: main) }
        .sheet(item: $main.calendarChatDraft) { request in
            if let space = main.workspace { CalendarReadView(main: main, space: space, chatRequest: request) }
        }
        .sheet(isPresented: $main.gmailDirectOpen) { GmailView(main: main) }
        .sheet(isPresented: $main.calendarDirectOpen) {
            if let space = main.workspace { CalendarReadView(main: main, space: space) }
        }
        .sheet(item: $main.agentMissionRequest) { request in
            if let space = main.workspace { AgentMissionView(main: main, space: space, request: request) }
        }
        .sheet(item: $main.agentServiceReadRequest) { request in
            if let space = main.workspace {
                AgentServiceReadView(main: main, space: space, request: request,
                    storedGrants: { space.agentServiceReadGrants },
                    changeGrant: { source, grant in try space.setAgentServiceReadGrant(source, grant: grant) })
            }
        }
        .sheet(isPresented: $main.localImageOpen, onDismiss: { main.imagePrompt = "" }) { LocalImagePreviewView(prompt: main.imagePrompt) }
        .sheet(isPresented: $main.cloudflareImageOpen, onDismiss: { main.imagePrompt = "" }) { CloudflareImagePreviewView(main: main, prompt: main.imagePrompt) }
        .sheet(isPresented: $main.driveMetadataOpen) { DriveMetadataView(main: main) }
        .sheet(item: $main.agentServiceWriteRequest) { request in
            if let space = main.workspace { AgentServiceWriteView(main: main, space: space, request: request) }
        }
        .sheet(isPresented: $main.cloudflarePreviewOpen) { CloudflarePreviewView(main: main) }
        .sheet(item: $main.thoughtInboxRequest) { request in
            if let space = main.workspace { ThoughtInboxView(main: main, space: space, request: request) }
        }
        .modifier(AutomationHeartbeat(main: main))
        .sheet(isPresented: $main.voiceSettings) { VoiceSettings(voice: main.voice) }
        .sheet(isPresented: $main.historyOpen) {
            if let space = main.workspace { ArchiveView(main: main, space: space) }
        }
        .sheet(isPresented: $main.settings) { ProviderSettings(main: main) }
        .sheet(item: $main.geminiApproval) { preview in
            VStack(alignment: .leading, spacing: 14) {
                Text("Отправить в " + preview.model.title + "?").font(.title2.bold())
                Text("Google получит текст запроса с историей и выбранные вложения. Нажмите на вложение для проверки содержимого. Free tier может использовать их для улучшения моделей. Проверьте отсутствие личных данных и секретов.")
                    .foregroundStyle(Theme.secondary)
                ScrollView {
                    AttachmentStrip(files: preview.files)
                    Text(verbatim: preview.prompt).font(.callout.monospaced())
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 350).padding(10).background(Theme.panel)
                HStack {
                    Button("Отмена") { main.cancelGeminiApproval() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Подтверждаю · отправить Gemini") { main.sendGeminiApproved(preview) }
                }
            }.padding(24).frame(width: 590, height: 475).background(Theme.background)
            .onDisappear { if main.geminiApproval == preview { main.cancelGeminiApproval() } }
        }
        .sheet(isPresented: $main.confirming) {
            if let space = main.workspace, let approval = space.approval {
                ReviewView(main: main, space: space, approval: approval)
            }
        }
        .alert("Создать тестовую задачу?", isPresented: Binding(
            get: { main.pendingAction != nil }, set: { if !$0 { main.pendingAction = nil } }
        ), presenting: main.pendingAction) { approval in
            Button("Отмена", role: .cancel) { main.denyTask() }
            Button("Создать на Mac") { main.confirmTask(approval) }
        } message: { approval in
            Text("«" + approval.payload.title + "»\n\nПо вашей команде MAIN сохранит одну запись в private/test-task.json. Без сети и оплаты. Подтверждение действует минуту.")
        }
        .alert("Закрыть несохранённый диалог?", isPresented: $main.newChat) {
            Button("Отмена", role: .cancel) {}
            Button("Начать заново", role: .destructive) { main.switchChat(allowDiscard: true); focused = true }
        } message: { Text("Временный кэш недоступен в приватном или демонстрационном режиме и без открытого профиля. Черновик и реплики будут очищены. Сохранённые обычные чаты останутся на Mac.") }
        .onChange(of: main.libraryOpen) {
            main.voice.stop()
            if !main.libraryOpen { main.panel.switchTo(.memories); focused = true }
        }
        .onChange(of: main.confirming) { if main.confirming { main.voice.stop() } }
        .onAppear { focused = true }
        .onChange(of: main.voice.phase) {
            if main.voice.phase == .idle && main.voice.preview { focused = true }
        }
        .onChange(of: chat.draft) {
            if chat.draft.isEmpty { main.voice.clearPreview() }
            else { main.voiceConsent = false }
        }
        .onChange(of: chat.conversationID) { main.voice.stop(); main.voice.clearPreview(); focused = true }
        .onChange(of: main.settings) { if !main.settings { focused = true } }
    }

    private var room: some View {
        VStack(spacing: 0) {
            header
            Divider()
            FocusView(main: main, compact: true).padding(.horizontal, 18)
            if chat.exchanges.isEmpty { welcome } else { history }
            if let message = main.actionMessage ?? main.memoryIssue {
                HStack {
                    Text(verbatim: message).textSelection(.enabled).lineLimit(4).help(message)
                    Spacer()
                    Button { if main.actionMessage != nil { main.actionMessage = nil } else { main.memoryIssue = nil } } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).help("Скрыть")
                }.foregroundStyle(Theme.warning).padding(.horizontal, 22)
            }
            if let staged = chat.reviewedContextDraft {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Проверенный контекст · " + staged.scope.mode.rawValue + " · " + staged.scope.model, systemImage: "lock.shield")
                        .font(.caption.weight(.medium)).foregroundStyle(Theme.accent)
                    ScrollView {
                        Text(verbatim: staged.payload).font(.callout.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 140)
                    HStack {
                        Button("Удалить черновик") { chat.discardReviewedContext() }
                        Spacer()
                        Button("Отправить проверенный текст") { send() }.buttonStyle(.borderedProminent)
                            .disabled(!main.canSubmit)
                    }
                }.padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 18).padding(.bottom, 18)
            } else { composer }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { CyberBackdrop() }
        .modifier(AttachmentInput(main: main))
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: main.archive.first(where: { $0.id == chat.conversationID })?.displayTitle ??
                     chat.exchanges.first?.prompt ?? "Новый чат")
                    .font(.headline).lineLimit(1)
                Text(copied ? "Скопировано" : main.confidential ? "Приватный режим" : main.mode == .demo ? "Диагностика" :
                     main.busy ? "Подключение…" : status.ready ? status.model : "Нет подключения")
                    .foregroundStyle(Theme.secondary).font(.caption).lineLimit(1)
            }
            Spacer()
            Menu {
                ForEach(LocalProvider.Model.allCases) { model in
                    Button { main.chooseLocal(model) } label: {
                        if main.mode == .local && main.local.model == model {
                            Label(model.title, systemImage: "checkmark")
                        } else { Text(model.title) }
                    }
                }
                if !main.inLab && !main.confidential {
                    Button("ChatGPT") { main.change(to: .cloud); main.openSettings() }
                    Button("OpenRouter · бесплатные") { main.change(to: .openrouter); main.openSettings() }
                    Divider()
                    ForEach(GeminiProbe.Model.allCases) { model in
                        Button {
                            main.chooseGemini(model)
                        } label: {
                            if main.mode == .gemini && main.gemini.model == model {
                                Label(model.title, systemImage: "checkmark")
                            } else { Text(model.title) }
                        }
                    }
                }
                Button("Модели и голос…") { main.openSettings() }
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(status.ready && main.mode != .demo ? Theme.accent : Theme.warning)
                        .frame(width: 7, height: 7)
                    Text(main.mode.rawValue).fontWeight(.medium)
                    Image(systemName: "chevron.down").font(.caption2)
                }.padding(.horizontal, 12).frame(height: 34)
                    .background(Color.white.opacity(0.055), in: Capsule())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(main.locked || main.confidential).help("Выбрать модель")
            Button { copyText(chat.transcript) } label: {
                ViewThatFits(in: .horizontal) {
                    Label("Копировать чат", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .fixedSize()
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
            }
            .buttonStyle(PlanActionStyle())
            .controlSize(.regular)
            .disabled(main.locked || chat.exchanges.isEmpty)
            .help("Копировать весь текущий диалог, включая ваши реплики и ответы моделей")
            .accessibilityLabel("Копировать весь текущий чат")
            Menu {
                Button("Разделить экран") { main.openWorkPair() }.disabled(main.confidential || main.inLab || main.locked)
                Button("Копировать весь чат") { copyText(chat.transcript) }.disabled(main.locked || chat.exchanges.isEmpty)
            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Рабочая пара и копирование")
                .help("Рабочая пара и копирование")
            Button { main.showCommandHelp() } label: { Image(systemName: "questionmark") }
                .buttonStyle(RoundButton()).help("Примеры диалогов и команд MAIN")
                .disabled(main.locked).accessibilityLabel("Команды")
            Button { main.togglePrivate() } label: {
                Image(systemName: main.confidential ? "lock.shield.fill" : "lock.shield")
            }.buttonStyle(RoundButton(highlighted: main.confidential))
                .disabled(main.locked || !chat.exchanges.isEmpty || chat.hasDraft)
                .help("Приватный чат на Mac без архива. Доступно в пустом чате.")
                .accessibilityLabel("Приватный режим")
        }.padding(.horizontal, 18).frame(height: 62)
    }

    private var welcome: some View {
        ScrollView {
            VStack(spacing: 14) {
                Mark().frame(width: 64).shadow(color: Theme.accent.opacity(0.45), radius: 16)
                Text(main.searching ? "Ищу в памяти…" : main.busy ? "Подключаюсь…" : "С чего начнём?")
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                Text(welcomeText).font(.system(size: 14)).foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 430).fixedSize(horizontal: false, vertical: true)
                if !main.busy {
                    if !status.ready {
                        Button("Настроить модель") { main.openSettings() }.controlSize(.large)
                    }
                    HStack(spacing: 8) {
                        suggestion("calendar", "План дня", "Что сегодня делать?")
                        suggestion("checklist", "Задача", "Создай задачу ")
                        suggestion("bookmark", "Память", "Запомни: ")
                    }.padding(.top, 6)
                }
            }.frame(maxWidth: .infinity).padding(18)
        }.defaultScrollAnchor(.center, for: .alignment)
    }

    private var welcomeText: String {
        if main.searching { return "При первом поиске создаётся локальный индекс. Для отмены нажмите Esc." }
        if main.busy { return "Подключаюсь к локальному серверу." }
        if !status.ready {
            if main.mode == .cloud && !main.plan.loggedIn { return "Войдите через ChatGPT или выберите локальную модель." }
            return "Модель недоступна. План, задачи и память можно открыть на Mac."
        }
        switch main.mode {
        case .local: return "Модель работает на этом Mac. Переписка остаётся здесь."
        case .demo: return "Демо без ИИ. Ответы подготовлены заранее."
        case .cloud: return "Запросы отправляются в OpenAI и используют лимит ChatGPT."
        case .gemini: return "Gemini получит вопрос, выбранные вложения и до 24 предыдущих доступных пар реплик (в пределах бюджета запроса). Личная память не передаётся."
        case .openrouter: return "OpenRouter: только текст текущего сообщения и до четырёх обычных пар этого чата. Личная память, файлы и результаты инструментов не передаются. Только бесплатные модели."
        }
    }

    private func suggestion(_ icon: String, _ label: String, _ draft: String) -> some View {
        Button {
            chat.draft = draft
            focused = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(Theme.accent)
                Text(label)
            }.padding(.horizontal, 13).frame(height: 38)
                .background(Theme.panel, in: Capsule())
                .overlay(Capsule().stroke(Theme.stroke))
        }.buttonStyle(.plain).disabled(main.locked || main.voice.preview || chat.hasDraft)
    }

    // Support emphasis only. Do not interpret links, images, HTML or other
    // interactive model-controlled content as SwiftUI Markdown.
    static func answerText(_ answer: String) -> AttributedString {
        let spans = answer.components(separatedBy: "**")
        guard spans.count > 1, spans.count % 2 == 1, spans.count <= 201 else { return AttributedString(answer) }
        var result = AttributedString()
        for (index, text) in spans.enumerated() {
            var part = AttributedString(text)
            if index % 2 == 1 { part.inlinePresentationIntent = .stronglyEmphasized }
            result.append(part)
        }
        return result
    }

    private var history: some View {
        ChatFollowScroll(scroll: mainScroll, conversationID: chat.conversationID,
                         lastTurnID: chat.exchanges.last?.id) {
                LazyVStack(alignment: .leading, spacing: 26) {
                    ForEach(chat.exchanges) { item in
                        VStack(alignment: .leading, spacing: 20) {
                            AttachmentStrip(files: item.attachments)
                            HStack(alignment: .bottom, spacing: 7) {
                                Spacer(minLength: 10)
                                Button { copyText(item.prompt) } label: { Image(systemName: "doc.on.doc").font(.caption) }
                                    .buttonStyle(.plain).foregroundStyle(Theme.secondary).help("Копировать моё сообщение")
                                    .accessibilityLabel("Копировать сообщение пользователя")
                                Text(verbatim: item.prompt).textSelection(.enabled).padding(.horizontal, 17).padding(.vertical, 12)
                                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
                            }.frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 45)
                            HStack(alignment: .top, spacing: 12) {
                                Mark().frame(width: 24)
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(item.localOperation ? "MAIN  ·  НА MAC" : main.mode == .demo ? "MAIN  ·  ДИАГНОСТИКА" : "МЭЙН  ·  ОТВЕТ МОДЕЛИ")
                                        .font(.system(size: 12, weight: .bold)).tracking(1).foregroundStyle(Theme.accent)
                                    if let proof = item.receipt {
                                        Label(proof.label, systemImage: "checkmark.seal.fill")
                                            .font(.callout.weight(.medium)).foregroundStyle(Theme.accent)
                                    }
                                    if item.automaticallyRemembered {
                                        Label("Запомнено на Mac", systemImage: "bookmark.fill")
                                            .font(.caption).foregroundStyle(Theme.secondary)
                                            .help("Автопамять: запись из вашей фразы доступна для изменения в разделе «Память».")
                                    }
                                    if let coverage = item.searchCoverage {
                                        Label(coverage.label, systemImage: coverage == .hybrid ? "magnifyingglass" : "exclamationmark.triangle")
                                            .font(.caption).foregroundStyle(coverage == .hybrid ? Theme.secondary : Theme.warning)
                                            .help(coverage.detail)
                                            .accessibilityHint(coverage.detail)
                                        if coverage != .hybrid {
                                            Text(coverage.detail).font(.caption).foregroundStyle(Theme.secondary)
                                        }
                                    }
                                    if item.contextCount > 0 {
                                        if item.sources.contains(where: \.tentative) {
                                            Label("В контексте есть непроверенная гипотеза", systemImage: "questionmark.circle")
                                                .font(.caption).foregroundStyle(Theme.warning)
                                        }
                                        DisclosureGroup(item.localOperation ? "Записи для сверки · \(item.contextCount)" : "Источники памяти · \(item.contextCount)") {
                                            ForEach(item.sources) { source in
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(verbatim: source.reference + " · " + source.label)
                                                    Text(verbatim: source.provenance).foregroundStyle(Theme.secondary)
                                                    if let preview = source.preview {
                                                        Text(verbatim: preview).foregroundStyle(Theme.secondary)
                                                    }
                                                    Button("Открыть источник") { main.openMemorySource(source) }
                                                        .buttonStyle(.link).disabled(main.locked)
                                                        .accessibilityHint("Открывает доступную запись на Mac, без запроса к модели")
                                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                                            }
                                        }.font(.caption).textSelection(.enabled)
                                    }
                                    if !item.answer.isEmpty {
                                        if item.localOperation {
                                            Text(verbatim: item.answer).textSelection(.enabled).lineSpacing(4)
                                                .fixedSize(horizontal: false, vertical: true)
                                        } else { ReadableAnswer(source: item.answer) }
                                    }
                                    switch item.state {
                                    case .streaming:
                                        HStack {
                                            ProgressView().controlSize(.small)
                                            Text(item.answer.isEmpty ? "Жду ответ…" : "Печатает…")
                                        }.font(.caption).foregroundStyle(Theme.secondary)
                                    case .complete:
                                        if !item.withheld && !item.answer.isEmpty {
                                            HStack(spacing: 18) {
                                                Button { main.voice.speak(item.answer) } label: {
                                                    Label("Прочитать вслух", systemImage: "speaker.wave.2")
                                                }.disabled(main.voice.muted || main.locked)
                                                Button { copyText(item.answer) } label: {
                                                    Label("Копировать", systemImage: "doc.on.doc")
                                                }.accessibilityLabel("Копировать ответ модели")
                                            }.buttonStyle(.plain).font(.caption).foregroundStyle(Theme.secondary)
                                        }
                                    case .failed(let error):
                                        Label(error.message, systemImage: error == .cancelled ? "stop.circle" : "exclamationmark.triangle")
                                            .foregroundStyle(Theme.warning).font(.callout)
                                        if !main.locked {
                                            Button("Вернуть в поле ввода") {
                                                chat.draft = item.prompt
                                                chat.attachments = item.attachments
                                                focused = true
                                            }.disabled(chat.hasDraft)
                                                .buttonStyle(.link).font(.callout)
                                        }
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .font(.system(size: 16)).frame(maxWidth: 720).padding(.horizontal, 20).padding(.top, 24)
                .frame(maxWidth: .infinity)
        }
    }

    private var composer: some View {
        @Bindable var session = chat
        return VStack(spacing: 10) {
            if let request = main.remoteAgentPreview {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Одно предложение от " + request.model).font(.headline)
                    Text(verbatim: request.goal).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Text("Только этот текст будет отправлен выбранному облачному провайдеру. Не включай личные данные. Предложенное локальное изменение потребует отдельного подтверждения.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    HStack {
                        Button("Отмена") { main.cancelRemoteAgentGoal() }
                        Button("Отправить обезличенную цель") { main.approveRemoteAgentGoal(request) }.buttonStyle(.borderedProminent)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            }
            if let packet = main.agentOrderedRemotePreview {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Один план от " + packet.providerName + " · " + packet.model).font(.headline)
                    Text(verbatim: packet.goal).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Text("Только отображённая обезличенная цель отправится выбранной модели. Каждая предложенная локальная запись требует отдельного подтверждения. Автоматического повтора нет.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    HStack {
                        Button("Отмена") { main.cancelRemoteOrderedPacket() }
                        Button("Отправить обезличенную цель") { main.approveRemoteOrderedPacket(packet) }.buttonStyle(.borderedProminent)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            }
            if let progress = main.agentChatStatus {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.caption).foregroundStyle(Theme.accent)
                    Spacer()
                    Button("Остановить") { main.interrupt() }.buttonStyle(.link)
                }.padding(8)
            }
            if let step = main.agentExistingReview.step {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Агент предлагает: " + step.action.tool.label).font(.headline)
                    Text(verbatim: step.action.argument ?? "").fixedSize(horizontal: false, vertical: true)
                    ForEach(main.agentExistingReview.candidates) { candidate in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: candidate.title).font(.callout.bold())
                            Text(verbatim: candidate.detail).font(.caption).foregroundStyle(Theme.secondary)
                            if let reason = candidate.status.explanation { Text(reason).font(.caption2).foregroundStyle(Theme.warning) }
                            else {
                                Button("Подтвердить изменение этой записи") {
                                    main.agentExistingReview.resolve(candidate.selection, expected: step.key)
                                }.buttonStyle(.borderedProminent)
                            }
                        }.padding(.vertical, 4)
                    }
                    Button("Не изменять") { main.agentExistingReview.resolve(nil, expected: step.key) }.buttonStyle(.link)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            }
            if let step = main.agentChatReview.pending {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Агент предлагает: " + step.action.tool.label).font(.headline)
                    Text(verbatim: step.action.argument ?? "").textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Text("Только локальная запись на Mac. Следующий шаг начнётся только после решения.").font(.caption).foregroundStyle(Theme.secondary)
                    HStack {
                        Button("Остановить") { main.agentChatReview.resolve(false, expected: step.key) }
                        Button("Подтвердить запись") { main.agentChatReview.resolve(true, expected: step.key) }.buttonStyle(.borderedProminent)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            }
            if main.voiceConsent {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Разговор · " + status.model + " → " + main.voice.speaker.rawValue).font(.headline)
                    Text("После паузы текст отправляется без просмотра" +
                         (main.mode == .local ? " на этом Mac." : " в облако. Не диктуйте личные данные.") +
                         " После ответа микрофон включится снова. ⇧⌘R перебивает ответ. Esc или уход из окна завершает разговор.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Toggle("Перебивать голосом во время ответа (эксперимент)",
                           isOn: Binding(get: { main.voice.voiceInterruptionEnabled },
                                         set: { main.voice.voiceInterruptionEnabled = $0 }))
                    Text("Микрофон слушает только при активном разговоре. Используйте наушники: звук из динамиков может вызвать ложное перебивание. Новая реплика сохраняется в черновик для проверки.")
                        .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Отмена") { main.voiceConsent = false }.keyboardShortcut(.cancelAction)
                        Button("Начать разговор") {
                            main.voiceConsent = false
                            main.listenAgain()
                        }.disabled(main.locked || chat.hasDraft).buttonStyle(.borderedProminent).tint(Theme.control)
                    }
                }.padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
            }
            HStack {
                VoiceStatus(main: main)
                if main.agentChatEnabled { Label("Локальный агент", systemImage: "bolt.horizontal.circle").foregroundStyle(Theme.accent) }
                if main.voice.conversational { Text("Esc · завершить").foregroundStyle(Theme.signal) }
                Spacer()
                if main.mode == .cloud && main.fallback != nil {
                    Button("Перейти на локальную модель") { main.openSettings(); main.change(to: .local, temporary: true) }.buttonStyle(.link)
                } else if main.fallback != nil && main.mode != .cloud && !main.confidential {
                    Button("Подключить ChatGPT") { main.openSettings(); main.change(to: .cloud) }
                        .buttonStyle(.link).help(main.fallback ?? "")
                }
            }.font(.caption).foregroundStyle(main.confidential ? Theme.accent : Theme.secondary)
            AttachmentStrip(files: chat.attachments) { id in
                chat.attachments.removeAll { $0.id == id }
            }.disabled(main.locked)
            if let issue = main.fileIssue {
                Text(issue.rawValue).font(.caption).foregroundStyle(Theme.warning)
            } else if !chat.attachments.isEmpty {
                Text("После отправки · " + main.mode.rawValue + " · изображения и текст документов")
                    .font(.caption).foregroundStyle(Theme.accent)
            }
            if !main.locked, !main.confidential, !main.inLab, !chat.hasDraft, chat.exchanges.isEmpty,
               !main.voice.conversational, let space = main.workspace,
               chat.reviewedContextScope(profile: space.navigationIdentity) != nil {
                Button { reviewedContextOpen = true } label: {
                    Label("Подготовить контекст", systemImage: "text.badge.checkmark")
                }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                    .help("Ручная проверка контекста нового облачного чата · без отправки")
            }
            HStack(alignment: .bottom, spacing: 9) {
                Button { main.agentChatArmed.toggle() } label: {
                    Image(systemName: main.agentChatEnabled ? "bolt.horizontal.circle.fill" : "bolt.horizontal.circle")
                }.buttonStyle(RoundButton(highlighted: main.agentChatEnabled))
                    .disabled(main.locked || main.confidential || main.inLab || main.mode == .demo || main.workspace?.networked != false)
                    .help(main.agentChatEnabled ? "Выключить локальный агентный режим" : "Включить локальный агентный режим для этого чата")
                    .accessibilityLabel("Локальный агентный режим")
                Button { main.chooseFiles() } label: { Image(systemName: "paperclip") }
                    .buttonStyle(RoundButton()).disabled(main.locked)
                    .help("Прикрепить до 4 файлов · 12 МБ каждый").accessibilityLabel("Прикрепить файлы")
                TextField("Сообщение для MAIN", text: $session.draft, axis: .vertical)
                    .font(.system(size: 16)).lineLimit(1...6).textFieldStyle(.plain)
                    .disabled(main.remoteAgentPreview != nil || main.agentOrderedRemotePreview != nil || main.agentChatTask != nil || main.voice.capturing || (main.voice.conversational && !main.voice.reviewRequired))
                    .focused($focused).padding(.vertical, 10).onSubmit { send() }
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        send()
                        return .handled
                    }
                VoiceControls(main: main)
                if main.agentOrderedRemotePreview != nil || main.agentChatTask != nil || main.importing != nil || main.extraction != nil || chat.streaming || main.voice.phase != .idle {
                    Button { main.interrupt() } label: {
                        Image(systemName: main.voice.capturing ? "xmark" : "stop.fill")
                    }
                    .buttonStyle(RoundButton(highlighted: true)).keyboardShortcut(.cancelAction)
                    .help("Остановить и отменить (Esc)").accessibilityLabel("Остановить и отменить")
                }
                if main.extraction == nil && !chat.streaming && (!main.voice.capturing || main.voice.phase == .recording) {
                    if !main.voice.capturing && chat.attachments.isEmpty && main.mode != .demo && !main.mode.isolatedCloud && chat.hasDraft && !CandidateReader.readOnly(chat.draft) {
                        Button { main.extractProposal() } label: { Image(systemName: "sparkles") }
                            .buttonStyle(.plain).foregroundStyle(Theme.accent)
                            .disabled(!chat.canSend || main.locked || main.workspace == nil)
                            .help(main.mode == .cloud ? "Предложить запись или задачу · один запрос ChatGPT" : "Разобрать реплику с локальной моделью")
                            .accessibilityLabel("Предложить запись или задачу")
                    }
                    if !main.voice.capturing && main.mode == .gemini && chat.canSend && !main.agentChatEnabled {
                        Button { main.previewGeminiDraft() } label: { Image(systemName: "eye") }
                            .buttonStyle(.plain).foregroundStyle(Theme.secondary)
                            .disabled(main.locked).help("Посмотреть точный запрос Gemini перед отправкой")
                            .accessibilityLabel("Просмотреть запрос Gemini")
                    }
                    Button { send() } label: { Image(systemName: "arrow.up").bold() }
                        .buttonStyle(RoundButton(highlighted: true)).opacity(main.canSubmit || main.voice.phase == .recording ? 1 : 0.4)
                        .disabled(!main.canSubmit && main.voice.phase != .recording).keyboardShortcut(.return, modifiers: .command)
                        .help(main.voice.phase == .recording ? "Завершить запись и отправить (⌘↩)" : "Отправить (↩)")
                        .accessibilityLabel(main.voice.phase == .recording ? "Завершить запись и отправить" : "Отправить")
                }
            }.padding(.leading, 21).padding(.trailing, 12).padding(.vertical, 13)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(focused ? Theme.accent.opacity(0.45) : Theme.stroke))
            HStack(spacing: 6) {
                if chat.draft.count > 4000 {
                    Text("Сократите сообщение до 4 000 символов").foregroundStyle(Theme.warning)
                } else if PersonalContext.candidateQuery(chat.draft) != nil {
                    Text("Поиск карточек · без модели")
                } else if chat.attachments.isEmpty && main.mode != .demo && !main.mode.isolatedCloud && chat.canSend && CandidateReader.likely(chat.draft) {
                    Text(main.mode == .cloud ? "Предложение записи · один запрос ChatGPT" : "Предложение записи · локальная модель")
                } else if main.mode == .cloud {
                    Text(main.plan.confirmed ? "План ChatGPT" : "ChatGPT · требуется настройка")
                    if let usage = main.plan.usage { Text("· \(usage) токенов") }
                    Link("Управление лимитом", destination: Client.usageURL)
                } else if main.mode == .gemini {
                    if main.gemini.hasKey && !main.gemini.confirmed {
                        Button("Разрешить Free tier…") { main.openSettings() }.buttonStyle(.link)
                    }
                    Text("Gemini Free tier · память только на Mac")
                    if let usage = main.gemini.usage { Text("· последний запрос: \(usage) токенов") }
                } else if main.mode == .openrouter {
                    Text("OpenRouter Free · память только на Mac")
                    if main.openRouter.selectedModelUnavailable {
                        Button("Выбрать модель…") { main.openSettings() }.buttonStyle(.link)
                    } else if !main.openRouter.capabilities.ready && main.openRouter.hasKey {
                        Button("Проверить Free") {
                            guard !main.confidential, !main.inLab else { return }
                            main.perform { try await main.openRouter.refreshCatalog() }
                        }.buttonStyle(.link).disabled(main.locked || main.confidential || main.inLab)
                            .help("Проверить ключ и бесплатный каталог без отправки текста чата")
                    } else if !main.openRouter.capabilities.ready {
                        Button("Настроить…") { main.openSettings() }.buttonStyle(.link)
                    }
                } else if main.mode == .demo {
                    Text("Диагностика · без модели")
                } else {
                    Label("Только на Mac", systemImage: "lock")
                }
                Spacer()
                Text("↩ Отправить     ⇧↩ Новая строка").lineLimit(1)
            }.padding(.horizontal, 6).font(.system(size: 12)).foregroundStyle(Theme.secondary)
        }.frame(maxWidth: 720).padding(.horizontal, 18).padding(.bottom, 18).padding(.top, 10)
    }

    private func copyText(_ value: String) {
        guard !value.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    private func send() {
        main.sendOrFinish()
        focused = true
    }
}
