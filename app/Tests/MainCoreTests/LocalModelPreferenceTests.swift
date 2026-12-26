import Testing
@testable import MainCore

@MainActor struct LocalModelPreferenceTests {
    @Test func modelChoicePersistsAcrossWorkspaceRestart() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        #expect(ws.preferredLocalModel == .compact)
        try ws.setLocalModel(.balanced)
        #expect(try lab.workspace(lab.server()).preferredLocalModel == .balanced)
    }
}
