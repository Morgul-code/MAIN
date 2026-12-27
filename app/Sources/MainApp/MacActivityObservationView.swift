import SwiftUI
import MainCore
import MainDomain

/// Transparent manual alternative. Never attaches to NSWorkspace or any
/// system activity source; the user selects the work category. The session
/// is volatile, bounded, and discarded when this scene becomes inactive.
@MainActor struct MacActivityObservationView: View {
    let space: Workspace
    let confidential: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var category = WorkActivityCategory.development
    @State private var length = ManualWorkActivity.SessionLength.thirty
    @State private var session = ManualWorkActivity()
    @State private var clockOrigin = ContinuousClock().now
    @State private var sessionID: UUID?
    @State private var capturedAt: Date?
    @State private var saved: SavedManualActivityDigest?
    @State private var capTask: Task<Void, Never>?
    @State private var ioTask: Task<Void, Never>?
    @State private var ioID = UUID()
    @State private var busy = false
    @State private var notice: String?
    @State private var savedCurrent = false
    private var allowed: Bool {
        scenePhase == .active && space.manualActivityAllowed(confidential: confidential)
    }
    private var elapsed: TimeInterval {
        let c = clockOrigin.duration(to: ContinuousClock().now).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
    private struct Key: Hashable {
        let profile: UUID
        let generation: Int
        let allowed: Bool
    }
    private var key: Key { .init(profile: space.navigationIdentity, generation: space.generation, allowed: allowed) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DashboardTitle(title: "Деятельность на Mac · ручная сессия",
                    subtitle: "Таймер выбранных тобой категорий работы. За приложениями и действиями не наблюдает.",
                    icon: "timer", tint: Theme.signal)
                DashboardCard {
                    Text("ОС-наблюдение выключено: macOS может скрывать индикатор в строке меню, поэтому MAIN не пытается отслеживать активные приложения. Таймер действует только здесь, пока окно активно.")
                        .font(.callout).foregroundStyle(Theme.secondary)
                    Text("Без названий приложений, файлов, окна, экрана, клавиатуры, микрофона, сетевых запросов и моделей.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                sessionControls
                if let digest = session.digest, allowed {
                    DashboardCard(tint: Theme.accent) {
                        Text(savedCurrent ? "Сводка сохранена" : "Несохранённая сводка").font(.headline)
                        buckets(digest)
                        Text("Только полные минуты в каждой выбранной категории; остатки отброшены.")
                            .font(.caption).foregroundStyle(Theme.secondary)
                        Button(savedCurrent ? "Сохранено локально" : "Сохранить эту сводку") {
                            save()
                        }.buttonStyle(.borderedProminent).disabled(busy || savedCurrent)
                        Text("Заменяет предыдущую сохранённую сводку. Не записывает ход сессии, только итоговые минуты.")
                            .font(.caption2).foregroundStyle(Theme.secondary)
                    }
                }
                if let saved, allowed {
                    DashboardCard {
                        Text("Последняя сохранённая сводка").font(.headline)
                        Text(saved.capturedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                        buckets(saved.digest)
                    }
                }
                Button("Очистить сохранённую сводку") {
                    perform { ticket in
                        try await space.clearManualActivity(confidential: confidential)
                        guard ioID == ticket, !Task.isCancelled else { return }
                        saved = nil; savedCurrent = false; notice = "Локальная сводка очищена."
                    }
                }.disabled(busy || confidential || space.networked || session.state == .active)
                if let notice { Text(notice).font(.caption).foregroundStyle(Theme.secondary) }
                if busy { ProgressView().controlSize(.small) }
            }
            .padding(24).frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .task(id: key) {
            saved = nil
            if allowed {
                let request = key, ticket = ioID
                let value = try? await space.savedManualActivity(confidential: confidential)
                guard !Task.isCancelled, key == request, ioID == ticket, !busy else { return }
                saved = value
            }
        }
        .onChange(of: category) {
            if session.state == .active {
                guard allowed else { discard(clearSaved: true); return }
                session.select(category, at: elapsed)
                captureIfFinished()
            }
        }
        .onChange(of: scenePhase) { if scenePhase != .active { discard() } }
        .onChange(of: space.navigationIdentity) { discard(clearSaved: true) }
        .onChange(of: space.grants) { discard(clearSaved: true) }
        .onChange(of: confidential) { if confidential { discard(clearSaved: true) } }
        .onChange(of: allowed) { if !allowed { discard(clearSaved: true) } }
        .onDisappear { discard(clearSaved: true) }
    }

    private var sessionControls: some View {
        DashboardCard(tint: Theme.signal, emphasized: session.state == .active) {
            HStack {
                Label(session.state == .active ? "Идёт ручная сессия" : "Ручная сессия выключена",
                      systemImage: session.state == .active ? "record.circle" : "pause.circle")
                    .font(.headline).foregroundStyle(session.state == .active ? Theme.warning : Theme.secondary)
                Spacer()
                if session.state == .active {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let seconds = Int(ceil(session.remaining(at: elapsed)))
                        Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                            .font(.title2.monospacedDigit()).foregroundStyle(Theme.signal)
                    }
                }
            }
            Picker("Выбранная категория", selection: $category) {
                ForEach(WorkActivityCategory.allCases) { option in Text(label(option)).tag(option) }
            }.disabled(!allowed || busy)
            Picker("Длительность", selection: $length) {
                ForEach(ManualWorkActivity.SessionLength.allCases) { option in
                    Text(String(option.rawValue) + " мин").tag(option)
                }
            }.disabled(!allowed || busy || session.state == .active)
            if session.state == .active {
                Text("Перед сменой деятельности выбери другую категорию вручную.").font(.caption)
                HStack {
                    Button("Остановить") { finish() }.buttonStyle(.borderedProminent)
                    Button("Отменить и удалить") { discard() }
                }
            } else {
                Button("Начать ручную сессию · " + String(length.rawValue) + " мин") { begin() }
                    .buttonStyle(.borderedProminent).disabled(!allowed || busy)
                if session.state == .finished && session.digest == nil {
                    Text("Нет полной минуты ни в одной категории; сохранять нечего.").font(.caption)
                }
            }
            Text("15 или 30 минут по выбору. При закрытии окна, потере активности сцены, смене профиля или прав незавершённая и несохранённая сессия уничтожается. Автозапуска нет.")
                .font(.caption).foregroundStyle(Theme.secondary)
            if !allowed { Text("Ручная сессия сейчас недоступна по текущим правам или состоянию окна.").font(.caption).foregroundStyle(Theme.warning) }
        }
    }

    private func buckets(_ digest: WorkActivityDigest) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Всего учтено: \(digest.totalMinutes) мин").font(.callout.weight(.medium))
            ForEach(digest.buckets, id: \.category) { bucket in
                HStack { Text(label(bucket.category)); Spacer(); Text("\(bucket.minutes) мин").monospacedDigit() }.font(.caption)
            }
        }
    }
    private func label(_ category: WorkActivityCategory) -> String {
        switch category {
        case .development: "Разработка"
        case .study: "Учёба"
        case .planning: "Планирование"
        case .communication: "Общение"
        case .reading: "Чтение"
        case .other: "Другое"
        }
    }
    private func begin() {
        guard allowed, !busy, session.state != .active else { return }
        capTask?.cancel(); sessionID = UUID(); capturedAt = nil; savedCurrent = false; notice = nil
        clockOrigin = ContinuousClock().now
        let selectedLength = length, id = sessionID
        session.begin(at: 0, category: category, length: selectedLength)
        capTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(selectedLength.seconds)); try Task.checkCancellation() }
            catch { return }
            guard sessionID == id else { return }
            if allowed { finish() } else { discard(clearSaved: true) }
        }
    }
    private func finish() {
        guard allowed, session.state == .active else { discard(); return }
        session.finish(at: elapsed)
        captureIfFinished()
    }
    private func captureIfFinished() {
        guard session.state == .finished else { return }
        if capturedAt == nil { capturedAt = Date() }
        capTask?.cancel(); capTask = nil
    }
    private func discard(clearSaved: Bool = false) {
        if clearSaved { saved = nil }
        ioID = UUID()
        capTask?.cancel(); capTask = nil; ioTask?.cancel(); ioTask = nil
        session.discard(); sessionID = nil; capturedAt = nil; savedCurrent = false; busy = false
    }
    private func save() {
        guard allowed, !savedCurrent, let digest = session.digest,
              let sessionID, let capturedAt else { return }
        perform { ticket in
            try await space.saveManualActivity(digest, session: sessionID, capturedAt: capturedAt,
                                               confidential: confidential)
            guard ioID == ticket, allowed, !Task.isCancelled else { return }
            let value = try await space.savedManualActivity(confidential: confidential)
            guard ioID == ticket, allowed, !Task.isCancelled else { return }
            saved = value; savedCurrent = true; notice = "Сохранена только последняя агрегированная сводка."
        }
    }
    private func perform(_ action: @escaping @MainActor (UUID) async throws -> Void) {
        guard !busy, !confidential, !space.networked else { return }
        let ticket = UUID()
        ioID = ticket; busy = true; notice = nil
        ioTask = Task { @MainActor in
            defer { if ioID == ticket { busy = false; ioTask = nil } }
            do {
                try Task.checkCancellation()
                guard ioID == ticket else { return }
                try await action(ticket)
            } catch is CancellationError {} catch {
                if ioID == ticket && !Task.isCancelled {
                    notice = "Не удалось выполнить локальную операцию. Проверь текущие права и хранилище."
                }
            }
        }
    }
}
