import SwiftUI
import MainDomain

struct GradeForecastView: View {
    let course: Course
    @State private var target = ""
    @State private var assumptions: [UUID: String] = [:]
    @State private var expanded = false

    var body: some View {
        DisclosureGroup("Прогноз и необходимый балл", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Цель итоговой оценки")
                    TextField(course.threshold.isEmpty ? "0–\(course.scale)" : course.threshold, text: $target)
                        .frame(width: 75)
                    Spacer()
                    Button("Сбросить сценарий") {
                        target = ""
                        assumptions.removeAll()
                    }
                }
                ForEach(course.parts.filter { $0.score.isEmpty }) { part in
                    HStack {
                        Text(verbatim: part.title + " · " + (part.percent.isEmpty ? "?" : part.percent) + " %")
                        Spacer()
                        TextField("Гипотеза", text: Binding(get: { assumptions[part.id] ?? "" }, set: {
                            assumptions[part.id] = $0
                        })).frame(width: 80)
                    }
                }
                let prediction = course.forecast(target: target, assumptions: assumptions)
                Text(prediction.message)
                    .foregroundStyle(prediction.state == .impossible || prediction.meetsTarget == false ? Theme.warning : Theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text("Только расчёт по введённой формуле с её округлением. Гипотезы не сохраняются как оценки; пустые значения не считаются полученными нулями.")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }.padding(.top, 8)
        }
        .onChange(of: course) { _, _ in
            target = ""
            assumptions.removeAll()
            expanded = false
        }
    }
}
