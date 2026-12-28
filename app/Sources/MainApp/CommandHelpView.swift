import SwiftUI
import MainCore

/// A separate system help surface; does not create an Exchange, clear an
/// existing draft, invoke a remote provider or record anything in memory.
struct CommandHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ModalHeading(title: "Команды MAIN", subtitle: "Справка не отправляет сообщение в чат.",
                         icon: "questionmark.circle", closeTitle: "Закрыть", close: { dismiss() })
            ScrollView {
                Text(verbatim: Intent.commandHelpText)
                    .font(.body).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14).background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
            }
         }
        .padding(24).frame(minWidth: 430, idealWidth: 560, minHeight: 380, idealHeight: 540)
        .background(Theme.background)
        .dismissOnOutsideSheetClick { dismiss() }
    }
}
