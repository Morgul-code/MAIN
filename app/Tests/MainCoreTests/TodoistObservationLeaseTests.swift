import Foundation
import Testing
@testable import MainCore

struct TodoistObservationLeaseTests {
    private let binding = String(repeating: "a", count: 64)
    private let namespace = String(repeating: "b", count: 64)
    private let fetched = Date(timeIntervalSince1970: 1_800_000_000)
    @Test func typedTokenRequiresExactCurrentDigestAndSelection() throws {
        let profile = UUID()
        let lease = try #require(TodoistObservationLease(binding: binding, profile: profile, namespace: namespace,
            usesSavedKey: false, saveChoice: false, fetched: fetched))
        #expect(lease.matches(profile: profile, namespace: namespace, usesSavedKey: false,
                              saveChoice: false, fetched: fetched, fieldBinding: binding, fieldEmpty: false))
        #expect(!lease.matches(profile: profile, namespace: namespace, usesSavedKey: false,
                               saveChoice: false, fetched: fetched, fieldBinding: namespace, fieldEmpty: false))
        #expect(!lease.matches(profile: profile, namespace: namespace, usesSavedKey: false,
                               saveChoice: true, fetched: fetched, fieldBinding: binding, fieldEmpty: false))
        #expect(!lease.matches(profile: profile, namespace: namespace, usesSavedKey: true,
                               saveChoice: false, fetched: fetched, fieldBinding: nil, fieldEmpty: true))
        #expect(!lease.matches(profile: UUID(), namespace: namespace, usesSavedKey: false,
                               saveChoice: false, fetched: fetched, fieldBinding: binding, fieldEmpty: false))
        #expect(!lease.matches(profile: profile, namespace: binding, usesSavedKey: false,
                               saveChoice: false, fetched: fetched, fieldBinding: binding, fieldEmpty: false))
        #expect(!lease.matches(profile: profile, namespace: namespace, usesSavedKey: false,
                               saveChoice: false, fetched: fetched.addingTimeInterval(1), fieldBinding: binding, fieldEmpty: false))
    }
    @Test func savedFetchOnlyAcceptsItsEmptyFieldModeAndValidOpaqueIdentifiers() throws {
        let profile = UUID()
        let lease = try #require(TodoistObservationLease(binding: binding, profile: profile, namespace: namespace,
            usesSavedKey: true, saveChoice: true, fetched: fetched))
        #expect(lease.matches(profile: profile, namespace: namespace, usesSavedKey: true, saveChoice: true,
                              fetched: fetched, fieldBinding: nil, fieldEmpty: true))
        #expect(!lease.matches(profile: profile, namespace: namespace, usesSavedKey: true, saveChoice: true,
                               fetched: fetched, fieldBinding: binding, fieldEmpty: false))
        #expect(TodoistObservationLease(binding: "fixture-raw-token", profile: profile, namespace: namespace,
            usesSavedKey: true, saveChoice: false, fetched: fetched) == nil)
        #expect(TodoistObservationLease(binding: binding, profile: profile, namespace: "fixture-raw-path",
            usesSavedKey: true, saveChoice: false, fetched: fetched) == nil)
    }
}
