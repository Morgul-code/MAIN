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
            if !compact || snapshot.state != .idle {
                HStack(spacing: 10) {
                    Image(systemName: "timer").foregroundStyle(Theme.accent)
                    if snapshot.state == .idle {
                        Text("Фокус").font(.headline)
                        Stepper("\(minutes) мин", value: $minutes, in: 5...180, step: 5)
                            .fixedSize()
                        Button("Начать") { main.focus.start(minutes: minutes) }
                        Spacer()
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(snapshot.label).monospacedDigit().font(.headline)
                                .foregroundStyle(snapshot.state == .finished ? Theme.accent : .primary)
                            if !compact {
                                Text(label(snapshot, title: title)).font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                            }
                        }
                        if !compact { Spacer() }
                        if snapshot.state == .running {
                            Button("Пауза") { main.focus.pause() }
                        } else if snapshot.state == .paused {
                            Button("Продолжить") { main.focus.resume() }
                        }
                        if snapshot.state == .finished {
                            Button("Готово") { main.focus.reset() }
                        } else {
                            Button("Сбросить") { stopping = true }
                        }
                    }
                    if !compact {
                        Text("Только таймер · задача не завершается автоматически.")
                            .font(.caption).foregroundStyle(Theme.secondary)
                    }
                }
                .font(.callout)
                .padding(compact ? 6 : 12)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 9))
            }
        }
        .confirmationDialog("Сбросить текущий таймер?", isPresented: $stopping) {
            Button("Сбросить", role: .destructive) { main.focus.reset() }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Это не изменит ни задачу, ни сохранённый план.") }
        }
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
