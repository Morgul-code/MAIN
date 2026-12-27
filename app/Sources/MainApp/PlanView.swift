import SwiftUI
import MainCore
import MainDomain

struct PlanView: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace
    @State private var dateOpen = false
    @State private var showEvening = false
    var body: some View {
        let visible = space.operationalRecords(confidential: main.confidential)
        let agenda = Planner.plan(visible, date: panel.date, days: panel.days)
        let focusSources = Set(space.usableRecords.map(\.id))
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    toolbar(agenda)
                    DashboardSection("Расписание", count: agenda.items.count)
                    if agenda.items.isEmpty {
                        DashboardEmpty(title: "Свободное расписание", subtitle: "Добавьте событие или задайте длительность задачи, чтобы MAIN предложил подходящее время.", icon: "calendar.badge.plus")
                    }
                    ForEach(agenda.items) { item in
                        if panel.days == 7, let start = item.booking.start,
                           agenda.items.first(where: { row in
                               row.booking.start.map { Schedule.day($0) == Schedule.day(start) } ?? false
                           })?.id == item.id {
                            DashboardSection(Planner.dateLabel(start))
                                .padding(.top, 5)
                        }
                        row(item, focusSources: focusSources)
                    }
                    planningIssues(agenda, records: visible)
                    if panel.days == 7 {
                        DashboardSection("Итоги недели")
                        weeklyReview(space.weekReview(confidential: main.confidential))
                    }
                    DashboardSection("Рабочий ритм")
                    FocusView(main: main)
                    DisclosureGroup("Нагрузка и свободное время") { PlanLoadView(agenda: agenda) }
                        .disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel, cardPadding: 14))
                    DashboardSection("Долгосрочный план")
                    GoalReviewView(main: main, panel: panel, space: space)
                    if Schedule.day(panel.date) == Schedule.day(.now) {
                        DisclosureGroup("Вечерняя сводка", isExpanded: $showEvening) {
                            Text(verbatim: Planner.evening(visible)).foregroundStyle(Theme.secondary).lineSpacing(5)
                                .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                        }.disclosureGroupStyle(FullWidthDisclosureStyle(cardColor: Theme.panel, cardPadding: 14))
                    }
                }.workspacePage()
            }
        }
    }

    private func toolbar(_ agenda: Agenda) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardTitle(title: panel.days == 1 ? "План дня" : "План недели", subtitle: "Расписание, задачи и время для работы", icon: "calendar")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { dateControls; planControls }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { dateControls; planControls }
            }
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "clock").foregroundStyle(Theme.accent)
                Text("\(Planner.clock(agenda.rules.from))–\(Planner.clock(agenda.rules.until)) МСК · перерыв \(agenda.rules.buffer) мин · до \(agenda.rules.maximum) гибких блоков")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !agenda.custom { Text("По умолчанию").font(.caption) }
            }.font(.callout).foregroundStyle(Theme.secondary)
        }
    }

    private var dateControls: some View {
        HStack(spacing: 6) {
            Button { panel.date = Schedule.day(panel.date, plus: -panel.days) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(PlanActionStyle()).accessibilityLabel("Предыдущий период")
            Button { dateOpen.toggle() } label: { Label(Planner.dateLabel(panel.date), systemImage: "calendar") }
                .buttonStyle(PlanActionStyle())
                .popover(isPresented: $dateOpen) {
                    DatePicker("Дата плана", selection: $panel.date, displayedComponents: .date)
                        .datePickerStyle(.graphical).environment(\.timeZone, Intent.zone).padding(15)
                        .onChange(of: panel.date) { dateOpen = false }
                }
            Button { panel.date = Schedule.day(panel.date, plus: panel.days) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(PlanActionStyle()).accessibilityLabel("Следующий период")
            Button("Сегодня") { panel.date = .now }.buttonStyle(PlanActionStyle())
        }
    }

    private var planControls: some View {
        HStack(spacing: 6) {
            Button("День") { panel.days = 1 }.buttonStyle(PlanActionStyle(selected: panel.days == 1))
            Button("Неделя") { panel.days = 7 }.buttonStyle(PlanActionStyle(selected: panel.days == 7))
            Button {
                let stored = space.operationalRecords(confidential: false).first { $0.current?.rules != nil }
                panel.switchTo(.memories); panel.start(stored, confidential: false)
                if stored == nil { panel.draft = Draft.entry(.rules, title: "Доступность на каждый день") }
            } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(PlanActionStyle()).disabled(main.confidential).help("Границы рабочего дня").accessibilityLabel("Границы рабочего дня")
            Button {
                var d = Draft("", kind: .task); d.booking = Booking(45)
                if main.confidential { d.sensitivity = .device }; panel.startTask(d)
            } label: { Label("Добавить блок", systemImage: "plus") }
                .buttonStyle(PlanActionStyle(primary: true))
        }
    }

    @ViewBuilder private func planningIssues(_ agenda: Agenda, records: [Record]) -> some View {
        if !agenda.notices.isEmpty {
            let missing = records.filter { agenda.missingDurations[$0.id] == $0.revision && $0.current?.isTask == true }
            let durationCount = agenda.notices.filter { $0.hasSuffix("Сколько минут займёт задача?") }.count
            DashboardCard(tint: Theme.warning) {
                HStack {
                    Label("Нужно уточнить", systemImage: "exclamationmark.circle").font(.headline)
                    Spacer(); DashboardTag(title: "\(agenda.notices.count)", tint: Theme.warning)
                }
                if durationCount > 0 {
                    Text("У \(durationCount) задач не указана длительность. Задайте время, чтобы распределить их по расписанию.")
                        .foregroundStyle(Theme.secondary).font(.callout)
                    ForEach(missing.prefix(3)) { record in
                        HStack {
                            Text(verbatim: record.current?.text ?? "Задача").lineLimit(2)
                            Spacer(minLength: 6)
                            Button("Указать время") {
                                panel.switchTo(.tasks); panel.start(record, confidential: main.confidential)
                                if panel.draft.booking == nil { panel.draft.booking = Booking(30) }
                            }.buttonStyle(PlanActionStyle())
                        }.padding(.vertical, 4)
                    }
                    if durationCount > 3 {
                        Button("Открыть задачи") { panel.switchTo(.tasks) }.buttonStyle(PlanActionStyle())
                    }
                }
                DisclosureGroup("Все замечания к расписанию") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(agenda.notices.enumerated()), id: \.offset) { _, notice in
                            Text(verbatim: notice).font(.callout).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }.padding(.top, 8)
                }
            }
        }
    }

    @ViewBuilder private func weeklyReview(_ review: WeekReview) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Недельная сводка · на сегодня").font(.title3.bold())
            if review.snapshotAvailable {
                HStack(spacing: 10) {
                    metric("Готово за 7 дней", review.completed, color: Theme.accent)
                    metric("Просрочено", review.overdue, color: review.overdue > 0 ? Theme.warning : Theme.secondary)
                    metric("Ближайшие сроки", review.nextDeadlines, color: Theme.secondary)
                }
                Text("Открыто задач: \(review.open) · без времени: \(review.unplanned) · без длительности: \(review.unknownDuration)")
                Text("Учёба: риск \(review.studyAtRisk) · неизвестен \(review.gradeUnknown)  |  Карьера: \(review.careerActive) активных, \(review.interviews) интервью")
                Text("Борьба: \(review.trainings) тренировок · \(review.recordedTrainingMinutes) мин записано · без длительности \(review.trainingWithoutDuration)")
                ForEach(review.alerts.prefix(12)) { item in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.record.current?.text ?? "").font(.headline)
                            Text(verbatim: item.detail).foregroundStyle(item.urgent ? Theme.warning : Theme.secondary)
                        }.fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Открыть") {
                            let section: LibraryModel.Section = item.record.current?.isTask == true ? .tasks :
                                (item.record.current?.course != nil ? .study : .jobs)
                            panel.switchTo(section)
                            panel.select(item.record)
                        }
                    }
                }
                if review.alerts.count > 12 { Text("Ещё \(review.alerts.count - 12) предупреждений; откройте соответствующий модуль.") }
                if review.omitted > 0 { Text("Не учтено недоступных или неподтверждённых записей: \(review.omitted)") }
                Text("Только локальные записи · без изменений и вызова модели.").font(.caption)
            } else {
                Text(verbatim: review.text)
            }
        }.font(.callout).foregroundStyle(Theme.secondary)
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func metric(_ label: String, _ value: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(value)).font(.title2.monospacedDigit().bold()).foregroundStyle(color)
            Text(label).font(.caption).foregroundStyle(Theme.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(Theme.background, in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func row(_ item: PlannedItem, focusSources: Set<UUID>) -> some View {
        if let at = item.booking.start, let end = item.booking.end, let d = item.record.current {
            VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(Planner.dateLabel(at)).font(.caption).foregroundStyle(Theme.secondary)
                    if Schedule.day(at) == Schedule.day(end) {
                        Text(Planner.interval(at, end)).monospacedDigit().bold()
                    } else {
                        Text(Planner.time(at) + " →").monospacedDigit().bold()
                        Text(Planner.dateLabel(end)).font(.caption).foregroundStyle(Theme.secondary)
                        Text(Planner.time(end)).monospacedDigit().bold()
                    }
                }.frame(width: 100, alignment: .leading)
                Capsule().fill(item.suggestion ? Theme.accent : Theme.secondary.opacity(0.65)).frame(width: 3)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: d.text).font(.headline)
                    Text(verbatim: (item.suggestion ? "Предложение · " : "") + item.reason).font(.callout)
                        .foregroundStyle(item.suggestion ? Theme.accent : Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            HStack {
                Spacer()
                if main.focus.snapshot().state == .idle,
                   item.booking.minutes <= 180,
                   focusSources.contains(item.id),
                   !main.confidential || d.sensitivity == .device {
                    Button("Таймер задачи") {
                        guard space.usableRecords.contains(where: { $0.id == item.id && $0.revision == item.record.revision }),
                              !main.confidential || d.sensitivity == .device else { return }
                        main.focus.start(minutes: item.booking.minutes, taskID: item.id, revision: item.record.revision)
                    }.buttonStyle(PlanActionStyle())
                }
                Button("Открыть") {
                    panel.switchTo(.tasks)
                    panel.select(item.record)
                }.buttonStyle(PlanActionStyle())
                if item.suggestion {
                    Button("В план…") {
                        do { try space.propose(item.mutation(origin: .editor)); panel.message = nil }
                        catch { panel.message = Client.describe(error) }
                    }.buttonStyle(PlanActionStyle(primary: true)).disabled(space.isQueued(item.id) || (main.confidential && d.sensitivity != .device))
                }
            }
            }.padding(12)
                .background(Theme.panel.opacity(0.64), in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.stroke) }
        }
    }
}

