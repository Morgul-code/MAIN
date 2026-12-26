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
            HStack {
                Label("Фокус", systemImage: "timer").font(.headline)
                Spacer(minLength: 0)
                Text(snapshot.state == .idle ? "Настройте сессию" : snapshot.state == .paused ? "Пауза" :
                     snapshot.state == .finished ? "Время вышло" : "Идёт сессия")
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            if snapshot.state == .idle {
                Text(String(format: "%02d:00", minutes))
                    .font(.system(size: 36, weight: .semibold, design: .rounded)).monospacedDigit()
                HStack(spacing: 6) {
                    ForEach([15, 25, 45], id: \.self) { value in
                        Button {
                            minutes = value
                        } label: {
                            Text("\(value) мин").font(.caption.weight(.medium))
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(minutes == value ? Theme.accent.opacity(0.18) : Theme.background,
                                            in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                        .accessibilityAddTraits(minutes == value ? .isSelected : [])
                    }
                }
                Stepper("\(minutes) мин", value: $minutes, in: 5...180, step: 5)
                    .font(.callout)
                Button {
                    main.focus.start(minutes: minutes)
                } label: { Label("Начать фокус", systemImage: "play.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(Theme.control)
            } else {
                Text(snapshot.label).monospacedDigit()
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .foregroundStyle(snapshot.state == .finished ? Theme.accent : .primary)
                DashboardBar(fraction: remaining(snapshot), tint: snapshot.state == .paused ? Theme.warning : Theme.accent, height: 9)
                Text(label(snapshot, title: title)).font(.caption).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                controls(snapshot, compact: false)
            }
            Text("Таймер сам по себе не завершает задачу.").font(.caption).foregroundStyle(Theme.secondary)
        }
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
                    .buttonStyle(.bordered)
            } else if snapshot.state == .paused {
                Button { main.focus.resume() } label: { Label("Продолжить", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent).tint(Theme.control)
            }
            if snapshot.state == .finished {
                Button("Готово") { main.focus.reset() }.buttonStyle(.borderedProminent).tint(Theme.control)
            } else {
                Button("Сбросить") { stopping = true }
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
