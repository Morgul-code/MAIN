import CommonCrypto
import Darwin
import Foundation

/// Shared CLI/UI journal key. The passphrase is never saved or sent to a
/// provider; caller owns and clears its transient input buffer.
package enum EngineeringJournalKey {
    package static func derive(_ passphrase: UnsafeRawBufferPointer, jobID: UUID) throws -> Data {
        guard (12...254).contains(passphrase.count), !passphrase.contains(0),
              let start = passphrase.baseAddress else { throw EngineeringIssue.denied }
        var result = [UInt8](repeating: 0, count: 32)
        defer { result.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        let salt = Array(jobID.uuidString.utf8)
        guard CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), start.assumingMemoryBound(to: CChar.self),
                                   passphrase.count, salt, salt.count,
                                   CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &result, 32) == kCCSuccess
        else { throw EngineeringIssue.denied }
        return Data(result)
    }
}
