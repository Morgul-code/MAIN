import Foundation
import Security

// Verify with the platform's RS256 implementation. Only issuer-supplied JWKS are accepted.
enum Identity {
    struct JWKS: Decodable {
        struct Key: Decodable {
            let kid, kty: String
            let alg, use, n, e: String?
        }
        let keys: [Key]
    }
    private struct Header: Decodable {
        let kid, alg: String
        let crit: [String]?
    }
    struct Claims: Decodable {
        let iss, sub: String
        let aud: Audience
        let exp, iat: Double
        let nbf: Double?
        let nonce, azp: String?
    }
    struct Audience: Decodable {
        let values: [String]
        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            if let string = try? field.decode(String.self) { values = [string] }
            else { values = try field.decode([String].self) }
        }
    }

    static func verify(_ jwt: String, keys: Data, client: String, nonce: String,
                       refreshing: Bool = false, now: Date = Date()) throws -> Claims {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let decoder = JSONDecoder()
        guard parts.count == 3, let h = Data(url64: parts[0]), let payload = Data(url64: parts[1]),
              let signature = Data(url64: parts[2]), let header = try? decoder.decode(Header.self, from: h),
              header.alg == "RS256", !header.kid.isEmpty, header.crit == nil,
              let jwks = try? decoder.decode(JWKS.self, from: keys) else { throw Failure.identity }
        let matches = jwks.keys.filter { $0.kid == header.kid }
        guard matches.count == 1, let k = matches.first, k.kty == "RSA",
              k.alg == nil || k.alg == "RS256", k.use == nil || k.use == "sig",
              let modulus = Data(url64: k.n ?? ""), (256...1024).contains(modulus.count),
              let exponent = Data(url64: k.e ?? ""), exponent.count <= 8,
              let publicKey = rsaPublicKey(modulus, exponent),
              SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data((parts[0] + "." + parts[1]).utf8) as CFData, signature as CFData, nil),
              let claims = try? decoder.decode(Claims.self, from: payload)
        else { throw Failure.identity }
        let time = now.timeIntervalSince1970
        guard claims.iss == SIWC.issuer, !claims.sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              claims.aud.values.contains(client), claims.azp == nil || claims.azp == client,
              claims.aud.values.count == 1 || claims.azp == client,
              claims.exp > time, claims.iat <= time + 5, claims.exp > claims.iat,
              (claims.nbf ?? 0) <= time + 5,
              claims.nonce == nonce || (refreshing && claims.nonce == nil)
        else { throw Failure.identity }
        return claims
    }

    // SecKey accepts a DER PKCS#1 SEQUENCE of two unsigned JWK integers.
    private static func rsaPublicKey(_ n: Data, _ e: Data) -> SecKey? {
        func field(_ type: UInt8, _ bytes: Data) -> Data {
            let count = bytes.count
            let length: [UInt8] = count < 128 ? [UInt8(count)] :
                count < 256 ? [0x81, UInt8(count)] : [0x82, UInt8(count >> 8), UInt8(count & 255)]
            return Data([type] + length) + bytes
        }
        func integer(_ data: Data) -> Data {
            field(2, (data.first ?? 0) >= 128 ? Data([0]) + data : data)
        }
        let key = field(0x30, integer(n) + integer(e))
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        return SecKeyCreateWithData(key as CFData, attributes as CFDictionary, nil)
    }
}
