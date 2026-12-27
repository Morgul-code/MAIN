import SwiftUI
import MainCore

/// Explicit metadata-only local ordinary archive observer.
@MainActor struct DialogueObservationSection: View {
    let space: Workspace
    let confidential: Bool
    @State private var page: DialogueObservationPage?
    @State private var operation: Task<Void, Never>?
    @State private var operationID = UUID()
    @State private var busy = false
    @State private var notice: String?
    @State private var expanded = false

    private struct Key: Hashable {
        let profile: UUID
        let generation: Int
        let archiveEpoch: UUID
        let confidential: Bool
        let available: Bool
    }
    private var key: Key {
        .init(profile: space.navigationIdentity, generation: space.generation,
              archiveEpoch: space.dialogueObservationEpoch, confidential: confidential,
              available: space.dialogueObservationAllowed(confidential: confidential))
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            DashboardCard(tint: Theme.signal) {
                Text("Только уже сохранённые обычные локальные диалоги MAIN. Не читаются вопросы, ответы, темы, названия и файлы; облачные, конфиденциальные, защищённые и смешанные с локальными квитанциями архивы исключены.")
                    .font(.caption).foregroundStyle(Theme.secondary)
                if let page, space.dialogueObservationCurrent(page, confidential: confidential) {
                    HStack {
                        Text("Локальный архив").font(.headline)
                        Spacer()
                        DashboardTag(title: page.status.health == .disabled ? "Выключено" :
                            !page.allowed ? "Доступ закрыт" : page.status.health == .idle ? "Ожидает проверки" : "Снимок получен",
                            tint: page.allowed && page.status.health != .disabled ? Theme.signal : Theme.secondary)
                    }
                    if !page.allowed {
                        Text("Нужны разрешение памяти и отсутствие ограничений категорий: архив не содержит надёжных меток тем.")
                            .font(.caption).foregroundStyle(Theme.warning)
                    }
                    if page.status.health == .disabled {
                        Button("Разрешить метаданные архива") {
                            perform { try await space.enableDialogueObservation(confidential: confidential) }
                        }.buttonStyle(.bordered).disabled(busy || !page.allowed)
                    } else {
                        HStack {
                            Button("Обработать вручную") {
                                perform {
                                    let receipt = try await space.refreshDialogueObservation(confidential: confidential)
                                    notice = "Новых событий: \(receipt.accepted), без изменений: \(receipt.duplicates). Модели не вызывались."
                                }
                            }.buttonStyle(.borderedProminent).disabled(busy || !page.allowed)
                            Button("Отключить и очистить") {
                                perform { try await space.disableDialogueObservation(confidential: confidential) }
                            }.disabled(busy || confidential)
                        }
                        if let last = page.status.lastAttempt {
                            Text("Последняя обработка: " + last.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2).foregroundStyle(Theme.secondary)
                        }
                        if page.allowed {
                            Text("Событий текущего снимка: \(page.entries.count) · непросмотрено: \(page.pending.count)")
                                .font(.caption.weight(.medium))
                            if !page.pending.isEmpty {
                                Button("Отметить видимые события просмотренными") {
                                    perform {
                                        try await space.acknowledgeDialogueObservation(Set(page.pending.map { $0.event.id }),
                                            page: page, confidential: confidential)
                                    }
                                }.disabled(busy)
                            }
                        }
                    }
                } else {
                    Button("Проверить локальное разрешение") { perform {} }.disabled(busy || confidential)
                }
                Text("События показывают только изменения допустимой части архива, а не количество всех разговоров. Задачи, оценки эмоционального состояния, автопамять и автоматический анализ не создаются.")
                    .font(.caption2).foregroundStyle(Theme.secondary)
                if let notice { Text(notice).font(.caption).foregroundStyle(Theme.secondary) }
                if busy { ProgressView().controlSize(.small) }
            }.padding(.top, 6)
        } label: { Label("Локальные диалоги · только метаданные", systemImage: "bubble.left.and.bubble.right").font(.headline) }
        .task(id: key) {
            cancel(); page = nil
            if !confidential && !space.networked {
                do { try await reload() }
                catch { if !Task.isCancelled { notice = "Права, версия локального архива или журнал изменились." } }
            }
        }
        .onDisappear { cancel(); page = nil }
    }
    private func reload() async throws {
        let request = key
        let value = try await space.dialogueObservationPage(confidential: confidential)
        guard request == key, !Task.isCancelled else { return }
        page = value
    }
    private func cancel() {
        operationID = UUID(); operation?.cancel(); operation = nil; busy = false
    }
    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy, !confidential, !space.networked else { return }
        let id = UUID(); operationID = id; busy = true; notice = nil
        operation = Task { @MainActor in
            defer { if operationID == id { busy = false; operation = nil } }
            do { try Task.checkCancellation(); try await action(); try await reload() }
            catch is CancellationError {} catch {
                if operationID == id && !Task.isCancelled {
                    notice = "Архив или разрешение изменились либо журнал недоступен. Повторите вручную."
                }
            }
        }
    }
}
