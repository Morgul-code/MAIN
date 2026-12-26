import SwiftUI
import MainCore

/// A separate system help surface; does not create an Exchange, clear an
/// existing draft, invoke a remote provider or record anything in memory.
struct CommandHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(Theme.accent).font(.title2)
                Text("Команды MAIN").font(.title2.bold())
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Закрыть справку")
            }
            Text("Примеры прямых команд приложения. Справка открывается без добавления сообщения в чат.")
                .foregroundStyle(Theme.secondary)
            ScrollView {
                Text(verbatim: Intent.commandHelpText)
                    .font(.body).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
            }
            Button("Закрыть") { dismiss() }.buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(24).frame(minWidth: 430, idealWidth: 560, minHeight: 380, idealHeight: 540)
        .background(Theme.background)
    }
}
