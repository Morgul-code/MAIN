import SwiftUI
import MainDomain

struct GradeForecastView: View {
    let course: Course
    @State private var target = ""
    @State private var assumptions: [UUID: String] = [:]
    @State private var expanded = false

    var body: some View {
        let prediction = course.forecast(target: target, assumptions: assumptions)
        let tint = prediction.state == .impossible || prediction.meetsTarget == false ? Theme.warning : Theme.accent
        return VStack(alignment: .leading, spacing: 12) {
            DashboardSection("Прогноз оценки")
            DashboardCard(tint: tint, emphasized: prediction.state == .impossible || prediction.meetsTarget == false) {
                if let lower = prediction.lower, let upper = prediction.upper {
                    Text(lower == upper ? String(describing: lower) : "\(lower)–\(upper)")
                        .font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(tint)
                    Text(prediction.assumedCount > 0 ? "Диапазон сценария · из \(course.scale)" : "Возможный итог · из \(course.scale)")
                        .font(.caption).foregroundStyle(Theme.secondary)
                    forecastBar(lower: lower, upper: upper, target: prediction.target)
                    if let needed = prediction.requiredCommonScore, prediction.unresolvedCount > 0 {
                        DashboardTag(title: "Нужно: \(needed) за компонент", icon: "target", tint: Theme.signal)
                    }
                    if let remaining = prediction.remainingWeight {
                        Text("Неизвестный вес: \(remaining) % · компонентов: \(prediction.unresolvedCount)")
                            .font(.caption).foregroundStyle(Theme.secondary)
                    }
                } else {
                    DashboardTag(title: "Уточните формулу", icon: "exclamationmark.circle", tint: Theme.warning)
                }
                Text(prediction.message)
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled).foregroundStyle(tint)
            }
            DisclosureGroup("Проверить свой сценарий", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Целевая оценка").font(.caption).foregroundStyle(Theme.secondary)
                            TextField(course.threshold.isEmpty ? "0–\(course.scale)" : course.threshold, text: $target)
                                .textFieldStyle(.roundedBorder)
                        }
                        Button("Сбросить") {
                            target = ""
                            assumptions.removeAll()
                        }.controlSize(.small)
                    }
                    ForEach(course.parts.filter { $0.score.isEmpty }) { part in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: part.title).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Text("Вес: " + (part.percent.isEmpty ? "?" : part.percent) + " %")
                                    .font(.caption).foregroundStyle(Theme.secondary)
                                Spacer(minLength: 4)
                                TextField("0–\(course.scale)", text: Binding(get: { assumptions[part.id] ?? "" }, set: {
                                    assumptions[part.id] = $0
                                })).textFieldStyle(.roundedBorder).frame(width: 86)
                                    .accessibilityLabel("Гипотетический балл за " + part.title)
                            }
                        }.padding(9).background(Theme.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
                    }
                }.padding(.top, 8)
            }
            Text("Расчёт использует введённую формулу с её округлением. Гипотезы не изменяют оценки; пропуски не считаются полученными нулями.")
                .font(.caption).foregroundStyle(Theme.secondary)
        }
        .onChange(of: course) { _, _ in
            target = ""
            assumptions.removeAll()
            expanded = false
        }
    }

    private func forecastBar(lower: Decimal, upper: Decimal, target: Decimal?) -> some View {
        let scale = Double(max(1, course.scale))
        let low = min(1, max(0, NSDecimalNumber(decimal: lower).doubleValue / scale))
        let high = min(1, max(low, NSDecimalNumber(decimal: upper).doubleValue / scale))
        let mark = target.map { min(1, max(0, NSDecimalNumber(decimal: $0).doubleValue / scale)) }
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.background)
                Capsule().fill(Theme.accent.opacity(0.20))
                    .frame(width: geo.size.width * CGFloat(high))
                Capsule().fill(Theme.accent)
                    .frame(width: geo.size.width * CGFloat(low))
                if let mark {
                    RoundedRectangle(cornerRadius: 1).fill(Theme.signal)
                        .frame(width: 2, height: 13)
                        .offset(x: max(0, min(geo.size.width - 2, geo.size.width * CGFloat(mark))))
                }
            }
        }.frame(height: 10)
            .accessibilityLabel("Нижняя граница \(lower), верхняя граница \(upper) из \(course.scale)")
    }
}
