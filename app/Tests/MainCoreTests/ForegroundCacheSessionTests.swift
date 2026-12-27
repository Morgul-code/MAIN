import Foundation
import Testing
@testable import MainCore

struct ForegroundCacheSessionTests {
    private let scope = ForegroundCacheSession.Scope(profile: UUID(), generation: 1, binding: "synthetic-binding", grant: UUID())
    private let fetched = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func onlyNewCachesAndBoundedSpacing() throws {
        var session = try #require(ForegroundCacheSession(scope: scope, initialFetched: fetched, monotonic: 100))
        let same = session.admit(fetched: fetched, scope: scope, active: true, monotonic: 101)
        #expect(!same)
        let first = session.admit(fetched: fetched.addingTimeInterval(1), scope: scope, active: true, monotonic: 101)
        #expect(first && session.attempts == 1)
        let rapid = session.admit(fetched: fetched.addingTimeInterval(2), scope: scope, active: true, monotonic: 102)
        #expect(!rapid)
        let noRetry = session.admit(fetched: fetched.addingTimeInterval(2), scope: scope, active: true, monotonic: 116)
        #expect(!noRetry)
        let second = session.admit(fetched: fetched.addingTimeInterval(3), scope: scope, active: true, monotonic: 116)
        #expect(second && session.attempts == 2)
    }

    @Test func permissionScopeVisibilityAndClock() throws {
        let session = try #require(ForegroundCacheSession(scope: scope, initialFetched: fetched, monotonic: 100))
        #expect(!session.current(scope: scope, active: false, monotonic: 101))
        #expect(!session.current(scope: scope, active: true, monotonic: 99))
        #expect(!session.current(scope: scope, active: true, monotonic: .nan))
        #expect(!session.current(scope: scope, active: true, monotonic: 1900))
        for changed in [
            ForegroundCacheSession.Scope(profile: UUID(), generation: 1, binding: scope.binding, grant: scope.grant),
            .init(profile: scope.profile, generation: 2, binding: scope.binding, grant: scope.grant),
            .init(profile: scope.profile, generation: 1, binding: "other", grant: scope.grant),
            .init(profile: scope.profile, generation: 1, binding: scope.binding, grant: UUID())
        ] {
            #expect(!session.current(scope: changed, active: true, monotonic: 101))
        }
    }

    @Test func twelveAttemptsThenExplicitRestart() throws {
        var session = try #require(ForegroundCacheSession(scope: scope, initialFetched: fetched, monotonic: 100))
        for i in 1...12 {
            let accepted = session.admit(fetched: fetched.addingTimeInterval(Double(i)), scope: scope,
                                         active: true, monotonic: 100 + Double(i * 15))
            #expect(accepted)
        }
        let extra = session.admit(fetched: fetched.addingTimeInterval(13), scope: scope, active: true, monotonic: 300)
        #expect(!extra && session.attempts == 12)
    }
}
