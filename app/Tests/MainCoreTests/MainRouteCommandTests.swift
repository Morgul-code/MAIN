import Testing
@testable import MainCore

struct MainRouteCommandTests {
    @Test func explicitNavigationMatchesWithoutClaimingOrdinaryQuestions() {
        #expect(MainRouteCommand.match("Открой почту!") == .gmail)
        #expect(MainRouteCommand.match("покажи календарь") == .calendar)
        #expect(MainRouteCommand.match("/проекты") == .projects)
        #expect(MainRouteCommand.match("Что я пропустил?") == .today)
        #expect(MainRouteCommand.match("Открой автоматизации") == .automations)
        #expect(MainRouteCommand.match("Открой Google Drive") == .drive)
        #expect(MainRouteCommand.match("/сервис-запись") == .serviceWrite)
        #expect(MainRouteCommand.match("Как сделать проект?") == nil)
        #expect(MainRouteCommand.match("Добавь событие в календарь") == nil)
        #expect(MainRouteCommand.match("Покажи мои задачи сегодня") == nil)
    }
}
