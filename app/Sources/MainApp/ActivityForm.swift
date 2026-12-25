import SwiftUI
import MainDomain
import MainCore

struct ActivityForm: View {
    @Binding var draft: Draft
    var body: some View {
        if let c = Binding($draft.course) { StudyFields(course: c) }
        if let j = Binding($draft.vacancy) { JobFields(job: j) }
        if let w = Binding($draft.training) { SportFields(workout: w) }
        if let r = Binding($draft.rules) {
            Stepper("Начало · " + Planner.clock(r.wrappedValue.from), value: r.from, in: 0...1410, step: 15)
            Stepper("Конец · " + Planner.clock(r.wrappedValue.until), value: r.until, in: 30...1440, step: 15)
            Stepper("Перерыв · \(r.wrappedValue.buffer) мин", value: r.buffer, in: 0...90, step: 5)
            Stepper("Гибких блоков в день · \(r.wrappedValue.maximum)", value: r.maximum, in: 1...10)
            Picker("Приоритет категории", selection: r.focus) {
                ForEach(MemoryCategory.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Text("Действует каждый день в московском часовом поясе. Перерывы добавляются ко времени в пути.")
                .foregroundStyle(Theme.secondary).font(.caption)
        }
    }
}

private struct StudyFields: View {
    @Binding var course: Course
    var body: some View {
        HStack {
            Picker("Шкала", selection: $course.scale) {
                ForEach([5, 10, 100], id: \.self) { Text(String($0)).tag($0) }
            }
            TextField("Порог", text: $course.threshold).frame(width: 90)
        }
        Picker("Округление", selection: $course.rounding) {
            Text("Неизвестно").tag(GradeRounding?.none)
            ForEach(GradeRounding.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }
        Text("Компоненты · оставьте неизвестные поля пустыми").font(.caption)
        ForEach($course.parts) { $part in
            let id = part.id
            HStack {
                TextField("Компонент", text: $part.title)
                TextField("Балл", text: $part.score).frame(width: 60)
                TextField("Вес, %", text: $part.percent).frame(width: 66)
                Button { course.parts.removeAll { $0.id == id } } label: { Image(systemName: "minus.circle") }
            }
        }
        Button("Добавить компонент") { course.parts.append(GradePart("")) }.disabled(course.parts.count >= 30)
        Text(course.result.message).foregroundStyle(course.result.risk == true ? Theme.warning : Theme.accent)
            .fixedSize(horizontal: false, vertical: true)
        OptionalDate(title: "Дедлайн подготовки", value: $course.deadline)
        TextField("План подготовки", text: $course.preparation, axis: .vertical)
    }
}

private struct JobFields: View {
    @Binding var job: Vacancy
    var body: some View {
        TextField("Стек через запятую", text: $job.stack)
        TextField("Уровень", text: $job.level)
        Picker("Формат", selection: $job.format) {
            ForEach(WorkFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        Picker("Приоритет", selection: $job.priority) {
            ForEach(Priority.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        Picker("Этап", selection: $job.stage) {
            ForEach(Stage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        TextField("Ссылка HTTPS без параметров", text: $job.url)
        Toggle("Источник проверен вручную", isOn: Binding(get: { job.checked != nil }, set: { job.checked = $0 ? .now : nil }))
        if let checked = Binding($job.checked) {
            DatePicker("Когда проверен", selection: checked, in: ...Date.now)
        }
        OptionalDate(title: "Срок", value: $job.deadline)
        TextField("Черновик отклика", text: $job.letter, axis: .vertical).lineLimit(3...10)
        Text("Этапы фиксируются со слов владельца. Отправка и проверка ссылок отключены.")
            .font(.caption).foregroundStyle(Theme.secondary)
    }
}

private struct SportFields: View {
    @Binding var workout: Training
    var body: some View {
        number("Длительность в минутах", $workout.minutes, max: 720)
        TextField("Приёмы", text: $workout.techniques)
        TextField("Позиции", text: $workout.positions)
        TextField("Получилось", text: $workout.success, axis: .vertical)
        TextField("Трудности", text: $workout.difficulty, axis: .vertical)
        number("Нагрузка от 1 до 10", $workout.load, max: 10)
        number("Восстановление от 1 до 10", $workout.recovery, max: 10)
        TextField("Следующая цель", text: $workout.next, axis: .vertical)
        Text("Неизвестные значения можно пропустить. Укажите дату тренировки в поле «Дата сведений».")
            .font(.caption).foregroundStyle(Theme.secondary)
    }
    private func number(_ label: String, _ value: Binding<Int?>, max: Int) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("–", text: Binding(get: { value.wrappedValue.map(String.init) ?? "" }, set: { text in
                if text.isEmpty { value.wrappedValue = nil }
                else if let amount = Int(text), (1...max).contains(amount) { value.wrappedValue = amount }
            })).frame(width: 65)
        }
    }
}

struct CareerFilters: View {
    @Bindable var panel: LibraryModel
    var body: some View {
        HStack {
            TextField("Стек", text: $panel.stack)
            TextField("Уровень", text: $panel.level)
        }
        Picker("Формат", selection: $panel.format) {
            Text("Любой формат").tag(WorkFormat?.none)
            ForEach(WorkFormat.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }.labelsHidden()
        Picker("Этап", selection: $panel.stage) {
            Text("Все этапы").tag(Stage?.none)
            ForEach(Stage.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }.labelsHidden()
    }
}

struct ModuleActions: View {
    @Bindable var main: Client
    @Bindable var panel: LibraryModel
    let space: Workspace
    let item: Record
    let data: Draft
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let course = data.course {
                GradeForecastView(course: course).id(item.id)
            }
            if let job = data.vacancy {
                Text(Modules.advice(data, records: space.usableRecords)).fixedSize(horizontal: false, vertical: true)
                if job.letter.isEmpty {
                    Button("Подготовить черновик…") {
                        panel.start(item, confidential: main.confidential)
                        panel.draft.vacancy?.letter = Modules.letter(data, records: space.usableRecords)
                    }
                }
            }
            HStack {
                Stepper("\(panel.minutes) мин", value: $panel.minutes, in: 5...720, step: 5)
                Spacer()
                Button(data.training != nil ? "Запланировать тренировку…" : data.kind == .goal ? "Выделить время для цели…" : "Выделить время на подготовку…") {
                    do { panel.startTask(try Modules.preparation(item, minutes: panel.minutes, records: space.records)) }
                    catch { panel.message = Client.describe(error) }
                }
            }
        }.padding(12).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .disabled(space.isQueued(item.id) || (main.confidential && data.sensitivity != .device))
    }
}
