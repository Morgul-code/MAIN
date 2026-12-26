import SwiftUI
import MainCore
import MainDomain

/// Local-only capture card. The ordinary chat dictation entry point can
/// provide text by explicit command; this sheet does not activate a mic.
struct ThoughtInboxView: View {
    @Bindable var main: Client
    @Bindable var space: Workspace
    let request: ThoughtCaptureRequest
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var form: ThoughtInboxForm
    @State private var message: String?
    @State private var discard = false

    init(main: Client, space: Workspace, request: ThoughtCaptureRequest) {
        self.main = main
        self.space = space
        self.request = request
        _form = State(initialValue: ThoughtInboxForm(request))
    }

    private var suggestion: ThoughtSuggestion { form.suggestion }
    private var draft: Draft? { try? form.makeDraft(grants: space.grants) }
    private var canReview: Bool {
        draft != nil && main.workspace === space && !space.busy && space.approval == nil && !main.panel.editing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Image(systemName: "tray.and.arrow.down.fill").foregroundStyle(Theme.signal)
                        Text("Инбокс мыслей").font(.title2.bold())
                    }
                    Text("Перехвати мысль, потом реши, что с ней делать.")
                        .font(.callout).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button { cancel() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Закрыть инбокс")
            }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    DashboardCard {
                        DashboardSection("Текст мысли")
                        TextEditor(text: $form.text)
                            .font(.body).focused($focused)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 100, idealHeight: 110, maxHeight: 140)
                            .padding(8).background(Theme.background, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel("Текст мысли")
                            .onChange(of: form.text) { message = nil }
                        HStack {
                            Text("Ничего не отправляется модели.")
                            Spacer()
                            Text("\(form.text.count)/\(form.destination == .note || form.destination == nil ? 1200 : 180)")
                        }.font(.caption).foregroundStyle(Theme.secondary)
                    }
                    DashboardCard(tint: Theme.signal) {
                        DashboardSection("Предложенный тип")
                        HStack {
                            DashboardTag(title: suggestion.destination.rawValue, icon: icon(suggestion.destination), tint: Theme.signal)
                            Text(suggestion.reason).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        DashboardSection("Выбери тип записи")
                        ForEach(ThoughtDestination.allCases) { destination in
                            choice(destination)
                        }
                    }
                    if let destination = form.destination {
                        DashboardCard {
                            DashboardSection("Параметры")
                            Picker("Категория", selection: $form.category) {
                                ForEach(MemoryCategory.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            if destination == .task {
                                TextField("Срок (необязательно)", text: $form.deadline, prompt: Text("Например: завтра в 17:00"))
                                Text("Пусто — без срока. Если указан только день, срок будет в 23:59 МСК. Относительные даты считаются от \(Intent.dateText(form.capturedAt)).")
                                    .font(.caption).foregroundStyle(Theme.secondary)
                            }
                            if destination == .event {
                                TextField("Начало", text: $form.start, prompt: Text("завтра в 15:00"))
                                TextField("Длительность, мин", text: $form.duration, prompt: Text("Например: 45"))
                                HStack {
                                    TextField("Дорога туда, мин", text: $form.travelOut, prompt: Text("0, если не нужна"))
                                    TextField("Обратно, мин", text: $form.travelBack, prompt: Text("0, если не нужна"))
                                }
                                Text("Укажи будущую дату, время и длительность сам. Пустая дорога — 0 минут; время не подбирается автоматически. Даты считаются от \(Intent.dateText(form.capturedAt)). Событие появится только в локальном плане MAIN, не во внешнем календаре.")
                                    .font(.caption).foregroundStyle(Theme.secondary)
                            }
                            Toggle("Разрешить использовать эту запись локальной модели", isOn: $form.allowLocalContext)
                            Text("Только на этом Mac. Разрешение на контекст ChatGPT/Gemini не добавляется.")
                                .font(.caption).foregroundStyle(Theme.secondary)
                        }
                    }
                    if let draft {
                        DashboardCard(tint: Theme.accent) {
                            DashboardSection("Что будет сохранено")
                            Text(verbatim: draft.text).font(.headline).fixedSize(horizontal: false, vertical: true)
                            Text(draft.category.rawValue + " · Только на Mac").font(.caption).foregroundStyle(Theme.secondary)
                            if draft.isTask {
                                Text(draft.due.map { "Срок · " + Intent.dateText($0) } ?? "Без отдельного срока")
                                if let booking = draft.booking, let start = booking.start, let end = booking.end {
                                    Text("Начало · " + Intent.dateText(start))
                                    Text("Конец · " + Intent.dateText(end) + " · \(booking.minutes) мин")
                                    Text(booking.travelDescription).foregroundStyle(Theme.secondary)
                                }
                            }
                            Text("После проверки откроется стандартное окно подтверждения MAIN. Пока запись не создана.")
                                .font(.caption).foregroundStyle(Theme.secondary)
                        }
                    } else if form.destination != nil && !form.text.isEmpty {
                        Text(validationIssue).font(.callout).foregroundStyle(Theme.warning)
                    }
                    if let message { Text(verbatim: message).font(.callout).foregroundStyle(Theme.warning) }
                }.padding(18).textFieldStyle(.roundedBorder)
            }
            Divider()
            HStack {
                Button("Отмена") { cancel() }
                Spacer()
                Button("Проверить и сохранить…") { review() }
                    .buttonStyle(.borderedProminent).tint(Theme.control).disabled(!canReview)
            }.padding(18).background(Theme.rail)
        }.frame(minWidth: 475, idealWidth: 600, minHeight: 480, idealHeight: 660)
            .background(Theme.background)
            .interactiveDismissDisabled(!form.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .alert("Отменить черновик мысли?", isPresented: $discard) {
                Button("Продолжить редактирование", role: .cancel) {}
                Button("Отменить без сохранения", role: .destructive) { dismiss() }
            } message: { Text("Запись не будет создана. Текст этой мысли не сохраняется автоматически и не отправляется модели.") }
            .onAppear { focused = form.text.isEmpty }
    }

