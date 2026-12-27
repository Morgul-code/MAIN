import Foundation
import Testing
@testable import MainCore

@Suite struct ManualObservationImportTests {
    fileprivate let now = Date(timeIntervalSince1970: 1_800_000_000)
    fileprivate let deadline = "deadline 2027-01-15T00:00:00Z 2027-01-18T12:00:00Z"
    fileprivate let appointment = "appointment 2027-01-15T00:00:00Z 2027-01-18T12:00:00Z 2027-01-18T13:00:00Z"
    fileprivate func input(_ rows: String) -> String { "MAIN-METADATA-v1\n" + rows }
    @Test func parsesOnlyTypedDatesAndDeduplicates() throws {
        let parsed = try ManualObservationImport.parse(input(deadline + "\n" + deadline + "\n" + appointment), source: .mobile, now: now)
        #expect(parsed.rows.count == 2)
        #expect(parsed.rows.first?.kind == .deadline)
        #expect(parsed.rows.last?.kind == .appointment)
        #expect(parsed.rows.first?.dueAt != nil)
        #expect(parsed.rows.last?.startsAt != nil)
        let finance = try ManualObservationImport.parse(input(deadline), source: .finance, now: now)
        #expect(finance.rows.count == 1)
        #expect(finance.source == .finance)
    }
    @Test func strictFormatAndSource() throws {
        let bad = [
            deadline + " extra", deadline + "\t", deadline + " ", deadline + "\n\n",
            deadline.replacingOccurrences(of: "T00:00:00Z", with: "T00:00:00+00:00"),
            deadline.replacingOccurrences(of: "01-15", with: "02-31"),
            deadline.replacingOccurrences(of: "deadline", with: "financialChange"),
            deadline.replacingOccurrences(of: "deadline", with: "message"),
            "deadline 2027-01-16T00:00:00Z 2027-01-18T12:00:00Z",
            "deadline 2026-01-15T00:00:00Z 2027-01-18T12:00:00Z",
            deadline.replacingOccurrences(of: "2027-01-18", with: "2029-01-18"),
            appointment.replacingOccurrences(of: "13:00:00Z", with: "11:00:00Z"),
            String(repeating: deadline + "\n", count: 33), String(repeating: "x", count: 9000)
        ]
        for row in bad {
            #expect(throws: ObservationIssue.invalid) { try ManualObservationImport.parse(input(row), source: .mobile, now: now) }
        }
        #expect(throws: ObservationIssue.invalid) { try ManualObservationImport.parse(input(appointment), source: .finance, now: now) }
        #expect(throws: ObservationIssue.invalid) { try ManualObservationImport.parse(deadline, source: .finance, now: now) }
    }
}
