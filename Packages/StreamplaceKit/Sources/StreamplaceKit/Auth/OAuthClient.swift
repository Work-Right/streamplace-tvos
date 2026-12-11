import Foundation

public enum OAuthError: Error, LocalizedError, Equatable {
    case invalidURL
    case metadata(String)
    case server(status: Int, error: String?, description: String?)
    case stateMismatch
    case issuerMismatch
    case missingCode
    case authorizationDenied(String)
    case notSignedIn
    case sessionExpired
    case insecureNode

    public var errorDescription: String? {
        switch self {
        case .invalidURL: "The sign-in address was invalid."
        case .metadata(let s): "The Streamplace server's sign-in settings couldn't be read: \(s)"
        case .server(_, let error, let description): description ?? error ?? "The sign-in server returned an error."
        case .stateMismatch: "The sign-in response didn't match this request. Please try again."
        case .issuerMismatch: "The sign-in response came from an unexpected server."
        case .missingCode: "The sign-in response was incomplete. Please try again."
        case .authorizationDenied(let s): s
        case .notSignedIn: "Sign in to chat."
        case .sessionExpired: "Your session expired. Sign in again to chat."
        case .insecureNode: "Signing in needs a secure (https) Streamplace server. Choose stream.place, or another https server, in Settings."
        }
    }
}

/// A signed-in atproto session issued by a Streamplace node acting as the
/// OAuth authorization server. The node forwards XRPC writes to the user's PDS.
public struct OAuthSession: Codable, Sendable, Equatable {
    public let nodeURL: URL
    public let issuer: String
    public let clientID: String
    public let tokenEndpoint: URL
    public let revocationEndpoint: URL?
    public let did: String
    public var handle: String?
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var dpopKey: Data
    public var dpopNonce: String?
}

/// Everything needed to finish a login after the browser returns.
public struct PendingAuthorization: Sendable {
    public let authorizeURL: URL
    /// The custom URL scheme the node redirects back to. Pass this to
    /// `ASWebAuthenticationSession(callbackURLScheme:)`.
    public let callbackScheme: String
    let state: String
    let verifier: String
    let redirectURI: String
    let clientID: String
    let metadata: ServerMetadata
    let dpopKey: DPoPKey
    let dpopNonce: String?
    let nodeURL: URL
    let handleHint: String
}

struct ServerMetadata: Decodable, Sendable {
    let issuer: String
    let authorization_endpoint: URL
    let token_endpoint: URL
    let pushed_authorization_request_endpoint: URL
    let revocation_endpoint: URL?
}

struct ClientMetadata: Decodable, Sendable {
    let client_id: String
    let scope: String?
    let redirect_uris: [String]?
}

struct TokenResponse: Decodable {
    let access_token: String
    let token_type: String?
    let refresh_token: String?
    let expires_in: Double?
    let sub: String?
    let scope: String?
}

/// Runs the atproto OAuth login against a Streamplace node, mirroring the
/// official app: PAR + PKCE + DPoP, with the node as issuer and the user's
/// handle passed as `login_hint`.
public struct OAuthClient: Sendable {
    public let nodeURL: URL
    /// Scheme a loopback dev node redirects back to (our own app scheme).
    public let appScheme: String
    /// Scheme a production node redirects back to. stream.place uses its
    /// official app's bundle ID (`tv.aquareum`); a self-hosted node uses
    /// whatever `--app-bundle-id` it was started with.
    public let nodeCallbackScheme: String
    private let http: URLSession

    public init(nodeURL: URL, appScheme: String, nodeCallbackScheme: String = "tv.aquareum", session: URLSession = .shared) {
        self.nodeURL = nodeURL
        self.appScheme = appScheme
        self.nodeCallbackScheme = nodeCallbackScheme
        self.http = session
    }

    public var isLoopback: Bool {
        guard nodeURL.scheme == "http", let host = nodeURL.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    /// The redirect URI the node expects, matching the JS client.
    var redirectURI: String {
        var comps = URLComponents(url: nodeURL, resolvingAgainstBaseURL: false)!
        if isLoopback {
            if comps.host == "localhost" { comps.host = "127.0.0.1" }
            comps.path = "/app-return/\(appScheme)"
        } else {
            comps.path = "/api/app-return"
        }
        return comps.url!.absoluteString
    }

    public func beginLogin(handle rawHandle: String) async throws -> PendingAuthorization {
        let handle = rawHandle.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        guard !handle.isEmpty else { throw OAuthError.authorizationDenied("Enter your handle, like alice.bsky.social.") }
        // Tokens are bearer credentials: never run the OAuth exchange in cleartext
        // except against this device's own loopback (local dev node).
        guard nodeURL.scheme == "https" || isLoopback else { throw OAuthError.insecureNode }

        let meta: ServerMetadata = try await getJSON(nodeURL.appending(path: ".well-known/oauth-authorization-server"))
        var clientMetaURL = URLComponents(url: nodeURL.appending(path: "oauth/downstream/client-metadata.json"), resolvingAgainstBaseURL: false)!
        clientMetaURL.queryItems = [URLQueryItem(name: "redirect_uri", value: redirectURI)]
        let clientMeta: ClientMetadata = try await getJSON(clientMetaURL.url!)

        var clientID = clientMeta.client_id
        // Older dev nodes advertise an HTTPS wrapper redirect for their
        // loopback client; build the self-describing loopback client_id.
        if isLoopback, clientID.hasPrefix("http://localhost?"), clientMeta.redirect_uris?.contains(redirectURI) != true {
            guard let scope = clientMeta.scope else { throw OAuthError.metadata("missing scope") }
            var c = URLComponents(string: "http://localhost")!
            c.queryItems = [URLQueryItem(name: "scope", value: scope), URLQueryItem(name: "redirect_uri", value: redirectURI)]
            clientID = c.url!.absoluteString
        }

        let pkce = PKCE()
        let state = CompanionProtocol.randomBase64URL(byteCount: 16)
        let key = DPoPKey()
        var params: [String: String] = [
            "client_id": clientID,
            "response_type": "code",
            "code_challenge": pkce.challenge,
            "code_challenge_method": "S256",
            "state": state,
            "redirect_uri": redirectURI,
            "response_mode": "query",
            "login_hint": handle,
        ]
        if let scope = clientMeta.scope { params["scope"] = scope }

        struct PARResponse: Decodable { let request_uri: String }
        let (par, nonce): (PARResponse, String?) = try await dpopPost(meta.pushed_authorization_request_endpoint, form: params, key: key, nonce: nil)

        var authorize = URLComponents(url: meta.authorization_endpoint, resolvingAgainstBaseURL: false)!
        authorize.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "request_uri", value: par.request_uri),
        ]
        guard let authorizeURL = authorize.url else { throw OAuthError.invalidURL }

