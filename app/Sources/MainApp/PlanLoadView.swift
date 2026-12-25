import SwiftUI
import MainCore
import MainDomain

struct PlanLoadView: View {
    let agenda: Agenda

    var body: some View {
        let days = PlanLoad.preview(agenda.items.map { .init($0.booking, proposed: $0.suggestion) },
                                    date: agenda.date, days: agenda.days, rules: agenda.rules)
        if !days.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                Text("Загрузка плана").font(.headline)
                HStack(spacing: 12) {
                    Label("Сохранённые", systemImage: "square.fill").foregroundStyle(Theme.secondary)
                    Label("Предложения", systemImage: "square.fill").foregroundStyle(Theme.accent)
                    Spacer()
                }.font(.caption)
                ForEach(days) { day in
                    HStack(spacing: 10) {
                        Text(Planner.dateLabel(day.date)).monospacedDigit().frame(width: 84, alignment: .leading)
                        GeometryReader { geo in
                            HStack(spacing: 0) {
                                Rectangle().fill(Theme.secondary)
                                    .frame(width: geo.size.width * CGFloat(day.savedMinutes) / CGFloat(day.windowMinutes))
                                Rectangle().fill(Theme.accent)
                                    .frame(width: geo.size.width * CGFloat(day.proposedAdditionalMinutes) / CGFloat(day.windowMinutes))
                                Spacer(minLength: 0)
                            }
                        }.frame(height: 8).background(Theme.background).clipShape(Capsule())
                        Text("\(day.savedMinutes)+\(day.proposedAdditionalMinutes) / \(day.windowMinutes) мин")
                            .monospacedDigit().font(.caption)
                    }
                    .accessibilityLabel(Text(Planner.dateLabel(day.date) + ": сохранено \(day.savedMinutes) мин, предложено дополнительно \(day.proposedAdditionalMinutes) мин из \(day.windowMinutes)"))
                }
                Text("Покрытие видимых блоков внутри границ дня с поездками и перерывом. Пустая часть полосы не означает гарантированно свободное время; неучтённые дела могут её занять.")
                    .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
