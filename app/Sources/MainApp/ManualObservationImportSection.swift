import SwiftUI
import MainCore

@MainActor struct ManualObservationImportSection: View {
    let space: Workspace
    let confidential: Bool
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(ManualObservationSource.allCases) { source in
                ManualObservationImportCard(space: space, confidential: confidential, source: source)
            }
        } label: {
            Label("Телефон и финансы · ручной импорт", systemImage: "square.and.arrow.down").font(.headline)
        }
    }
}

@MainActor private struct ManualObservationImportCard: View {
    let space: Workspace
    let confidential: Bool
    let source: ManualObservationSource
    @State private var raw = ""
    @State private var bulkExpanded = false
    @State private var appointment = false
    @State private var due = Date().addingTimeInterval(86_400)
    @State private var start = Date().addingTimeInterval(3_600)
    @State private var end = Date().addingTimeInterval(7_200)
    @State private var preview: ManualObservationImport?
    @State private var previewPage: ManualObservationPage?
    @State private var page: ManualObservationPage?
    @State private var busy = false
    @State private var notice: String?
    @State private var operation: Task<Void, Never>?
    @State private var token = UUID()
    private var allowed: Bool { space.manualObservationAllowed(confidential: confidential) }
    private var title: String { source == .finance ? "Финансовые сроки" : "Мобильные сроки и встречи" }
    private struct Key: Hashable {
        let profile: UUID
        let generation: Int
        let allowed: Bool
        let confidential: Bool
    }
    private var key: Key {
        .init(profile: space.navigationIdentity, generation: space.generation, allowed: allowed, confidential: confidential)
    }

    var body: some View {
        DashboardCard(tint: Theme.signal) {
            Text(title).font(.headline)
            Text("Нет подключения к телефону или банку. Допустим только ручной импорт дат: без сумм, счетов, контактов и сообщений. Не вставляй банковскую выписку. Никаких запросов модели, сети или автоматических действий.")
                .font(.caption).foregroundStyle(Theme.secondary)
            if let page, space.manualObservationCurrent(page, confidential: confidential), page.grant != nil {
                if let preview, let previewPage {
                    Text("Точный предпросмотр: \(preview.rows.count) уникальных строк").font(.callout.weight(.medium))
                    ForEach(Array(preview.rows.enumerated()), id: \.offset) { _, row in
                        VStack(alignment: .leading) {
                            Text(row.kind == .deadline ? "Срок" : "Встреча").font(.caption.weight(.medium))
                            Text("Наблюдалось: " + utc(row.observedAt))
                            if let due = row.dueAt { Text("Срок: " + utc(due)) }
                            if let start = row.startsAt, let end = row.endsAt { Text("Начало: " + utc(start) + " · конец: " + utc(end)) }
                        }.font(.caption)
                    }
                    HStack {
                        Button("Сохранить эти метаданные") {
                            perform {
                                let result = try await space.importManualObservation(preview, page: previewPage, confidential: confidential)
                                clearDraft()
                                notice = "Принято: \(result.accepted); повторов: \(result.duplicates)."
                            }
                        }.buttonStyle(.borderedProminent).disabled(busy || !allowed)
                        Button("Отменить предпросмотр") { clearDraft() }.disabled(busy)
                    }
                } else {
                    Text("Добавить дату вручную").font(.callout.weight(.medium))
                    if source == .mobile {
                        Picker("Тип", selection: $appointment) {
                            Text("Срок").tag(false); Text("Встреча").tag(true)
                        }.pickerStyle(.segmented)
                    }
                    if appointment && source == .mobile {
                        DatePicker("Начало", selection: $start, displayedComponents: [.date, .hourAndMinute])
                        DatePicker("Конец", selection: $end, displayedComponents: [.date, .hourAndMinute])
                    } else {
                        DatePicker("Срок", selection: $due, displayedComponents: [.date, .hourAndMinute])
                    }
                    Button("Предпросмотр даты") {
                        let stamp = utc(Date())
                        let line = (source == .mobile && appointment)
                            ? "appointment " + stamp + " " + utc(start) + " " + utc(end)
                            : "deadline " + stamp + " " + utc(due)
                        review("MAIN-METADATA-v1\n" + line, page: page)
                    }.buttonStyle(.borderedProminent).disabled(busy || !allowed)
                    DisclosureGroup("Импорт нескольких дат (UTC)", isExpanded: $bulkExpanded) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Первая строка: MAIN-METADATA-v1. Затем до 32 строк (UTC): deadline <наблюдение> <срок>" +
                                 (source == .mobile ? " или appointment <наблюдение> <начало> <конец>." : "."))
                                .font(.caption)
                            Text("Например: deadline 2026-12-27T00:00:00Z 2026-12-28T12:00:00Z. Даты наблюдений — не из будущего, максимум 30 дней назад.")
                                .font(.caption2).foregroundStyle(Theme.secondary)
                            TextEditor(text: $raw).font(.system(.caption, design: .monospaced)).frame(minHeight: 75)
                                .disabled(busy || !allowed)
                                .onChange(of: raw) { if raw.utf8.count > ManualObservationImport.maximumBytes { raw = ""; notice = "Превышен размер. Ввод очищен." } }
                            Button("Разобрать для просмотра") { review(raw, page: page) }
                                .disabled(busy || raw.isEmpty || !allowed)
                        }.padding(.top, 4)
                    }.font(.caption)

                }
                Text("Сохранено событий: \(page.entries.count) · непросмотрено: \(page.pending.count)").font(.caption)
                let attention = AttentionEngine().evaluate(page.pending.map(\.event), now: Date())
                let needReview = attention.groups.filter { $0.level == .review || $0.level == .urgent }.count
                if needReview > 0 {
                    Text("Групп со сроком, конфликтом или повышенным вниманием: " + String(needReview))
                        .font(.caption.weight(.medium)).foregroundStyle(Theme.warning)
                }

