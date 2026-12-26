import Testing
@testable import MainCore

struct ReceiptGuardTests {
    @Test(arguments: [
        "Записал в план среды: занятие в 18:00.",
        "Принято. Записал в память MAIN: буду заниматься языком.",
        "Я уже внес встречу в расписание.",
        "Сохранил факт в память MAIN.",
        "В локальной памяти MAIN пока пусто, записей нет.",
        "План обновлен.",
        "Записал: вымышленный проект.",
        "Сохранил."
    ])
    func catchesUnverifiedAction(_ text: String) { #expect(ReceiptGuard.unsupported(text)) }

    @Test(arguments: [
        "Я не записал это в план.",
        "Могу записать это в план после подтверждения.",
        "Какие события ты хочешь записать в план?",
        "В твоём плане можно предусмотреть время на дорогу."
    ])
    func allowsHonestNonExecution(_ text: String) { #expect(!ReceiptGuard.unsupported(text)) }
}
