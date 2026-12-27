import Foundation
import Testing
@testable import MainCore

struct TransportBoundsTests {
    @Test func paymentRequiredMapsToBudgetWithoutRetry() {
        #expect(Failure.remote(402, nil) == .budget)
        #expect(Failure.remote(429, nil) == .quota)
        #expect(Failure.remote(401, nil) == .expired)
    }
    @Test func bodyBoundRejectsBeforeOversizedAllocation() throws {
        var body = BoundedResponseBytes(limit: 4)
        for byte in [UInt8(1), 2, 3] { try body.append(byte) }
        #expect(body.data == Data([1, 2, 3]))
        #expect(throws: Failure.provider) { try body.append(4) }
        #expect(body.data.count == 3)
    }
    @Test func lineBoundCRLFUTF8AndFinalLine() throws {
        var reader = BoundedResponseLine(limit: 12)
        let input = "ёж\r\n\nend"
        var lines: [String] = []
        for byte in input.utf8 {
            if let line = try reader.append(byte) { lines.append(line) }
        }
        if let final = try reader.finish() { lines.append(final) }
        #expect(lines == ["ёж", "", "end"])
        #expect(try reader.finish() == nil)
        var small = BoundedResponseLine(limit: 5)
        for byte in "abcd".utf8 { _ = try small.append(byte) }
        #expect(throws: Failure.interrupted) { _ = try small.append(101) }
        var invalid = BoundedResponseLine(limit: 10)
        _ = try invalid.append(255)
        #expect(throws: Failure.interrupted) { _ = try invalid.append(10) }
    }
}
