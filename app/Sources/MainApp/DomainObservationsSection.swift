import SwiftUI
import MainCore

/// Independent local-only sources. Opening this panel shows permissions;
/// no domain records are read before the respective source is enabled.
@MainActor struct DomainObservationsSection: View {
    let space: Workspace
    let confidential: Bool
    @State private var pages: [DomainObservationPage] = []
    @State private var operation: Task<Void, Never>?
    @State private var busy = false
    @State private var notice: String?
    @State private var expanded = false

    private struct Key: Hashable {
        let profile: UUID
        let generation: Int
        let confidential: Bool
        let available: Bool
    }
    private var key: Key {
        .init(profile: space.navigationIdentity, generation: space.generation,
              confidential: confidential, available: !space.busy && space.approval == nil)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Только уже сохранённые записи MAIN, доступные по текущим правам. Никаких запросов к университету, фитнес-сервисам или моделям.")
                    .font(.caption).foregroundStyle(Theme.secondary)
                ForEach(pages, id: \.source) { page in
                    if space.domainObservationCurrent(page, confidential: confidential) {
                        sourceCard(page)
                    }
                }
                if let notice { Text(notice).font(.caption).foregroundStyle(Theme.secondary) }
                if busy { ProgressView().controlSize(.small) }
            }.padding(.top, 8)
        } label: { Label("Учёба, дневник спорта и цели", systemImage: "list.bullet.clipboard").font(.headline) }
        .task(id: key) {
            pages = []; notice = nil
            try? await reload()
        }
        .onDisappear { operation?.cancel(); operation = nil; busy = false; pages = [] }
    }

    private func title(_ source: DomainObservationSource) -> String {
        switch source {
        case .university: "Учёба · записи предметов"
        case .training: "Спорт · доступный дневник"
        case .goals: "Цели · учебные, карьерные и проектные"
        }
    }
    private func detail(_ source: DomainObservationSource) -> String {
        switch source {
        case .university:
            "Изменения записи предмета, заданные в ней сроки и риск только при полной локальной формуле с известным порогом. Это не официальные оценки и не LMS."
        case .training:
            "Даты известных записей о тренировках. Сигнал после семи дней с последней доступной записи говорит о дневнике, а не об отсутствии реальных тренировок, состоянии здоровья или восстановлении."
        case .goals:
            "Разрешённые цели учёбы, карьеры, проектов, спорта и распорядка. Срок пересмотра и ближайший явный срок текущего незавершённого шага, если он доступен. Личные и финансовые категории исключены."
        }
    }

    private func sourceCard(_ page: DomainObservationPage) -> some View {
        DashboardCard(tint: Theme.signal) {
            HStack {
                Text(title(page.source)).font(.headline)
                Spacer()
                DashboardTag(title: page.status.health == .disabled ? "Выключено" :
                    !page.allowed ? "Доступ закрыт" : page.status.health == .idle ? "Ожидает снимка" : "Локальный снимок",
                             tint: page.allowed && page.status.health != .disabled ? Theme.signal : Theme.secondary)
            }
            Text(detail(page.source)).font(.caption).foregroundStyle(Theme.secondary)
            if !page.allowed {
                Text("Текущие права или категория памяти не разрешают чтение.").font(.caption).foregroundStyle(Theme.warning)
            }
            if page.status.health == .disabled {
                Button("Разрешить этот источник") {
                    perform { try await space.enableDomainObservation(page.source, confidential: confidential) }
                }.disabled(busy || !page.allowed)
            } else {
                HStack {
                    Button("Обработать вручную") {
                        perform {
                            let receipt = try await space.refreshDomainObservation(page.source, confidential: confidential)
                            notice = "Новых: \(receipt.accepted), без изменений: \(receipt.duplicates). Модели не вызывались."
                        }
                    }.buttonStyle(.borderedProminent).disabled(busy || !page.allowed)
                    Button("Отключить и очистить") {
                        perform { try await space.disableDomainObservation(page.source, confidential: confidential) }
                    }.disabled(busy)
                }
                if let last = page.status.lastAttempt {
                    Text("Последняя обработка: " + last.formatted(date: .abbreviated, time: .shortened)).font(.caption2)
                }
                if page.dataAvailable == false {
                    Text("Нет доступного подтверждённого снимка. Это не означает отсутствие учёбы, тренировок или целей.")
                        .font(.caption).foregroundStyle(Theme.warning)
                }
                if page.allowed && page.dataAvailable == true {
                    let reasons = Set(page.attention.groups.flatMap(\.reasons))
                    Text("Непросмотрено: \(page.pending.count) · значимых групп: \(page.attention.groups.filter { $0.level != .routine }.count)")
                        .font(.caption.weight(.medium))
                    if reasons.contains(.localGradeBelowThreshold) { signal("Полный локальный расчёт ниже заданного порога") }
                    if reasons.contains(.trainingDiaryGap) { signal("С последней доступной записи дневника прошло семь дней или больше") }
                    if reasons.contains(.goalReviewDue) { signal("Наступил заданный срок пересмотра цели") }
                    if reasons.contains(.deadlineNear) { signal("Есть заданный срок в ближайшие 24 часа") }
                    if reasons.contains(.overdue) { signal("Есть заданный срок, который прошёл") }
                    if !page.pending.isEmpty {
                        Button("Отметить видимые события просмотренными") {
                            perform {
                                try await space.acknowledgeDomainObservation(Set(page.pending.map { $0.event.id }),
                                    page: page, confidential: confidential)
                            }
                        }.disabled(busy)
                    }
                }
            }
        }
    }

    private func signal(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(Theme.warning)
    }
    private func reload() async throws {
        let request = key
        var result: [DomainObservationPage] = []
        guard !confidential, !space.networked else { return }
        for source in DomainObservationSource.allCases {
            try Task.checkCancellation()
            result.append(try await space.domainObservationPage(source, confidential: confidential))
        }
        guard request == key, !Task.isCancelled else { return }
        pages = result
    }
    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy, !confidential, !space.networked else { return }
        busy = true; notice = nil
        operation = Task { @MainActor in
            defer { busy = false; operation = nil }
            do {
                try await action()
                try Task.checkCancellation()
                try await reload()
            } catch is CancellationError {} catch {
                if !Task.isCancelled { notice = "Снимок недоступен, права изменились или превышен лимит журнала. Старые данные не заменены." }
            }
        }
    }
}
