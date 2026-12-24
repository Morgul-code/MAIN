import CryptoKit
import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct UpgradeTests {
    nonisolated static var previous: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        return root.appendingPathComponent(".build/m1/MAIN.app/Contents/Helpers/MAINServer")
    }

    // Only on the development Mac with the exact M1 release from the archived test report.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: previous.path)))
    func authorizedM1FixtureSurvivesM2Upgrade() async throws {
        let digest = SHA256.hash(data: try Data(contentsOf: Self.previous)).map { String(format: "%02x", $0) }.joined()
        try #require(digest == "bc16025f0ebd42bc3f768c1beb97f3b56c360f520b8ec9acca1f8b78a658a39f")
        let lab = Lab()
        defer { lab.clean() }
        let old = DevServer(binary: Self.previous, directory: lab.data, key: lab.keys.service)
        let task = Mutation(.createTask, data: Draft("Синтетический проект", kind: .task))
        let fact = Mutation(.remember, data: Draft("Встреча в среду"))
        for op in [task, fact] {
            let response = try await old.call(.commit(lab.sign(op)))
            try #require(response.committed == true)
        }
        let backup = try await old.call(.backup)
        try #require(backup.committed == true)
        await old.disconnect()
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        try #require(ws.connected && ws.records.count == 2)
        let row = try #require(ws.record(task.target))
        var d = try #require(row.current)
        #expect(d.booking == nil && d.course == nil)
        d.booking = Booking(35)
        try await ws.confirm(ws.propose(.init(.editTask, data: d, existing: row)))
        try await ws.confirm(ws.propose(.init(.forget, existing: ws.record(fact.target))))
        let recovered = try await ws.recoveryCandidates()
        #expect(recovered.isEmpty)
        await ws.offline()
        let next = try lab.workspace(lab.server())
        await next.sync()
        #expect(next.records.count == 1 && next.record(task.target)?.history.count == 2)
        #expect(next.record(task.target)?.current?.booking?.minutes == 35)
        await next.offline()
    }
}