struct BookingForm: View {
    @Binding var draft: Draft
    let locked: Bool
    let options: [Record]
    var body: some View {
        Divider()
        Toggle("Планировать время", isOn: Binding(get: { draft.booking != nil }, set: {
            draft.booking = $0 ? Booking(45) : nil
        })).disabled(locked || draft.booking?.related != nil)
        if let block = Binding($draft.booking) {
            Picker("Блок", selection: block.type) {
                ForEach(BlockType.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.disabled(locked)
            Stepper("Длительность · \(block.wrappedValue.minutes) мин", value: block.minutes, in: 5...720, step: 5)
                .disabled(locked)
            Stepper("Дорога туда · \(block.wrappedValue.travel) мин", value: block.travel, in: 0...180, step: 5).disabled(locked)
            Stepper("Дорога обратно · \(block.wrappedValue.travelBack) мин", value: Binding(
                get: { block.wrappedValue.travelBack },
                set: { block.wrappedValue.returnTravel = $0 == block.wrappedValue.travel ? nil : $0 }
            ), in: 0...180, step: 5).disabled(locked)
            OptionalDate(title: "Время начала", value: block.start).disabled(locked)
            if block.wrappedValue.fixed {
                Text("Для обязательного блока и отдыха задайте время. После подтверждения перенос заблокирован.")
                    .foregroundStyle(Theme.secondary).font(.caption)
            } else {
                OptionalDate(title: "Начать не раньше", value: block.earliest)
                Picker("После выполнения", selection: block.after) {
                    Text("Нет зависимости").tag(UUID?.none)
                    ForEach(options) { row in
                        Text((row.current?.text ?? "") + " " + Intent.reference(row)).tag(Optional(row.id))
                    }
                }
                if block.wrappedValue.after != nil {
                    Text("MAIN предложит окно, когда предыдущая задача будет выполнена.")
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            TextField("Причина изменения", text: block.reason, axis: .vertical)
        }
    }
}

struct OptionalDate: View {
    let title: String
    @Binding var value: Date?
    var body: some View {
        Toggle(title, isOn: Binding(get: { value != nil }, set: {
            value = $0 ? Date(timeIntervalSince1970: ceil((Date.now.timeIntervalSince1970 + 300) / 300) * 300) : nil
        }))
        if let date = Binding($value) {
            DatePicker(title + " · МСК", selection: date, displayedComponents: [.date, .hourAndMinute])
        }
    }
}
