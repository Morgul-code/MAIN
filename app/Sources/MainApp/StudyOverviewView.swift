import SwiftUI
import MainCore
import MainDomain

struct StudyOverviewView: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace

    private var courses: [Record] {
        let now = Date()
        return space.operationalRecords(confidential: main.confidential, now: now)
            .filter { $0.current?.course != nil && $0.current?.category == .education &&
                ($0.current?.observed ?? .distantFuture) <= now }
            .sorted {
                let a = $0.current?.course, b = $1.current?.course
                func rank(_ c: Course?) -> Int {
                    if c?.deadline.map({ $0 < now }) == true { return 0 }
                    if c?.result.risk == true { return 1 }
                    if c?.deadline != nil { return 2 }
                    return 3
                }
                if rank(a) != rank(b) { return rank(a) < rank(b) }
                if a?.deadline != b?.deadline { return (a?.deadline ?? .distantFuture) < (b?.deadline ?? .distantFuture) }
                return ($0.current?.text ?? "") < ($1.current?.text ?? "")
            }
    }

    var body: some View {
        let rows = courses
        let now = Date()
        let upcoming = Schedule.day(now, plus: 7)
        let available = space.grants.memory && !space.grants.blockedContext.contains(.education) &&
            (space.connected || !rows.isEmpty)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DashboardTitle(title: "Учёба", subtitle: "Предметы, сроки и следующий шаг.", icon: "graduationcap")
                Button {
                    panel.start(nil, confidential: main.confidential)
                } label: { Label("Добавить предмет", systemImage: "plus").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(Theme.control)
                if !available {
                    DashboardEmpty(title: "Сводка недоступна", subtitle: "Нет доступных подтверждённых данных об учебе.", icon: "lock")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 8, alignment: .top)], spacing: 8) {
                        DashboardMetric(title: "Предметы", value: String(rows.count), icon: "books.vertical")
                        DashboardMetric(title: "Ниже порога", value: String(rows.filter { $0.current?.course?.result.risk == true }.count),
                                        icon: "exclamationmark.triangle", tint: Theme.warning)
                        DashboardMetric(title: "Сроки · 7 дней", value: String(rows.filter {
                            $0.current?.course?.deadline.map { $0 >= now && $0 < upcoming } ?? false
                        }.count), icon: "calendar", tint: Theme.signal)
                    }
                    DashboardSection("Предметы", count: rows.count)
                    if rows.isEmpty {
                        DashboardEmpty(title: "Пока нет предметов",
                                       subtitle: "Добавьте предмет и известные компоненты оценки. MAIN рассчитает итог без выдуманных баллов.",
                                       icon: "graduationcap")
                    }
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(rows.prefix(50)) { row in
                            if let d = row.current, let course = d.course { courseCard(row, draft: d, course: course) }
                        }
                    }
                    if rows.count > 50 {
                        Text("Ещё \(rows.count - 50) предметов в общем списке.").font(.caption).foregroundStyle(Theme.secondary)
                    }
                    Text("Только подтверждённые доступные записи. Неизвестные баллы и веса не считаются нулями; прогноз не является официальной оценкой.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func live(_ record: Record) -> Record? {
        guard let current = courses.first(where: { $0.id == record.id && $0.revision == record.revision }) else {
            panel.message = "Предмет изменился или недоступен."; return nil
        }
        return current
    }

    private func courseCard(_ record: Record, draft: Draft, course: Course) -> some View {
        let result = course.result
        let forecast = course.forecast()
        let expired = course.deadline.map { $0 < Date() } ?? false
        let tint = result.risk == true || expired ? Theme.warning : Theme.accent
        let known = course.parts.filter { !$0.score.isEmpty && !$0.percent.isEmpty }.count
        return DashboardCard(tint: tint, emphasized: result.risk == true || expired) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: draft.text).font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Label(course.deadline.map(Intent.dateText) ?? "Без срока подготовки", systemImage: "calendar")
                        .font(.caption).foregroundStyle(expired ? Theme.warning : Theme.secondary)
                }
                Spacer(minLength: 0)
                if let grade = result.grade {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(String(describing: grade)).font(.system(size: 28, weight: .bold, design: .rounded))
                            .monospacedDigit().foregroundStyle(tint)
                        Text("из \(course.scale)").font(.caption2).foregroundStyle(Theme.secondary)
                    }
                }
            }
            if result.risk == true {
                DashboardTag(title: "Ниже порога", icon: "exclamationmark.triangle", tint: Theme.warning)
            } else if let grade = result.grade {
                DashboardTag(title: result.risk == false ? "Порог достигнут" : "Порог неизвестен",
                             icon: result.risk == false ? "checkmark.circle" : "questionmark.circle", tint: Theme.secondary)
                DashboardBar(fraction: NSDecimalNumber(decimal: grade).doubleValue / Double(max(1, course.scale)), tint: Theme.accent)
            } else {
                if let lower = forecast.lower, let upper = forecast.upper {
                    DashboardTag(title: "Диапазон итога: \(lower)–\(upper)", icon: "chart.bar", tint: Theme.accent)
                } else {
                    DashboardTag(title: "Нужны данные формулы", icon: "exclamationmark.circle", tint: Theme.secondary)
                }
                DashboardBar(fraction: course.parts.isEmpty ? 0 : Double(known) / Double(course.parts.count))
                Text("Компоненты заполнены: \(known) из \(course.parts.count)")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Следующий шаг").foregroundStyle(Theme.secondary).font(.caption.weight(.medium))
                Text(verbatim: course.studyPlan).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button {
                    guard let current = live(record) else { return }
                    panel.select(current)
                } label: { Label("Открыть", systemImage: "arrow.up.right") }
                Spacer(minLength: 0)
                Button {
                    guard let current = live(record), !space.isQueued(current.id),
                          !main.confidential || current.current?.sensitivity == .device else { return }
                    do { panel.startTask(try Modules.preparation(current, minutes: panel.minutes, records: space.records)) }
                    catch { panel.message = Client.describe(error) }
                } label: { Text("Подготовиться…") }.buttonStyle(.borderedProminent).tint(Theme.control)
                    .disabled(space.isQueued(record.id) || (main.confidential && draft.sensitivity != .device))
            }.controlSize(.small)
        }
    }
}