                if !page.pending.isEmpty {
                    Button("Отметить видимые события просмотренными") {
                        perform { try await space.acknowledgeManualObservation(Set(page.pending.suffix(32).map { $0.event.id }), page: page, confidential: confidential) }
                    }.disabled(busy)
                }
                ForEach(Array(page.pending.suffix(32)), id: \.event.id) { row in
                    VStack(alignment: .leading) {
                        if let due = row.event.dueAt { Text("Срок: " + utc(due)) }
                        if let task = space.manualDeadlineTaskPreview(row, page: page, confidential: confidential) {
                            Text("Локальная задача: " + task.title)
                                .font(.caption.weight(.medium))
                            Button("Создать эту задачу на Mac") {
                                perform {
                                    let receipt = try space.createManualDeadlineTask(task, ownerConfirmed: true, confidential: confidential)
                                    notice = receipt.label
                                }
                            }.buttonStyle(.bordered).disabled(busy)
                        }
                        if let start = row.event.startsAt, let end = row.event.endsAt { Text("Встреча: " + utc(start) + " — " + utc(end)) }
                    }.font(.caption)
                }
            } else if allowed {
                Button("Разрешить ручной импорт") { perform { try await space.enableManualObservation(source, confidential: confidential) } }
                    .disabled(busy || page == nil)
                Button("Проверить разрешение") { perform {} }.disabled(busy)
            } else {
                Text("Требуется активный локальный профиль, разрешение памяти и отсутствие ограничений категорий.").font(.caption).foregroundStyle(Theme.warning)
            }
            Button("Отключить и очистить") {
                clearDraft(); perform { try await space.disableManualObservation(source, confidential: confidential) }
            }.disabled(busy || confidential || space.networked)
            Text("Совпадающие метаданные не считаются отдельными финансовыми операциями. Пропущенная строка не означает, что встреча отменена или платёж выполнен.")
                .font(.caption2).foregroundStyle(Theme.secondary)
            if let notice { Text(notice).font(.caption).foregroundStyle(Theme.secondary) }
        }.task(id: key) {
            cancel(); page = nil
            if allowed { try? await reload() }
        }.onDisappear { cancel(); page = nil }
    }
    private func review(_ input: String, page: ManualObservationPage) {
        guard allowed, !busy, space.manualObservationCurrent(page, confidential: confidential) else {
            clearDraft(); notice = "Разрешение обновилось. Открой источник снова."; return
        }
        do {
            let reviewed = try ManualObservationImport.parse(input, source: source)
            self.preview = reviewed; previewPage = page; raw = ""; notice = nil
        } catch { clearDraft(); notice = "Неверный формат или даты. Ничего не сохранено." }
    }
    private func utc(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
    private func clearDraft() { raw = ""; preview = nil; previewPage = nil }
    private func cancel() {
        token = UUID(); operation?.cancel(); operation = nil; busy = false; clearDraft()
        appointment = false; bulkExpanded = false
        due = Date().addingTimeInterval(86_400)
        start = Date().addingTimeInterval(3_600); end = Date().addingTimeInterval(7_200)
    }
    private func reload() async throws {
        let request = key
        guard allowed else { page = nil; return }
        let value = try await space.manualObservationPage(source, confidential: confidential)
        guard request == key, !Task.isCancelled else { return }
        page = value
        if let previewPage, previewPage.grant != value.grant { clearDraft() }
    }
    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy, !confidential, !space.networked else { return }
        let id = UUID(); token = id; busy = true; notice = nil
        operation = Task { @MainActor in
            defer { if token == id { busy = false; operation = nil } }
            do { try Task.checkCancellation(); try await action(); try await reload() }
            catch {
                if token == id && !Task.isCancelled {
                    clearDraft(); page = nil
                    notice = "Разрешение или локальный журнал изменился. Проверь повторно."
                }
            }
        }
    }
}
