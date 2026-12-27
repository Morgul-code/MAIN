import Foundation
import Testing
@testable import MainCore

@MainActor private final class RouteInventoryTransport: Transport {
    var requests: [URLRequest] = []
    var localUnavailable = false
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        let object: [String: Any]
        switch request.url?.path {
        case "/api/tags":
            if localUnavailable { throw Failure.offline }
            object = ["models": [
                ["name": LocalProvider.Model.compact.rawValue, "digest": LocalProvider.Model.compact.digest],
                ["name": LocalProvider.Model.balanced.rawValue, "digest": LocalProvider.Model.balanced.digest],
                ["name": LocalProvider.Model.large.rawValue, "digest": "tampered"]
            ]]
        case "/api/v1/key":
            object = ["data": ["label": "synthetic"]]
        case "/api/v1/models":
            object = ["data": [
                ["id": "test/free:free", "name": "Free sample", "context_length": 32768,
                 "pricing": ["prompt": "0", "completion": "0"],
                 "supported_parameters": ["tools", "tool_choice"]],
                ["id": "test/paid:free", "name": "Paid misleading sample", "context_length": 32768,
                 "pricing": ["prompt": "1", "completion": "0"]]
            ]]
        default: throw Failure.denied
        }
        return .init(status: 200, body: try JSONSerialization.data(withJSONObject: object))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        requests.append(request); throw Failure.denied
    }
}

@MainActor struct ModelRoutingInventoryTests {
    @Test func realCatalogAdapterCapturesPinnedLocalAndVerifiedCloudWithoutGenerating() async throws {
        let localHTTP = RouteInventoryTransport(), cloudHTTP = RouteInventoryTransport()
        let local = LocalProvider(endpoint: LocalProvider.origin, http: localHTTP)
        let cloud = OpenRouterProvider(http: cloudHTTP)
        var inventory = ModelRoutingInventory.current(local: local, openRouter: cloud, complexity: .simple)
        #expect(inventory.count == 3 && inventory.allSatisfy { !$0.candidate.available })
        try await local.check()
        try cloud.configure(key: "synthetic-key-not-real")
        try await cloud.refreshCatalog()
        try cloud.choose("test/free:free")
        inventory = ModelRoutingInventory.current(local: local, openRouter: cloud, complexity: .simple)
        #expect(inventory.count == 4)
        #expect(inventory.filter { $0.candidate.available }.map { $0.candidate.id.model } ==
            ["qwen3:1.7b", "qwen3.5:4b", "test/free:free"])
        let free = try #require(inventory.last)
        #expect(free.candidate.price == .free && free.candidate.capabilities.contains(.tools))
        #expect(free.currentlySelected && free.candidate.contextLimit == 32768)
        #expect(inventory[0].candidate.quality > inventory[1].candidate.quality)
        let difficult = ModelRoutingInventory.current(local: local, openRouter: cloud, complexity: .difficult)
        #expect(difficult[1].candidate.quality > difficult[0].candidate.quality)
        #expect(localHTTP.requests.count == 1 && cloudHTTP.requests.count == 2)
        cloud.clear()
        localHTTP.localUnavailable = true
        await #expect(throws: Failure.localMissing) { try await local.check() }
        inventory = ModelRoutingInventory.current(local: local, openRouter: cloud, complexity: .simple)
        #expect(inventory.allSatisfy { !$0.candidate.available })
        #expect(localHTTP.requests.count == 2 && cloudHTTP.requests.count == 2)
    }
}
