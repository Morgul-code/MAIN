import SwiftUI
import MainCore
import MainDomain

/// The caller may supply ONLY a previously opened, currently authorized
/// Gmail inbox cache from its live session. No connector is accessed here.
/// Re-evaluate the supplied cache for profile changes / disconnection.
struct MorningBriefingView: View {
    let space: Workspace
    let confidential: Bool
    var gmail: GmailInbox? = nil
    var mailEnabled = true
    let openRecord: (UUID, Int) -> Void
    let openTasks: () -> Void
    let openPlan: () -> Void
    let openMail: () -> Void

    @State private var page: Workspace.MorningBriefingPage?
    @State private var marked = false
    @State private var error: String?
    @State private var showAllDeadlines = false
    @State private var showAllChanges = false
    @State private var showAllMeetings = false
    @State private var showAllFocus = false
    @State private var showAllSignals = false
    @State private var showAllWindows = false

    private struct RefreshKey: Hashable {
        let profile: UUID
        let confidential: Bool
        let generation: Int
        let connected: Bool
        let busy: Bool
        let pending: Bool
    }
    private var key: RefreshKey {
        .init(profile: space.navigationIdentity, confidential: confidential,
              generation: space.generation, connected: space.connected,
              busy: space.busy, pending: space.approval != nil)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let page, space.isMorningBriefingCurrent(page, confidential: confidential) {
                    let brief = page.brief
                    heading(brief)
                    if brief.available {
                        if brief.taskDataAvailable {
                            focus(brief)
                            metrics(brief)
                            agenda(brief)
                            windows(brief)
                        }
                        if brief.memoryDataAvailable || brief.taskDataAvailable { deadlines(brief) }
                        if !brief.moduleSignals.isEmpty { signals(brief) }
                        missed(brief)
                        mail
                        Text(brief.deviceOnly
                             ? "Сводка ограничена доступными записями «Только на Mac». Внешние календари и почта не запрашиваются."
                             : "Сводка построена из видимых подтверждённых записей MAIN. Внешние календари не проверены; новые данные из сервисов не запрашивались.")
                            .font(.caption).foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        DashboardEmpty(title: "Нет доступных данных", subtitle: "Подтверждённый локальный снимок пока недоступен. Это не означает, что дел и встреч нет.", icon: "lock")
                    }
                    if let error { Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Theme.warning) }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 180)
                }
            }.workspacePage()
        }
        // Scope changes cannot leave a previous owner's snapshot on screen.
        .id(key.profile)
        .onAppear { reload() }
        .onChange(of: key) { reload() }
    }

    private func reload() {
        page = space.morningBriefing(confidential: confidential)
        marked = false; error = nil
        showAllDeadlines = false; showAllChanges = false; showAllMeetings = false
        showAllFocus = false; showAllWindows = false; showAllSignals = false
    }

    private func heading(_ brief: MorningBriefing) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(greeting(brief.date)).font(.system(size: 31, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Обновить локальную сводку без сетевых запросов")
                    .accessibilityLabel("Обновить локальную сводку")
            }
            Text(dateLabel(brief.date)).font(.callout).foregroundStyle(Theme.secondary)
            if brief.taskDataAvailable {
                HStack(spacing: 8) {
                    Button(action: openTasks) { Label("Мои задачи", systemImage: "checklist") }
                        .buttonStyle(PlanActionStyle(primary: true))
                    Button(action: openPlan) { Label("План дня", systemImage: "calendar") }
                        .buttonStyle(PlanActionStyle())
                }
            }
            if let next = brief.meetings.first(where: { !$0.late }) {
                Text("Ближайшее по плану: " + next.title)
                    .font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Theme.accent)
            }
        }
    }

    private func greeting(_ now: Date) -> String {
        switch Schedule.minute(now) / 60 {
        case 5..<12: "Доброе утро"
        case 12..<18: "Добрый день"
        case 18..<23: "Добрый вечер"
        default: "Ночная сводка"
        }
    }

    private func dateLabel(_ now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.timeZone = Intent.zone
        formatter.dateFormat = "EEEE, d MMMM"
        return formatter.string(from: now).capitalized + " · " + Planner.time(now) + " МСК"
    }

    private func metrics(_ brief: MorningBriefing) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 8) { metricCards(brief) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 8)], spacing: 8) { metricCards(brief) }
        }
    }

    @ViewBuilder private func metricCards(_ brief: MorningBriefing) -> some View {
        metric("На сегодня", brief.openTodayCount, tint: Theme.signal, detail: "Включая просроченные")
        metric("Просрочено", brief.overdueCount, tint: brief.overdueCount > 0 ? Theme.warning : Theme.secondary)
        metric("Готово сегодня", brief.completedTodayCount, tint: Theme.accent)
        if brief.noDurationCount > 0 {
            metric("Без длительности", brief.noDurationCount, tint: Theme.secondary, detail: "Среди дел на сегодня")
        }
    }

    private func metric(_ title: String, _ value: Int, tint: Color, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.medium))
                .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            Text(String(value)).font(.system(size: 24, weight: .semibold)).monospacedDigit()
                .foregroundStyle(tint)
            if let detail {
                Text(detail).font(.caption2).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(11).frame(minWidth: 106, maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
            .background(Theme.panel.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityElement(children: .combine)
    }

    private func agenda(_ brief: MorningBriefing) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            section("Сегодня по времени", button: "Весь план", action: openPlan)
            if brief.meetings.isEmpty {
                DashboardEmpty(title: "Нет сохранённых блоков", subtitle: "В доступном локальном плане на сегодня ничего не назначено.", icon: "calendar")
            } else {
                ForEach(showAllMeetings ? brief.meetings : Array(brief.meetings.prefix(5))) { entry in
                    row(entry, badge: entry.late ? "Время прошло" : nil,
                        icon: "calendar")
                }
                moreButton(brief.meetings.count, count: 5, expanded: $showAllMeetings)
            }
        }
    }

    private func focus(_ brief: MorningBriefing) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            section("Следующий шаг", button: "Все задачи", action: openTasks)
            if brief.focusCandidates.isEmpty {
                DashboardEmpty(title: "Срочных действий в выборке нет",
                               subtitle: "Среди доступных неназначенных задач нет срока сегодня или высокого приоритета.",
                               icon: "checkmark.circle")
            } else {
                ForEach(showAllFocus ? brief.focusCandidates : Array(brief.focusCandidates.prefix(4))) { entry in
                    row(entry, badge: entry.time.map(compactDate), icon: entry.late ? "exclamationmark.circle" : "flag")
                }
                moreButton(brief.focusCandidates.count, count: 4, expanded: $showAllFocus)
            }
        }
    }

    private func deadlines(_ brief: MorningBriefing) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            DashboardSection("Просроченные и ближайшие сроки", count: brief.deadlines.count)
            Text("Сегодня и 6 следующих дней").font(.caption).foregroundStyle(Theme.secondary)
            if brief.deadlines.isEmpty {
                Text("Ближайших и просроченных сроков среди доступных записей не найдено.")
                    .foregroundStyle(Theme.secondary).font(.callout)
            } else {
                ForEach(showAllDeadlines ? brief.deadlines : Array(brief.deadlines.prefix(5))) { entry in
                    row(entry, badge: entry.time.map(compactDate), icon: entry.kind == .course ? "graduationcap" :
                            entry.kind == .job ? "briefcase" : "flag")
                }
                moreButton(brief.deadlines.count, count: 5, expanded: $showAllDeadlines)
            }
        }
    }

    private func signals(_ brief: MorningBriefing) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            DashboardSection("Важное из модулей", count: brief.moduleSignals.count)
            ForEach(showAllSignals ? brief.moduleSignals : Array(brief.moduleSignals.prefix(4))) { entry in
                row(entry, badge: nil, icon: entry.kind == .course ? "graduationcap" :
                    entry.kind == .job ? "briefcase" : "heart.text.square")
            }
            moreButton(brief.moduleSignals.count, count: 4, expanded: $showAllSignals)
        }
    }

    private func windows(_ brief: MorningBriefing) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            section("Окна в локальном плане", button: "Планировать", action: openPlan)
            if brief.windows.isEmpty {
                Text("До конца видимого рабочего дня нет окна от 15 минут.")
                    .foregroundStyle(Theme.secondary).font(.callout)
            } else {
                ForEach(showAllWindows ? brief.windows : Array(brief.windows.prefix(4))) { slot in
                    HStack {
                        Image(systemName: "clock").foregroundStyle(Theme.accent)
                        Text(Planner.interval(slot.start, slot.end)).font(.headline.monospacedDigit())
                        Spacer()
                        Text("\(slot.minutes) мин").foregroundStyle(Theme.secondary).font(.callout)
                    }.padding(12).background(Theme.rail, in: RoundedRectangle(cornerRadius: 10))
                }
                moreButton(brief.windows.count, count: 4, expanded: $showAllWindows)
            }
            Text((brief.customDayRules ? "Ваши" : "Предварительные") + " границы дня: " +
                 Planner.clock(brief.dayRules.from) + "–" + Planner.clock(brief.dayRules.until) +
                 ". Учтены дорога и перерыв. Это интервалы между видимыми блоками, не гарантия свободного времени.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func missed(_ brief: MorningBriefing) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Что я пропустил?").font(.title3.bold())
                Spacer(minLength: 0)
                if !marked {
                    Button("Просмотрено") {
                        guard let page else { return }
                        do {
                            try space.markMorningBriefingViewed(page, confidential: confidential)
                            marked = true; error = nil
                        } catch { self.error = "Не удалось отметить просмотр. Обновите сводку." }
                    }.buttonStyle(.bordered)
                        .help("Сохранить отметку просмотра только в локальном профиле")
                } else {
                    Label("Просмотрено", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Theme.accent).font(.caption)
                }
            }
            if let since = brief.since {
                Text("После отметки " + Intent.dateText(since)).font(.caption).foregroundStyle(Theme.secondary)
                if brief.changes.isEmpty {
                    Text("В доступных сохранённых записях изменений и истёкших сроков после этой отметки не найдено.")
                        .font(.callout).foregroundStyle(Theme.secondary)
                } else {
                    ForEach(showAllChanges ? brief.changes : Array(brief.changes.prefix(5))) { change in
                        row(change.entry, badge: change.reasons.map(\.rawValue).joined(separator: " · "),
                            icon: change.reasons.contains(.completed) ? "checkmark.circle" : "clock.arrow.circlepath")
                    }
                    moreButton(brief.changes.count, count: 5, expanded: $showAllChanges)
                }
            } else {
                DashboardEmpty(title: "Первая отметка", subtitle: "Отметьте сводку просмотренной. После этого MAIN покажет изменения в доступных записях и прошедшие сроки. До первой отметки историю не угадываем.", icon: "clock.arrow.circlepath")
            }
            Text("Удалённые и недоступные записи не перечисляются. Прошедшее окно не доказывает, что встреча была пропущена.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var mail: some View {
        if mailEnabled, !confidential, let inbox = gmail {
            let unread = inbox.messages.filter(\.unread)
            let important = inbox.messages.filter(\.important)
            // Preserve Gmail's loaded order within each group. An unread
            // important message occurs once, not as two copied entries.
            let priorityHeaders = important + unread.filter { !$0.important }
            VStack(alignment: .leading, spacing: 10) {
                section("Почта", button: "Открыть Gmail", action: openMail)
                Text("\(unread.count) непрочитанных · \(important.count) важных или отмеченных" +
                     " · из \(inbox.messages.count) загруженных" + (inbox.hasMore ? " · выборка неполная" : ""))
                    .font(.headline).fixedSize(horizontal: false, vertical: true)
                Text("Локальная копия заголовков от " + Intent.dateText(inbox.fetched))
                    .font(.caption).foregroundStyle(Theme.secondary)
                ForEach(priorityHeaders.prefix(5)) { header in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: header.subject).font(.headline).lineLimit(2)
                        Text(verbatim: header.sender).font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                        HStack(spacing: 8) {
                            if header.important { Label("Важное / отмеченное", systemImage: "star.fill").foregroundStyle(Theme.signal) }
                            if header.unread { Label("Непрочитано", systemImage: "circle.fill").foregroundStyle(Theme.accent) }
                        }.font(.caption)
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.rail, in: RoundedRectangle(cornerRadius: 10))
                }
                if priorityHeaders.count > 5 {
                    Text("Ещё \(priorityHeaders.count - 5) в загруженной выборке").font(.caption).foregroundStyle(Theme.secondary)
                }
                Text("Только уже открытая выборка Gmail. Почта не запрошена заново и не передана модели.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
        } else if mailEnabled && !confidential {
            DashboardCard {
                section("Почта", button: "Открыть Gmail", action: openMail)
                Text("В этом сеансе ещё нет свежего списка входящих. Откройте Gmail, чтобы загрузить его.")
                    .font(.callout).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func section(_ title: String, button: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(button, action: action).buttonStyle(.link)
        }
    }

    private func row(_ entry: MorningBriefing.Entry, badge: String?, icon: String) -> some View {
        Button {
            // Callback gets only the currently available local record and its
            // revision; the host checks both again before opening it.
            openRecord(entry.id, entry.revision)
        } label: {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: icon).foregroundStyle(entry.late ? Theme.warning : Theme.accent)
                    .font(.system(size: 15, weight: .medium)).frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: entry.title).font(.headline).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: entry.detail).font(.caption).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let badge {
                        Text(verbatim: badge).font(.caption.weight(.medium))
                            .foregroundStyle(entry.late ? Theme.warning : Theme.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.secondary)
            }.padding(13).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                .background(Theme.rail, in: RoundedRectangle(cornerRadius: 11))
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func moreButton(_ total: Int, count: Int, expanded: Binding<Bool>) -> some View {
        if total > count {
            Button(expanded.wrappedValue ? "Свернуть" : "Ещё \(total - count)") {
                expanded.wrappedValue.toggle()
            }.buttonStyle(.link)
        }
    }

    private func compactDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.timeZone = Intent.zone
        formatter.dateFormat = "d MMM, HH:mm"
        return formatter.string(from: date)
    }
}
