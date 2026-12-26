import SwiftUI
import MainCore

struct GeminiProxySettings: View {
    let provider: GeminiChatProvider
    @State private var port = ""
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Локальный прокси · только Gemini", systemImage: "network")
                .font(.headline)
            if let current = provider.loopbackProxyPort {
                Label("Выбран HTTP CONNECT 127.0.0.1:\(current) · без прямого резерва", systemImage: "lock.shield")
                    .foregroundStyle(Theme.accent).font(.caption)
            } else {
                Label("Прокси MAIN выключен · стандартная сеть macOS", systemImage: "circle.dashed")
                    .foregroundStyle(Theme.secondary).font(.caption)
            }
            Text("Если ваш доверенный прокси уже запущен на этом Mac, укажите его локальный HTTP-порт. MAIN не запускает VPN, не меняет системную сеть, не сканирует порты и не принимает пароли. Используйте только при разрешённом доступе к Gemini: прокси не меняет регион аккаунта и не отменяет условия сервиса.")
                .font(.caption).foregroundStyle(Theme.secondary)
            Link("Условия Gemini и доступные регионы ↗", destination: URL(string: "https://aistudio.google.com/docs/terms#use-restrictions")!)
                .font(.caption)
            HStack(spacing: 8) {
                Text("127.0.0.1:").monospacedDigit()
                TextField("Порт", text: $port).textFieldStyle(.roundedBorder).frame(width: 100)
                Button("Выбрать") {
                    do {
                        try provider.configureLoopbackProxy(port: port)
                        notice = "Маршрут выбран только на текущий запуск MAIN. Подключение ещё не проверено."
                    } catch { notice = "Не удалось выбрать прокси. Проверьте порт и завершите активный запрос." }
                }.disabled(GeminiLoopbackProxy.port(port) == nil)
                Button("Выключить") {
                    do {
                        try provider.configureLoopbackProxy(port: nil)
                        notice = "Прокси MAIN отключён."
                    } catch { notice = "Сначала завершите запрос." }
                }.disabled(provider.loopbackProxyPort == nil)
            }
            Text("TLS Google проверяется macOS. Если выбранный прокси недоступен, запрос завершится ошибкой, а не будет отправлен напрямую; отключение маршрута вручную возвращает обычную сеть. Настройка сбрасывается при закрытии MAIN.")
                .font(.caption).foregroundStyle(Theme.secondary)
            if let notice { Text(notice).font(.caption).foregroundStyle(Theme.warning) }
        }
        .onAppear { port = provider.loopbackProxyPort.map { String($0) } ?? "" }
    }
}
