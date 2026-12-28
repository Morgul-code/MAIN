import SwiftUI
import MainCore
import MainDomain

struct FocusView: View {
    @Bindable var main: Client
    @State private var minutes = 25
    @State private var stopping = false
    var compact = false

    var body: some View {
        let current = main.focus.snapshot()
        let title = taskTitle(current)
        if compact && current.state == .idle {
            EmptyView()
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let snapshot = main.focus.snapshot()
                if compact {
                    if snapshot.state != .idle { compactTimer(snapshot) }
                } else {
                    fullTimer(snapshot, title: title)
                }
            }
            .confirmationDialog("Сбросить текущий таймер?", isPresented: $stopping) {
                Button("Сбросить", role: .destructive) { main.focus.reset() }
                Button("Отмена", role: .cancel) {}
            } message: { Text("Это не изменит ни задачу, ни сохранённый план.") }
        }
    }

    private func fullTimer(_ snapshot: FocusSession.Snapshot, title: String?) -> some View {
        DashboardCard(tint: snapshot.state == .paused ? Theme.warning : Theme.accent,
                      emphasized: snapshot.state == .running || snapshot.state == .finished) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "timer").foregroundStyle(Theme.accent).font(.title2)
                    .frame(width: 38, height: 38).background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Фокус-таймер").font(.headline)
                    Text("Отсчёт времени для одной задачи. Статус задачи не меняется.")
                        .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if snapshot.state != .idle { DashboardTag(title: snapshot.state == .paused ? "Пауза" : snapshot.state == .finished ? "Время вышло" : "Идёт работа") }
            }
            if snapshot.state == .idle {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { durationControls; startButton }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 10) { durationControls; startButton }
                }
            } else {
                Text(snapshot.label).monospacedDigit()
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .foregroundStyle(snapshot.state == .finished ? Theme.accent : .primary)
                DashboardBar(fraction: remaining(snapshot), tint: snapshot.state == .paused ? Theme.warning : Theme.accent, height: 9)
                Text(label(snapshot, title: title)).font(.caption).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                controls(snapshot, compact: false)
            }
        }
    }

    private var durationControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button { minutes = max(5, minutes - 5) } label: { Image(systemName: "minus") }
                    .buttonStyle(PlanActionStyle()).disabled(minutes <= 5).accessibilityLabel("Уменьшить на 5 минут")
                Text(String(format: "%02d:00", minutes)).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                Button { minutes = min(180, minutes + 5) } label: { Image(systemName: "plus") }
                    .buttonStyle(PlanActionStyle()).disabled(minutes >= 180).accessibilityLabel("Увеличить на 5 минут")
            }
            HStack(spacing: 6) {
                ForEach([15, 25, 45], id: \.self) { value in
                    Button("\(value) мин") { minutes = value }.buttonStyle(PlanActionStyle(selected: minutes == value))
                        .accessibilityAddTraits(minutes == value ? .isSelected : [])
                }
            }
        }
    }

    private var startButton: some View {
        Button { main.focus.start(minutes: minutes) } label: { Label("Начать работу", systemImage: "play.fill") }
            .buttonStyle(PlanActionStyle(primary: true))
    }

    private func compactTimer(_ snapshot: FocusSession.Snapshot) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "timer").foregroundStyle(Theme.accent)
                Text(snapshot.label).font(.headline.monospacedDigit())
                    .foregroundStyle(snapshot.state == .finished ? Theme.accent : .primary)
                Spacer(minLength: 0)
                controls(snapshot, compact: true)
            }
            DashboardBar(fraction: remaining(snapshot), tint: snapshot.state == .paused ? Theme.warning : Theme.accent, height: 3)
        }.padding(8).background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private func controls(_ snapshot: FocusSession.Snapshot, compact: Bool) -> some View {
        HStack(spacing: 8) {
            if snapshot.state == .running {
                Button { main.focus.pause() } label: { Label("Пауза", systemImage: "pause.fill") }
                    .buttonStyle(PlanActionStyle())
            } else if snapshot.state == .paused {
                Button { main.focus.resume() } label: { Label("Продолжить", systemImage: "play.fill") }
                    .buttonStyle(PlanActionStyle(primary: true))
            }
            if snapshot.state == .finished {
                Button("Готово") { main.focus.reset() }.buttonStyle(PlanActionStyle(primary: true))
            } else {
                Button("Сбросить") { stopping = true }.buttonStyle(PlanActionStyle())
            }
        }.controlSize(compact ? .small : .regular).font(.callout)
    }

    private func remaining(_ snapshot: FocusSession.Snapshot) -> Double {
        snapshot.totalSeconds > 0 ? Double(snapshot.seconds) / Double(snapshot.totalSeconds) : 0
    }

    private func taskTitle(_ snapshot: FocusSession.Snapshot) -> String? {
        // Never persist a task title; read current permission and revision
        // outside the per-second timeline closure.
        guard let id = snapshot.taskID,
              let row = main.workspace?.usableRecords.first(where: { $0.id == id && $0.revision == snapshot.taskRevision }),
              let d = row.current, d.isTask,
              !main.confidential || d.sensitivity == .device else { return nil }
        return d.text
    }

    private func label(_ snapshot: FocusSession.Snapshot, title: String?) -> String {
        if snapshot.state == .finished { return "Время вышло. Проверьте результат самостоятельно." }
        let status = snapshot.state == .paused ? "Пауза" : "Концентрация"
        return title.map { status + " · " + $0 } ?? status
    }
}

/// A compact, legible control style for the planner rather than system steppers.
struct PlanActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    var primary = false
    var selected = false
    init(primary: Bool = false, selected: Bool = false) { self.primary = primary; self.selected = selected }
    func makeBody(configuration: Configuration) -> some View {
        let active = hovered && enabled
        let emphasized = selected || active
        configuration.label.font(.callout.weight(.semibold))
            .padding(.horizontal, 12).frame(minHeight: 34)
            .foregroundStyle(primary ? Theme.background : emphasized ? Theme.accent : Color.primary)
            .background {
                RoundedRectangle(cornerRadius: 10).fill(
                    primary ? Theme.signal : selected ? Theme.accent.opacity(active ? 0.23 : 0.15) :
                    active ? Theme.accent.opacity(0.10) : Theme.panel)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(
                    primary ? Theme.signal : emphasized ? Theme.accent.opacity(active ? 0.65 : 0.45) : Theme.stroke)
            }
            .shadow(color: primary && enabled ? Theme.accent.opacity(active ? 0.24 : 0.10) : .clear, radius: active ? 7 : 3)
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .opacity(enabled ? (configuration.isPressed ? 0.76 : 1) : 0.42)
            .scaleEffect(configuration.isPressed && enabled && !reduceMotion ? 0.97 : 1)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
    }
}