/// Read-only memory home with verified, currently permitted records; it does not
/// create memory entries automatically or broaden the model's context grants.
struct MemoryOverviewView: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace

    private var entries: [Record] {
        space.operationalRecords(confidential: main.confidential)
            .filter { $0.current.map { !$0.isTask && $0.rules == nil && $0.observed <= Date() } == true }
            .sorted { ($0.current?.observed ?? .distantPast) > ($1.current?.observed ?? .distantPast) }
    }

    var body: some View {
        let rows = entries
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DashboardTitle(title: "Память", subtitle: "Локальные записи, которые вы можете проверить.", icon: "bookmark")
                Button {
                    panel.start(nil, confidential: main.confidential)
                } label: { Label("Добавить запись", systemImage: "plus").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(Theme.control)
                if !space.grants.memory {
                    DashboardEmpty(title: "Память недоступна", subtitle: "Доступ к памяти выключен.", icon: "lock")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 8, alignment: .top)], spacing: 8) {
                        DashboardMetric(title: "Доступных записей", value: String(rows.count), icon: "bookmark")
                        DashboardMetric(title: "Целей", value: String(rows.filter { $0.current?.kind == .goal }.count),
                                        icon: "target", tint: Theme.signal)
                        DashboardMetric(title: "Только на Mac", value: String(rows.filter { $0.current?.sensitivity == .device }.count),
                                        icon: "lock.shield", tint: Theme.secondary)
                    }
                    DashboardSection("Недавние записи", count: rows.count)
                    if rows.isEmpty {
                        DashboardEmpty(title: "Нет доступных записей", subtitle: "Добавьте запись или включите автопамять в списке.",
                                       icon: "bookmark")
                    }
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(rows.prefix(10)) { record in
                            if let d = record.current {
                                Button {
                                    guard let current = entries.first(where: { $0.id == record.id && $0.revision == record.revision }) else {
                                        panel.message = "Запись изменилась или недоступна."; return
                                    }
                                    panel.select(current)
                                } label: {
                                    DashboardCard {
                                        HStack {
                                            DashboardTag(title: d.kind.rawValue, icon: "bookmark")
                                            Spacer(minLength: 0)
                                            Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
                                        }
                                        Text(verbatim: d.text).font(.callout.weight(.medium))
                                            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                                        Text(d.category.rawValue + " · " + Intent.dateText(d.observed))
                                            .font(.caption).foregroundStyle(Theme.secondary)
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    Text("Эта сводка не расширяет разрешения моделей; доступность проверяется по текущим правам.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
