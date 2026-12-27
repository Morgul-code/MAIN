import SwiftUI
import MainCore

/// Embedded alongside an already-open source cache. The caller computes the
/// exact live read binding without touching credentials on disk or the network.
struct ObservationCachePanel: View {
    let source: ObservationCacheSource
    let space: Workspace
    let binding: String?
    let cache: ObservationCache?
    let confidential: Bool

    @State private var page: ObservationCachePage?
    @State private var working = false
    @State private var error: String?
    @State private var report: String?
    @State private var expanded = false
    @State private var actionTask: Task<Void, Never>?
    @State private var actionID = UUID()

    private struct Key: Hashable {
        let identity: UUID
        let generation: Int
        let binding: String?
        let fetched: Date?
        let confidential: Bool
    }
    private var key: Key { .init(identity: space.navigationIdentity, generation: space.generation,
                                binding: binding, fetched: cache?.fetched, confidential: confidential) }
    private var permitted: Bool {
        guard let binding else { return false }
        return space.canObserveCache(source, binding: binding, confidential: confidential)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Только категории событий, приоритеты и время; без текста, заголовков, отправителей, исходных идентификаторов и запросов моделей.")
                    .font(.caption).foregroundStyle(Theme.secondary)
                if binding == nil {
                    Text("Сначала вручную загрузите список для текущего подключения. Наблюдение не запрашивает его самостоятельно.").font(.caption).foregroundStyle(Theme.secondary)
                } else if !permitted {
                    Text("Сначала разрешите чтение именно этого подключения в «Сервисы агента». Наблюдение не запрашивает доступ или данные самостоятельно.")
                        .font(.caption).foregroundStyle(Theme.warning)
                } else if let page {
                    if page.status.health == .disabled {
                        Button("Разрешить наблюдать этот кэш") {
                            run { guard let binding else { throw ObservationIssue.denied }
                                try await space.enableObservationCache(source, binding: binding, confidential: confidential)
                                try await reload()
                            }
                        }.buttonStyle(.bordered)
                    } else {
                        HStack {
                            Button("Обработать загруженный кэш") {
                                run {
                                    guard let cache, let binding else { throw ObservationIssue.denied }
                                    let receipt = try await space.refreshObservationCache(cache, binding: binding, confidential: confidential)
                                    report = "Новых: \(receipt.accepted), без изменений: \(receipt.duplicates)"
                                    try await reload()
                                }
                            }.buttonStyle(.borderedProminent).disabled(!page.cacheFresh)
                            Text(page.cacheFresh ? "Кэш загружен" : "Сначала обновите список в сервисе")
                                .font(.caption).foregroundStyle(Theme.secondary)
                        }
                        if let at = page.status.lastAttempt {
                            Text("Последняя обработка: " + at.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                        }
                        if page.partial { Text("Частичный список: отсутствие записи не означает её удаления, завершения или прочтения.").font(.caption) }
                        if page.cacheFresh {
                            Text("Непросмотрено: \(page.pending.count) · сигналов: \(page.attention.groups.filter { $0.level != .routine }.count)")
                                .font(.caption.weight(.medium))
                            if page.attention.groups.contains(where: { $0.reasons.contains(.scheduleConflict) }) {
                                Label("Конфликт времени в видимой части кэша", systemImage: "calendar.badge.exclamationmark")
                                    .font(.caption).foregroundStyle(Theme.warning)
                            }
                            if page.attention.groups.contains(where: { $0.reasons.contains(.important) }) {
                                Label("Есть важные непросмотренные события", systemImage: "exclamationmark.circle")
                                    .font(.caption).foregroundStyle(Theme.signal)
                            }
                            if page.attention.groups.contains(where: { $0.reasons.contains(.overdue) }) {
                                Label("Среди видимых задач есть прошедшие заданные сроки", systemImage: "exclamationmark.circle")
                                    .font(.caption).foregroundStyle(Theme.warning)
                            }
                            if page.attention.groups.contains(where: { $0.reasons.contains(.deadlineNear) }) {
                                Label("Есть заданные сроки в ближайшие 24 часа", systemImage: "clock")
                                    .font(.caption).foregroundStyle(Theme.signal)
                            }
                            if !page.pending.isEmpty {
                                Button("Отметить видимые события просмотренными") {
                                    run {
                                        guard let cache, let binding else { throw ObservationIssue.denied }
                                        try await space.acknowledgeObservationCache(Set(page.pending.map { $0.event.id }),
                                            page: page, binding: binding, cache: cache, confidential: confidential)
                                        try await reload()
                                    }
                                }.buttonStyle(.bordered)
                            }
                        }
                    }
                }
                // Owner can clear old/revoked connections even when the current
                // read grant or the fresh cache is no longer available.
                Button("Отключить и очистить наблюдение") {
                    run { try await space.disableObservationCache(source, confidential: confidential); try await reload() }
                }.disabled(confidential)
                if let error { Text(error).font(.caption).foregroundStyle(Theme.warning) }
                if let report { Text(report).font(.caption).foregroundStyle(Theme.secondary) }
                if working { ProgressView().controlSize(.small) }
            }.disabled(working)
            .padding(.top, 6)
        } label: { Label("Локальное наблюдение · без сети", systemImage: "waveform.path.ecg").font(.caption.weight(.medium)) }
        .task(id: key) {
            cancelAction()
            page = nil; report = nil; error = nil
            try? await reload()
        }
        .onDisappear { cancelAction(); page = nil }
    }

    @MainActor private func reload() async throws {
        let version = key
        guard permitted, let binding else { page = nil; return }
        let value = try await space.observationCachePage(source, binding: binding, cache: cache, confidential: confidential)
        guard key == version, !Task.isCancelled else { return }
        page = value
    }

    @MainActor private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        let id = UUID(); actionID = id; working = true; report = nil; error = nil
        actionTask = Task { @MainActor in
            defer { if actionID == id { working = false; actionTask = nil } }
            do { try Task.checkCancellation(); try await action() }
            catch is CancellationError {}
            catch {
                if actionID == id && !Task.isCancelled {
                    self.error = "Разрешение или кэш изменились либо журнал недоступен. Обновите список вручную."
                }
            }
        }
    }
    @MainActor private func cancelAction() {
        actionID = UUID(); actionTask?.cancel(); actionTask = nil; working = false
    }
}
