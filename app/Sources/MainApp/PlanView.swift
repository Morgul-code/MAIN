import SwiftUI
import MainCore
import MainDomain

struct PlanView: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace
    var body: some View {
        let agenda = Planner.plan(space.records, date: panel.date, days: panel.days)
        let focusSources = Set(space.usableRecords.map(\.id))
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                DatePicker("План", selection: $panel.date, displayedComponents: .date).labelsHidden()
                    .environment(\.timeZone, Intent.zone)
                Button("Сегодня") { panel.date = .now }
                Picker("Период", selection: $panel.days) {
                    Text("День").tag(1)
                    Text("7 дней").tag(7)
                }.labelsHidden().pickerStyle(.segmented).tint(Theme.control).frame(width: 142)
                Spacer()
            }
            HStack {
                Button("Границы дня…") {
                    let stored = space.records.first { $0.current?.rules != nil }
                    panel.switchTo(.memories)
                    panel.start(stored, confidential: false)
                    if stored == nil { panel.draft = Draft.entry(.rules, title: "Доступность на каждый день") }
                }.disabled(main.confidential)
                Button("Добавить блок…") {
                    var d = Draft("", kind: .task)
                    d.booking = Booking(45)
                    if main.confidential { d.sensitivity = .device }
                    panel.startTask(d)
                }.buttonStyle(.borderedProminent).tint(Theme.control)
            }
            }.padding(.horizontal, 18).padding(.vertical, 12)
            HStack {
                Text("\(Planner.clock(agenda.rules.from))–\(Planner.clock(agenda.rules.until)) МСК · перерыв \(agenda.rules.buffer) мин · до \(agenda.rules.maximum) гибких блоков")
                Spacer()
                Text(agenda.custom ? "Фокус · \(agenda.rules.focus.rawValue)" : "Предварительные границы")
            }.font(.callout).foregroundStyle(Theme.secondary).padding(.horizontal, 22).padding(.bottom, 14)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    FocusView(main: main)
                    DisclosureGroup("Нагрузка и свободное время") { PlanLoadView(agenda: agenda) }
                        .padding(12).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                    GoalReviewView(main: main, panel: panel, space: space)
                    if panel.days == 7 {
                        weeklyReview(space.weekReview(confidential: main.confidential))
                        Divider().padding(.vertical, 6)
                    }
                    if agenda.items.isEmpty {
                        Text("Пока нет блоков на этот период.").font(.title3.bold())
                        Text("Добавьте обязательное событие или укажите длительность задачи. MAIN предложит окна с учётом перерывов.")
                            .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(agenda.items) { item in
                        row(item, focusSources: focusSources)
                    }
                    ForEach(Array(agenda.notices.enumerated()), id: \.offset) { _, notice in
                        Text(verbatim: notice).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
                    }
                    if Schedule.day(panel.date) == Schedule.day(.now) {
                        Divider().padding(.vertical, 6)
                        Text("Вечерняя сводка").font(.headline)
                        Text(verbatim: Planner.evening(space.records)).foregroundStyle(Theme.secondary).lineSpacing(5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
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
                Rectangle().fill(item.suggestion ? Theme.accent : Theme.secondary).frame(width: 3)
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
                    Button("Фокус") {
                        guard space.usableRecords.contains(where: { $0.id == item.id && $0.revision == item.record.revision }),
                              !main.confidential || d.sensitivity == .device else { return }
                        main.focus.start(minutes: item.booking.minutes, taskID: item.id, revision: item.record.revision)
                    }
                }
                Button("Открыть") {
                    panel.switchTo(.tasks)
                    panel.select(item.record)
                }
                if item.suggestion {
                    Button("В план…") {
                        do { try space.propose(item.mutation(origin: .editor)); panel.message = nil }
                        catch { panel.message = Client.describe(error) }
                    }.disabled(space.isQueued(item.id) || (main.confidential && d.sensitivity != .device))
                }
            }
            }.padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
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