        return PendingAuthorization(
            authorizeURL: authorizeURL,
            callbackScheme: isLoopback ? appScheme : nodeCallbackScheme,
            state: state,
            verifier: pkce.verifier,
            redirectURI: redirectURI,
            clientID: clientID,
            metadata: meta,
            dpopKey: key,
            dpopNonce: nonce,
            nodeURL: nodeURL,
            handleHint: handle
        )
    }

    public func completeLogin(_ pending: PendingAuthorization, callbackURL: URL) async throws -> OAuthSession {
        let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        if let error = value("error") {
            throw OAuthError.authorizationDenied(value("error_description") ?? (error == "access_denied" ? "Sign-in was cancelled." : error))
        }
        guard value("state") == pending.state else { throw OAuthError.stateMismatch }
        // RFC 9207: atproto requires `iss` on the response; a missing one is a mix-up risk.
        guard value("iss") == pending.metadata.issuer else { throw OAuthError.issuerMismatch }
        guard let code = value("code") else { throw OAuthError.missingCode }

        let (token, nonce): (TokenResponse, String?) = try await dpopPost(pending.metadata.token_endpoint, form: [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": pending.redirectURI,
            "code_verifier": pending.verifier,
            "client_id": pending.clientID,
        ], key: pending.dpopKey, nonce: pending.dpopNonce)

        guard let did = token.sub, did.hasPrefix("did:") else {
            throw OAuthError.metadata("token response missing subject")
        }
        return OAuthSession(
            nodeURL: pending.nodeURL,
            issuer: pending.metadata.issuer,
            clientID: pending.clientID,
            tokenEndpoint: pending.metadata.token_endpoint,
            revocationEndpoint: pending.metadata.revocation_endpoint,
            did: did,
            handle: pending.handleHint,
            accessToken: token.access_token,
            refreshToken: token.refresh_token,
            expiresAt: Date().addingTimeInterval(token.expires_in ?? 3600),
            dpopKey: pending.dpopKey.rawRepresentation,
            dpopNonce: nonce ?? pending.dpopNonce
        )
    }

    // MARK: HTTP helpers

    private func getJSON<T: Decodable>(_ url: URL) async throws -> T {
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await http.data(for: req)
        guard let status = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw OAuthError.metadata("HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0) from \(url.path)")
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            throw OAuthError.metadata("unexpected response from \(url.path)")
        }
    }

    /// POSTs a form with a DPoP proof, retrying once if the server asks for a
    /// fresh nonce. Returns the decoded body and the latest nonce.
    func dpopPost<T: Decodable>(_ url: URL, form: [String: String], key: DPoPKey, nonce: String?) async throws -> (T, String?) {
        try await OAuthHTTP.dpopPost(http, url: url, form: form, key: key, nonce: nonce)
    }
}

struct OAuthErrorBody: Decodable {
    let error: String?
    let error_description: String?
}

enum OAuthHTTP {
    static func formEncode(_ form: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = form.sorted { $0.key < $1.key }.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(v.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }

    static func dpopPost<T: Decodable>(_ http: URLSession, url: URL, form: [String: String], key: DPoPKey, nonce: String?) async throws -> (T, String?) {
        var currentNonce = nonce
        for attempt in 0..<2 {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(try key.proof(method: "POST", url: url, nonce: currentNonce), forHTTPHeaderField: "DPoP")
            req.httpBody = formEncode(form)
            let (data, resp) = try await http.data(for: req)
            guard let httpResp = resp as? HTTPURLResponse else { throw OAuthError.metadata("no response") }
            if let n = httpResp.value(forHTTPHeaderField: "DPoP-Nonce") { currentNonce = n }
            if (200..<300).contains(httpResp.statusCode) {
                do { return (try JSONDecoder().decode(T.self, from: data), currentNonce) } catch {
                    throw OAuthError.metadata("unexpected response from \(url.path)")
                }
            }
            let err = try? JSONDecoder().decode(OAuthErrorBody.self, from: data)
            if err?.error == "use_dpop_nonce", attempt == 0 { continue }
            throw OAuthError.server(status: httpResp.statusCode, error: err?.error, description: err?.error_description)
        }
        throw OAuthError.server(status: 400, error: "use_dpop_nonce", description: "The server kept asking for a new DPoP nonce.")
    }
}
