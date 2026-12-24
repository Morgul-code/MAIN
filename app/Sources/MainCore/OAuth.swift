import Foundation
import CryptoKit

extension Data {
    var url64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(url64 string: String) {
        let padded = string.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: (4 - string.count % 4) % 4)
        guard !string.isEmpty, let data = Data(base64Encoded: padded), data.url64 == string else { return nil }
        self = data
    }
}

enum SIWC {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let discovery = URL(string: issuer + "/.well-known/openid-configuration")!
    static let authorize = URL(string: issuer + "/api/accounts/authorize")!
    static let token = URL(string: issuer + "/api/accounts/oauth/token")!
    static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    static let dynamic = "dynamic_agent_client"
    static let direct: Set<String> = ["resource.invoke", "chatgpt.tokens.use.direct"]

    static func encoded(_ params: [String: String]) -> String {
        let alphabet = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return params.keys.sorted().map {
            $0 + "=" + params[$0]!.addingPercentEncoding(withAllowedCharacters: alphabet)!
        }.joined(separator: "&")
    }

    static func post(_ url: URL, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(encoded(fields).utf8)
        return request
    }

    struct Discovery: Decodable {
        let issuer: String
        let jwks_uri, revocation_endpoint: URL

        func validate() throws {
            guard issuer == SIWC.issuer,
                  jwks_uri.absoluteString == issuer + "/.well-known/jwks.json",
                  revocation_endpoint.absoluteString == issuer + "/api/accounts/oauth/revoke"
            else { throw Failure.identity }
        }
    }

    struct Attempt {
        let hostID: String
        let client: String?
        let port: UInt16
        let state = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).url64 }
        let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).url64 }
        let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).url64 }
        var redirect: String { "http://127.0.0.1:\(port)/auth/callback" }

        func authorization(consent: Bool) -> URL {
            var fields = [
                "client_id": client ?? dynamic, "ext_agent_host_id": hostID,
                "response_type": "code", "redirect_uri": redirect, "scope": scopes, "resource": resource,
                "state": state, "nonce": nonce, "code_challenge_method": "S256",
                "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).url64
            ]
            if client == nil { fields["agent_name_hint"] = "MAIN" }
            if consent { fields["prompt"] = "consent" }
            return URL(string: authorize.absoluteString + "?" + encoded(fields))!
        }

        func callback(_ url: URL) throws -> Grant {
            guard url.absoluteString.hasPrefix(redirect + "?"), url.fragment == nil,
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            else { throw Failure.callback }
            var fields = [String: String]()
            for item in items {
                guard fields[item.name] == nil else { throw Failure.callback }
                fields[item.name] = item.value ?? ""
            }
            guard fields["state"] == state, fields["iss"] == nil || fields["iss"] == issuer else {
                throw Failure.callback
            }
            if let error = fields["error"] {
                throw error == "access_denied" ? Failure.denied : Failure.callback
            }
            guard let code = fields["code"], !code.isEmpty,
                  let issued = fields["client_id"] ?? client, !issued.isEmpty,
                  issued != dynamic, client == nil || client == issued else { throw Failure.callback }
            return Grant(code: code, client: issued)
        }

        func exchange(_ grant: Grant) -> URLRequest {
            SIWC.post(token, ["grant_type": "authorization_code", "client_id": grant.client,
                              "code": grant.code, "code_verifier": verifier,
                              "redirect_uri": redirect, "resource": resource])
        }
    }

    struct Grant: Sendable { let code, client: String }
}
