import CryptoKit
import Foundation

/// A DPoP (RFC 9449) key pair and proof generator. Proofs are ES256 JWTs that
/// bind each request (method + URL, plus the access token hash when calling a
/// resource) to this key.
public struct DPoPKey: Sendable {
    public let privateKey: P256.Signing.PrivateKey

    public init() {
        privateKey = P256.Signing.PrivateKey()
    }

    public init(rawRepresentation: Data) throws {
        privateKey = try P256.Signing.PrivateKey(rawRepresentation: rawRepresentation)
    }

    public var rawRepresentation: Data { privateKey.rawRepresentation }

    /// Public key as a JWK (`kty`, `crv`, `x`, `y`).
    public var publicJWK: [String: String] {
        let raw = privateKey.publicKey.rawRepresentation // x || y, 32 bytes each
        return [
            "kty": "EC",
            "crv": "P-256",
            "x": raw.prefix(32).base64URLEncoded(),
            "y": raw.suffix(32).base64URLEncoded(),
        ]
    }

    /// Builds a DPoP proof JWT.
    /// - Parameters:
    ///   - method: HTTP method, e.g. `POST`.
    ///   - url: Target URL. The query and fragment are stripped per the spec.
    ///   - nonce: The most recent `DPoP-Nonce` from this server, if any.
    ///   - accessToken: When calling a resource server, the token to bind (`ath`).
    public func proof(method: String, url: URL, nonce: String?, accessToken: String? = nil, now: Date = Date()) throws -> String {
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        comps?.query = nil
        comps?.fragment = nil
        guard let htu = comps?.url?.absoluteString else { throw OAuthError.invalidURL }

        let header: [String: Any] = ["typ": "dpop+jwt", "alg": "ES256", "jwk": publicJWK]
        var payload: [String: Any] = [
            "jti": UUID().uuidString,
            "htm": method.uppercased(),
            "htu": htu,
            "iat": Int(now.timeIntervalSince1970),
        ]
        if let nonce { payload["nonce"] = nonce }
        if let accessToken {
            payload["ath"] = Data(SHA256.hash(data: Data(accessToken.utf8))).base64URLEncoded()
        }
        let h = try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]).base64URLEncoded()
        let p = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]).base64URLEncoded()
        let signingInput = Data("\(h).\(p)".utf8)
        let signature = try privateKey.signature(for: signingInput)
        return "\(h).\(p).\(signature.rawRepresentation.base64URLEncoded())"
    }
}

/// PKCE (RFC 7636) S256 verifier/challenge pair.
public struct PKCE: Sendable {
    public let verifier: String
    public let challenge: String

    public init() {
        verifier = CompanionProtocol.randomBase64URL(byteCount: 32)
        challenge = PKCE.challenge(for: verifier)
    }

    public static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded()
    }
}
