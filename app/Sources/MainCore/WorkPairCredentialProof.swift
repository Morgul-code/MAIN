import Foundation
import CryptoKit

/// Compare only the exact same credential under this profile's private key.
/// The proof is not the API key, account login, or a Free-tier permission.
enum WorkPairCredentialProof {
    static func make(_ apiKey: String, scopedKey: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(("MAIN/work-pair/gemini/v1/" + apiKey).utf8),
                                             using: SymmetricKey(data: scopedKey)))
    }
}
