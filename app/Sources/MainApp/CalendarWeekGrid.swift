import SwiftUI
import MainCore

/// Visual style only. No EventKit access or write controls are available here.
@MainActor
struct CalendarWeekGrid: View {
    let page: CalendarReadPage
    let selectedDay: Date
    let select: (Date) -> Void

    private var days: [CalendarWeekDay] { CalendarWeekProjection.days(page) }
    private var calendar: Calendar { page.window.calendar }
    private var columns: [GridItem] { Array(repeating: GridItem(.flexible(minimum: 94), spacing: 7), count: 4) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 7) {
                    ForEach(days) { day in dayCard(day).frame(minWidth: 96, maxWidth: .infinity) }
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 7) {
                    ForEach(days) { day in dayCard(day).frame(maxWidth: .infinity) }
                }
            }
            if page.additional > 0 {
                Label("Сводка ограничена 200 событиями. Отдельные дни могут быть неполными.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
        }
    }

    private func dayCard(_ day: CalendarWeekDay) -> some View {
        let chosen = day.start == selectedDay
        let today = calendar.isDate(day.start, inSameDayAs: Date())
        return Button {
            select(day.start)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Text(verbatim: CalendarDisplayText.date(day.start, pattern: "EEE", calendar: calendar).capitalized)
                        .font(.caption.weight(.semibold)).foregroundStyle(today ? Theme.signal : Theme.secondary)
                    Spacer(minLength: 0)
                    Text("\(day.events.count)")
                        .font(.caption2.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(Color.white.opacity(0.06), in: Capsule())
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(verbatim: CalendarDisplayText.date(day.start, pattern: "d", calendar: calendar))
                        .font(.title2.monospacedDigit().weight(.bold)).foregroundStyle(today ? Theme.signal : Color.primary)
                    Text(verbatim: CalendarDisplayText.date(day.start, pattern: "MMM", calendar: calendar))
                        .font(.caption2).foregroundStyle(Theme.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                }
                if today { Text("СЕГОДНЯ").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.signal) }
                else { Text(" ").font(.system(size: 8)).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(day.events.prefix(2)) { slice in eventPill(slice) }
                    if day.events.isEmpty {
                        Text(page.additional > 0 ? "Нет в сводке" : "Нет событий")
                            .font(.caption2).foregroundStyle(Theme.secondary).lineLimit(1)
                    } else if day.events.count > 2 {
                        Text("+\(day.events.count - 2) ещё")
                            .font(.caption2.weight(.medium)).foregroundStyle(Theme.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8).frame(maxWidth: .infinity, minHeight: 122, alignment: .topLeading)
            .background(chosen ? Theme.accent.opacity(0.13) : Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(chosen ? Theme.accent : today ? Theme.signal.opacity(0.55) : Theme.stroke, lineWidth: chosen ? 1.4 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(WorkspaceRowButtonStyle(selected: chosen))
            .accessibilityLabel(Text(verbatim: CalendarDisplayText.date(day.start, pattern: "EEEE d MMMM", calendar: calendar) + (today ? ", сегодня" : "") + ", событий \(day.events.count)"))
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func eventPill(_ slice: CalendarDaySlice) -> some View {
        let color = CalendarDisplayText.color(slice.row.calendarLabel)
        return HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 3, height: 23)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: CalendarDisplayText.shortTime(slice, calendar: calendar))
                    .font(.caption2.weight(.semibold)).foregroundStyle(color).lineLimit(1)
                Text(verbatim: slice.row.title).font(.caption.weight(.medium)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.padding(3).background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
    }
}

@MainActor
enum CalendarDisplayText {
    static func color(_ label: String?) -> Color {
        let colors: [Color] = [Theme.accent, Color(red: 0.30, green: 0.84, blue: 0.96), Theme.signal,
                               Color(red: 0.95, green: 0.52, blue: 0.79), Color(red: 0.38, green: 0.87, blue: 0.70),
                               Color(red: 1.00, green: 0.68, blue: 0.42), Color(red: 0.61, green: 0.72, blue: 1.00)]
        return colors[CalendarWeekProjection.colorSlot(source: label)]
    }

    static func date(_ date: Date, pattern: String, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = calendar; f.locale = Locale(identifier: "ru_RU"); f.timeZone = calendar.timeZone
        f.dateFormat = pattern
        return f.string(from: date)
    }

    static func shortTime(_ slice: CalendarDaySlice, calendar: Calendar) -> String {
        if slice.row.allDay { return "Весь день" + (slice.continuesBefore || slice.continuesAfter ? " ↔" : "") }
        if slice.continuesBefore && slice.continuesAfter { return "Продолжается ↔" }
        if slice.continuesBefore { return "До " + date(slice.visibleEnd, pattern: "HH:mm", calendar: calendar) }
        if slice.continuesAfter { return date(slice.visibleStart, pattern: "HH:mm", calendar: calendar) + " →" }
        return date(slice.visibleStart, pattern: "HH:mm", calendar: calendar)
    }
}
