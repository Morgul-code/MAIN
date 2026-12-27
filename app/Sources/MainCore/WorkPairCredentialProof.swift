import Foundation
import CryptoKit

/// Compare only the exact same credential under this profile's private key.
/// The proof is not the API key, account login, or a Free-tier permission.
enum WorkPairCredentialProof {
    static func make(_ apiKey: String, scopedKey: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(("MAIN/work-pair/gemini/v1/" + apiKey).utf8),
                                             using: SymmetricKey(data: scopedKey)))
    }
    static func makeOpenRouter(_ apiKey: String, lane: String, scopedKey: Data) -> Data {
        // Domain-separated, lane-bound proof prevents even identical keys
        // from unlocking the opposite panel or a Gemini archive.
        Data(HMAC<SHA256>.authenticationCode(for: Data(("MAIN/work-pair/openrouter/v2/" + lane + "/" + apiKey).utf8),
                                             using: SymmetricKey(data: scopedKey)))
    }
    static func makeOpenRouterPreference(_ apiKey: String, scopedKey: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(("MAIN/openrouter/model-preference/v1/" + apiKey).utf8),
                                             using: SymmetricKey(data: scopedKey)))
    }
}
