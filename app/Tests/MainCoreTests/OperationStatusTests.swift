import Foundation
import MainDomain
import Testing
@testable import MainCore

struct OperationStatusTests {
    private func op(_ id: String) throws -> Mutation {
        Mutation(.remember, data: Draft("Синтетическая запись"), id: try #require(UUID(uuidString: id)))
    }
    private func answer(_ ref: String, _ journal: [Audit], _ pending: Set<UUID> = []) -> String {
        OperationStatus.reply("Статус операции №" + ref, journal: journal, pending: pending)
    }

    @Test func explicitLocalStatusQueriesAreRecognized() {
        for q in ["Статус письма?", "Что с операцией?", "Проверь квитанцию №12345678",
                  "Выполнена ли операция?", "Статус операции №12345678", "Письмо отправлено?"] {
            #expect(OperationStatus.isQuery(q), "\(q)")
        }
        for q in ["Как приготовить чай?", "Создай задачу купить лампу", "Что я ел на ужин?", "Переведи: письмо отправлено?"] {
            #expect(!OperationStatus.isQuery(q), "\(q)")
        }
    }

    @Test func committedRecordDoesNotBecomeFreshExternalReceipt() throws {
        let operation = try op("12345678-1000-4000-8000-000000000001")
        let log = [Audit(operation,.committed,at:Date(timeIntervalSince1970:20)),
                   Audit(operation,.pending,at:Date(timeIntervalSince1970:10))]
        let status = answer("12345678",log)
        #expect(status.contains("Сохранено") && status.contains("историческая отметка"))
        #expect(status.contains(operation.id.uuidString))
        #expect(!status.contains("Синтетическая запись"))
        // Persisted journal metadata suffices for the same read after decoding.
        let restored = try JSONDecoder().decode([Audit].self,from:JSONEncoder().encode(log))
        #expect(answer(operation.id.uuidString,restored)==status)
    }

    @Test func pendingAndDeniedAreNeverSuccess() throws {
        let operation = try op("12345678-1000-4000-8000-000000000001")
        let pending = [Audit(operation,.pending)]
        #expect(answer("12345678",pending,[operation.id]).contains("Исполнение не подтверждено"))
        #expect(answer("12345678",pending).contains("Подтверждения исполнения нет"))
        let denied = [Audit(operation,.denied)]
        #expect(answer("12345678",denied,[operation.id]).contains("Запрещено"))
        #expect(!answer("12345678",denied).contains("Сохранено"))
        let discarded = [Audit(operation,.denied,at:Date(timeIntervalSince1970:10)),
                         Audit(operation,.discarded,at:Date(timeIntervalSince1970:20))]
        #expect(answer("12345678",discarded).contains("Отброшено"))
        #expect(!answer("12345678",[Audit(operation,.committed)],[operation.id]).contains("Сохранено"))
    }

    @Test func conflictingOutcomesAndShortIDCollisionsFailClosed() throws {
        let a = try op("12345678-1000-4000-8000-000000000001")
        let b = try op("12345678-1000-4000-8000-000000000002")
        #expect(answer("12345678",[Audit(a,.committed),Audit(b,.committed)]).contains("полный UUID"))
        #expect(answer(a.id.uuidString,[Audit(a,.committed),Audit(b,.committed)]).contains(a.id.uuidString))
        #expect(answer("12345678",[Audit(a,.committed),Audit(a,.discarded)]).contains("противоречат"))
        #expect(answer("12345678 87654321",[Audit(a,.committed)]).contains("Без номера"))
        #expect(answer("87654321",[Audit(a,.committed)]).contains("не доказывает"))
        #expect(OperationStatus.reply("Ты отправил письмо?",journal:[Audit(a,.committed)],pending:[]).contains("Без номера"))
    }
}
