import SwiftUI
import MainCore
import MainDomain

struct TaskTriageView: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace
    @State private var filter: TaskTriage.Filter = .all

    var body: some View {
        let review = space.taskTriage(confidential: main.confidential)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DashboardTitle(title: "Задачи", subtitle: "Сначала то, что требует внимания.", icon: "checklist")
                Button {
                    panel.start(nil, confidential: main.confidential)
                } label: {
                    Label("Создать задачу", systemImage: "plus").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).tint(Theme.control)
                if review.available {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 8, alignment: .top)], spacing: 8) {
                        ForEach(TaskTriage.Filter.allCases, id: \.self) { option in
                            filterButton(option, review: review)
                        }
                    }
                    let rows = review.rows(filter)
                    DashboardSection(filter.rawValue, count: rows.count)
                    if rows.isEmpty {
                        DashboardEmpty(title: "Здесь пусто", subtitle: "В выбранной категории нет доступных задач. Выберите другой фильтр.",
                                       icon: "checkmark.circle")
                    }
                    LazyVStack(alignment: .leading, spacing: 9) {
                        ForEach(rows.prefix(50)) { item in taskCard(item) }
                    }
                    if rows.count > 50 {
                        Text("Ещё \(rows.count - 50) записей в общем списке задач.").foregroundStyle(Theme.secondary)
                    }
                    Text("Категории могут пересекаться. Учтены только доступные записи; порядок — обзор, не подтверждение свободного времени.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                } else {
                    DashboardEmpty(title: "Нет доступной сводки", subtitle: "Нет подтверждённого доступного снимка.", icon: "lock")
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func filterIcon(_ option: TaskTriage.Filter) -> String {
        switch option {
        case .overdue: "exclamationmark.triangle"
        case .today: "sun.max"
        case .blocked: "lock"
        case .unscheduled: "clock"
        case .all: "square.stack"
        }
    }

    private func filterTint(_ option: TaskTriage.Filter) -> Color {
        switch option {
        case .overdue, .blocked: Theme.warning
        case .today: Theme.signal
        default: Theme.accent
        }
    }

    private func filterButton(_ option: TaskTriage.Filter, review: TaskTriage) -> some View {
        let selected = filter == option
        let tint = filterTint(option)
        return Button {
            filter = option
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: filterIcon(option)).foregroundStyle(tint)
                    Spacer(minLength: 0)
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(tint) }
                }.font(.caption)
                Text(String(review.rows(option).count))
                    .font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                Text(option.rawValue).font(.caption).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Theme.secondary)
            }
            .padding(10).frame(maxWidth: .infinity, minHeight: 81, alignment: .leading)
            .background(selected ? tint.opacity(0.13) : Theme.panel, in: RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(selected ? tint.opacity(0.55) : Theme.stroke) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.rawValue + ": \(review.rows(option).count)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func live(_ item: TaskTriage.Item) -> TaskTriage.Item? {
        guard let current = space.taskTriage(confidential: main.confidential).items
            .first(where: { $0.id == item.id && $0.record.revision == item.record.revision }) else {
            panel.message = "Запись изменилась или недоступна."; return nil
        }
        return current
    }

    private func taskCard(_ item: TaskTriage.Item) -> some View {
        let attention = item.overdue || item.blocked
        let tint = attention ? Theme.warning : item.today ? Theme.signal : Theme.accent
        return DashboardCard(tint: tint, emphasized: attention || item.today) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: item.blocked ? "lock.circle.fill" : item.overdue ? "exclamationmark.circle.fill" : "circle")
                    .foregroundStyle(tint).font(.system(size: 17)).padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: item.record.current?.text ?? "").font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Label(item.due.map(Intent.dateText) ?? "Без срока", systemImage: "calendar")
                        .foregroundStyle(Theme.secondary).font(.caption)
                    DashboardTag(title: item.priority.rawValue, icon: "flag", tint: item.priority == .high ? Theme.signal : Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            if !item.labels.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 5, alignment: .leading)], spacing: 5) {
                    ForEach(item.labels, id: \.self) { label in
                        DashboardTag(title: label, tint: attention ? Theme.warning : Theme.secondary)
                    }
                }
            }
            HStack(spacing: 8) {
                Button {
                    guard let current = live(item) else { return }
                    panel.select(current.record)
                } label: { Label("Открыть", systemImage: "arrow.up.right") }
                Spacer(minLength: 0)
                Button {
                    guard let current = live(item), !current.blocked,
                          var data = current.record.current,
                          !space.isQueued(current.id), !main.confidential || data.sensitivity == .device else { return }
                    panel.select(current.record)
                    data.audience = nil
                    data.done = true
                    panel.draft = data
                    panel.propose(in: space)
                    panel.draft = current.record.current ?? data
                } label: { Label("Завершить…", systemImage: "checkmark") }
                    .buttonStyle(.borderedProminent).tint(Theme.control)
                    .disabled(item.blocked || space.isQueued(item.id) ||
                              (main.confidential && item.record.current?.sensitivity != .device))
            }.controlSize(.small)
        }
    }
}
