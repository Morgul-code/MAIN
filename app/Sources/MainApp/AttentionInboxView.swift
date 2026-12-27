import SwiftUI
import MainCore

/// Display within a single already-authorized source panel. The page-bound
/// callback still validates its grant generation and current snapshot in Workspace.
struct AttentionInboxView: View {
    let status: ObservationSourceStatus
    let entries: [ObservationJournalEntry]
    let assessment: AttentionAssessment
    let disabled: Bool
    let acknowledge: (Set<UUID>) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let groups = AttentionInbox.groups(status: status, entries: entries, assessment: assessment) {
                if groups.isEmpty {
                    Text("В текущем снимке нет непросмотренных событий. Это не означает, что все дела выполнены.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                ForEach(groups.prefix(20)) { group in
                    DashboardCard(tint: group.level == .urgent ? Theme.warning : Theme.signal) {
                        DashboardTag(title: level(group.level), tint: group.level == .urgent ? Theme.warning : Theme.signal)
                        Text(group.reasons.isEmpty ? "Новые метаданные" : group.reasons.map(AttentionInbox.reason).joined(separator: " · "))
                            .font(.callout.weight(.medium))
                        Text(group.nextStep).font(.caption)
                        DisclosureGroup("\(group.pendingIDs.count) непросмотренных · \(group.rows.count) связанных событий") {
                            ForEach(group.visibleRows) { event in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(AttentionInbox.kind(event.kind) + (group.pendingIDs.contains(event.id) ? "" : " · просмотрено ранее"))
                                        .font(.caption.weight(.medium))
                                    Text("Наблюдалось: " + event.observedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption2)
                                    if let due = event.dueAt { Text("Заданный срок: " + due.formatted()).font(.caption2) }
                                    if let start = event.startsAt, let end = event.endsAt {
                                        Text(start.formatted() + " — " + end.formatted()).font(.caption2)
                                    }
                                    Text("Событие #" + String(event.id.uuidString.prefix(8))).font(.caption2).foregroundStyle(Theme.secondary)
                                }.padding(.vertical, 3)
                            }
                            if group.rows.count > 20 { Text("Первые 20 из \(group.rows.count) событий группы.").font(.caption2) }
                        }.font(.caption)
                        if group.rows.count <= 20 {
                            Button("Просмотрено · эта группа") { acknowledge(group.pendingIDs) }
                                .buttonStyle(.bordered).disabled(disabled)
                        } else {
                            Button("Просмотрено · видимые события (до 20)") {
                                acknowledge(group.visiblePendingIDs)
                            }.buttonStyle(.bordered).disabled(disabled)
                        }
                    }
                }
                if groups.count > 20 { Text("Показано 20 из \(groups.count) групп; после просмотра появятся остальные.").font(.caption2) }
            } else {
                Text("Актуальный согласованный снимок недоступен. Обнови этот источник вручную; отсутствие данных не означает отсутствие событий.")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
        }
    }
    private func level(_ value: AttentionLevel) -> String {
        switch value {
        case .urgent: "Срочно"
        case .review: "Проверить"
        case .digest: "В обзор"
        case .routine: "Обычное"
        }
    }
}
