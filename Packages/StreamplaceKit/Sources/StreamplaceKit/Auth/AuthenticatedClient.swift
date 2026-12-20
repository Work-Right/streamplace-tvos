import Foundation
import Security

/// Persists the signed-in session.
public protocol SessionStore: Sendable {
    func load() -> OAuthSession?
    func save(_ session: OAuthSession) throws
    func clear()
}

/// Keychain-backed session storage. The DPoP private key and refresh token
/// live here, so they never go in UserDefaults.
public struct KeychainSessionStore: SessionStore {
    private let service: String
    private let account: String

    public init(service: String = "place.stream.session", account: String = "default") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func load() -> OAuthSession? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(OAuthSession.self, from: data)
    }

    public func save(_ session: OAuthSession) throws {
        let data = try JSONEncoder().encode(session)
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Couldn't save your sign-in to the Keychain (\(status))."])
        }
    }

    public func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

/// Makes DPoP-authenticated XRPC calls to the Streamplace node, refreshing
/// tokens and nonces as needed. The node forwards repo writes to the user's PDS.
public actor AuthenticatedClient {
    public private(set) var session: OAuthSession
    private let store: SessionStore
    private let http: URLSession
    private let key: DPoPKey
    private var refreshTask: Task<Void, Error>?

    public init(session: OAuthSession, store: SessionStore, http: URLSession = .shared) throws {
        self.session = session
        self.store = store
        self.http = http
        self.key = try DPoPKey(rawRepresentation: session.dpopKey)
        self.did = session.did
    }

    /// The signed-in user's DID. It never changes for a session (refresh rejects a different `sub`).
    public nonisolated let did: String

    // MARK: Records

    /// `com.atproto.repo.createRecord` for the signed-in user. With `rkey`, sending
    /// the same record again can't create a second one.
    public func createRecord<R: Encodable & Sendable>(collection: String, rkey: String? = nil, record: R) async throws -> StrongRef {
        let body = try JSONEncoder().encode(CreateRecordBody(repo: session.did, collection: collection, rkey: rkey, record: record))
        let data = try await send(method: "POST", xrpc: "com.atproto.repo.createRecord", body: body)
        do { return try JSONDecoder().decode(StrongRef.self, from: data) } catch { throw StreamplaceError.invalidResponse }
    }

    /// `com.atproto.repo.deleteRecord` for the signed-in user.
    public func deleteRecord(collection: String, rkey: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["repo": session.did, "collection": collection, "rkey": rkey])
        _ = try await send(method: "POST", xrpc: "com.atproto.repo.deleteRecord", body: body)
    }

    /// Revokes the refresh token on the node (best effort) and clears storage.
    public func signOut() async {
        if let endpoint = session.revocationEndpoint {
            let token = session.refreshToken ?? session.accessToken
            _ = try? await OAuthHTTP.dpopPost(http, url: endpoint, form: ["token": token, "client_id": session.clientID], key: key, nonce: session.dpopNonce) as (EmptyBody, String?)
        }
        store.clear()
    }

    // MARK: Transport

    func send(method: String, xrpc: String, body: Data?) async throws -> Data {
        if session.expiresAt.timeIntervalSinceNow < 60 { try await refresh() }
        var refreshed = false
        for attempt in 0..<3 {
            let url = session.nodeURL.appending(path: "xrpc/\(xrpc)")
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = 20
            if let body {
                req.httpBody = body
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("DPoP \(session.accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue(try key.proof(method: method, url: url, nonce: session.dpopNonce, accessToken: session.accessToken), forHTTPHeaderField: "DPoP")

            let (data, resp) = try await http.data(for: req)
            guard let httpResp = resp as? HTTPURLResponse else { throw StreamplaceError.invalidResponse }
            if let n = httpResp.value(forHTTPHeaderField: "DPoP-Nonce"), n != session.dpopNonce {
                session.dpopNonce = n
                try? store.save(session)
            }
            if (200..<300).contains(httpResp.statusCode) { return data }

            if httpResp.statusCode == 401, attempt < 2 {
                let wwwAuth = httpResp.value(forHTTPHeaderField: "WWW-Authenticate") ?? ""
                if wwwAuth.contains("use_dpop_nonce") || String(data: data, encoding: .utf8)?.contains("use_dpop_nonce") == true {
                    continue
                }
                if !refreshed {
                    refreshed = true
                    try await refresh()
                    continue
                }
            }
            try StreamplaceAPI.check(resp, data: data)
        }
        throw StreamplaceError.invalidResponse
    }

    /// Refreshes the access token, coalescing concurrent callers.
    func refresh() async throws {
        if let refreshTask { return try await refreshTask.value }
        let task = Task { try await self.performRefresh() }
        refreshTask = task
        defer { refreshTask = nil }
        try await task.value
    }

    private func performRefresh() async throws {
        guard let refreshToken = session.refreshToken else {
            store.clear()
            throw OAuthError.sessionExpired
        }
        do {
            let (token, nonce): (TokenResponse, String?) = try await OAuthHTTP.dpopPost(http, url: session.tokenEndpoint, form: [
                "grant_type": "refresh_token",
                "refresh_token": refreshToken,
                "client_id": session.clientID,
            ], key: key, nonce: session.dpopNonce)
            if let sub = token.sub, sub != session.did { throw OAuthError.issuerMismatch }
            session.accessToken = token.access_token
            session.refreshToken = token.refresh_token ?? refreshToken
            session.expiresAt = Date().addingTimeInterval(token.expires_in ?? 3600)
            session.dpopNonce = nonce ?? session.dpopNonce
            try store.save(session)
        } catch OAuthError.server(_, "invalid_grant", _) {
            // The refresh token itself was rejected (revoked or expired). Anything
            // else (a nonce race, clock-skewed DPoP proof, 5xx) is transient: keep
            // the session and let the caller retry.
            store.clear()
            throw OAuthError.sessionExpired
        }
    }
}

struct CreateRecordBody<Rec: Encodable>: Encodable {
    let repo: String
    let collection: String
    let rkey: String?
    let record: Rec
}

struct EmptyBody: Decodable {}
