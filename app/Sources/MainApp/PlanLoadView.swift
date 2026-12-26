import SwiftUI
import MainCore
import MainDomain

struct PlanLoadView: View {
    let agenda: Agenda

    var body: some View {
        let days = PlanLoad.preview(agenda.items.map { .init($0.booking, proposed: $0.suggestion) },
                                    date: agenda.date, days: agenda.days, rules: agenda.rules)
        if !days.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                DashboardSection("Загрузка плана")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)], spacing: 5) {
                    Label("Сохранённые", systemImage: "square.fill").foregroundStyle(Theme.secondary)
                    Label("Предложения", systemImage: "square.fill").foregroundStyle(Theme.accent)
                }.font(.caption)
                ForEach(days) { day in
                    DashboardCard {
                        HStack {
                            Text(Planner.dateLabel(day.date)).font(.headline.monospacedDigit())
                            Spacer(minLength: 4)
                            Text("\(day.savedMinutes + day.proposedAdditionalMinutes) из \(day.windowMinutes) мин")
                                .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary)
                        }
                        GeometryReader { geo in
                            let window = CGFloat(max(1, day.windowMinutes))
                            HStack(spacing: 0) {
                                Rectangle().fill(Theme.secondary)
                                    .frame(width: geo.size.width * CGFloat(day.savedMinutes) / window)
                                Rectangle().fill(Theme.accent)
                                    .frame(width: geo.size.width * CGFloat(day.proposedAdditionalMinutes) / window)
                                Spacer(minLength: 0)
                            }
                        }.frame(height: 10).background(Theme.background).clipShape(Capsule())
                        Text("\(day.savedMinutes) мин сохранено · +\(day.proposedAdditionalMinutes) мин предложено")
                            .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityLabel(Text(Planner.dateLabel(day.date) + ": сохранено \(day.savedMinutes) мин, предложено дополнительно \(day.proposedAdditionalMinutes) мин из \(day.windowMinutes)"))
                }
                Text("Покрытие видимых блоков внутри границ дня с поездками и перерывом. Пустая часть полосы не означает гарантированно свободное время; неучтённые дела могут её занять.")
                    .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(2)
        }
    }
}