    private var validationIssue: String {
        do { _ = try form.makeDraft(grants: space.grants); return "" }
        catch { return (error as? ThoughtInboxIssue)?.rawValue ?? ThoughtInboxIssue.invalid.rawValue }
    }

    private func icon(_ destination: ThoughtDestination) -> String {
        switch destination {
        case .task: "checklist"
        case .note: "bookmark"
        case .event: "calendar"
        }
    }

    private func choice(_ destination: ThoughtDestination) -> some View {
        let selected = form.destination == destination
        return Button {
            form.choose(destination)
            message = nil
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon(destination)).frame(width: 24).foregroundStyle(selected ? Theme.signal : Theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(destination.rawValue).font(.headline)
                    Text(destination.description).font(.caption).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.signal) }
                else if suggestion.destination == destination { Text("Предложено").font(.caption2).foregroundStyle(Theme.signal) }
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Theme.signal.opacity(0.1) : Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Theme.signal.opacity(0.6) : Theme.stroke) }
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func cancel() {
        if form.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { dismiss() }
        else { discard = true }
    }

    private func review() {
        do {
            let proposal = try form.makeDraft(grants: space.grants)
            try main.presentThoughtReview(proposal, workspace: space)
            dismiss()
        } catch { message = (error as? ThoughtInboxIssue)?.rawValue ?? Client.describe(error) }
    }
}

@MainActor extension Client {
    /// Existing editor/approval path; a successful proposal is still not a
    /// committed record. Revalidate profile and live permissions before review.
    func presentThoughtReview(_ draft: Draft, workspace expected: Workspace) throws {
        guard let workspace, workspace === expected, !workspace.busy, workspace.approval == nil,
              !panel.editing, !busy, !chat.streaming, !voice.capturing, mode != .demo,
              !integrations.busy, !confirming, pendingPrompt == nil, pendingAction == nil,
              geminiApproval == nil, calendarChatDraft == nil, !plan.busy,
              draft.sensitivity == .device, draft.audience == nil, !draft.done, draft.derivedFrom.isEmpty,
              draft.kind == .task || draft.kind == .summary else { throw DomainError.forbidden }
        let verb: Verb = draft.isTask ? .createTask : .remember
        guard workspace.grants.permits(verb), !workspace.grants.blockedWrites.contains(draft.category) else {
            throw ThoughtInboxIssue.grants
        }
        try draft.validate()
        try workspace.propose(.init(verb, data: draft, origin: .editor))
        voice.stop(); voice.clearPreview()
        conversation = Conversation()
        localTaskNavigation = nil
        workPairOpen = false
        pendingPrompt = nil; confirming = false
        panel.switchTo(draft.isTask ? .tasks : .memories)
        panel.start(nil, confidential: true)
        panel.draft = draft
        libraryOpen = true
    }
}
