import CryptoKit
import Foundation
import Testing
@testable import StreamplaceKit

/// Serves canned responses so OAuth flows run without a network.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (Int, [String: String], Data)
    nonisolated(unsafe) static var handler: Handler?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var req = request
        if req.httpBody == nil, let stream = req.httpBodyStream {
            stream.open()
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            stream.close()
            req.httpBody = data
        }
        let handler = Self.lock.withLock { () -> Handler? in
            Self.requests.append(req)
            return Self.handler
        }
        guard let handler else { return client!.urlProtocol(self, didFailWithError: URLError(.badServerResponse)) }
        let (status, headers, body) = handler(req)
        let resp = HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client!.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: body)
        client!.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }
}

final class MemorySessionStore: SessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: OAuthSession?
    func load() -> OAuthSession? { lock.withLock { value } }
    func save(_ session: OAuthSession) throws { lock.withLock { value = session } }
    func clear() { lock.withLock { value = nil } }
}

func decodeJWTPart(_ s: Substring) throws -> [String: Any] {
    var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while b64.count % 4 != 0 { b64 += "=" }
    let data = try #require(Data(base64Encoded: b64))
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

func base64URLDecode(_ s: Substring) -> Data? {
    var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while b64.count % 4 != 0 { b64 += "=" }
    return Data(base64Encoded: b64)
}

func formValues(_ body: Data?) -> [String: String] {
    guard let body, let s = String(data: body, encoding: .utf8) else { return [:] }
    var out: [String: String] = [:]
    for pair in s.split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
        if kv.count == 2 { out[kv[0]] = kv[1] }
    }
    return out
}

@Suite("Auth primitives")
struct AuthPrimitiveTests {
    @Test func pkceMatchesRFC7636Vector() {
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let p = PKCE()
        #expect(p.verifier.count >= 43)
        #expect(PKCE.challenge(for: p.verifier) == p.challenge)
    }

    @Test func dpopProofIsValidES256JWT() throws {
        let key = DPoPKey()
        let url = URL(string: "https://stream.place/xrpc/com.atproto.repo.createRecord?x=1#frag")!
        let jwt = try key.proof(method: "post", url: url, nonce: "n1", accessToken: "tok", now: Date(timeIntervalSince1970: 1000))
        let parts = jwt.split(separator: ".")
        #expect(parts.count == 3)

        let header = try decodeJWTPart(parts[0])
        #expect(header["typ"] as? String == "dpop+jwt")
        #expect(header["alg"] as? String == "ES256")
        let jwk = try #require(header["jwk"] as? [String: String])
        #expect(jwk["crv"] == "P-256")
        #expect(jwk["d"] == nil) // never leak the private key

        let payload = try decodeJWTPart(parts[1])
        #expect(payload["htm"] as? String == "POST")
        #expect(payload["htu"] as? String == "https://stream.place/xrpc/com.atproto.repo.createRecord")
        #expect(payload["iat"] as? Int == 1000)
        #expect(payload["nonce"] as? String == "n1")
        #expect(payload["ath"] as? String == Data(SHA256.hash(data: Data("tok".utf8))).base64URLEncoded())

        // Signature verifies against the embedded public key.
        let x = try #require(base64URLDecode(Substring(jwk["x"]!)))
        let y = try #require(base64URLDecode(Substring(jwk["y"]!)))
        let pub = try P256.Signing.PublicKey(rawRepresentation: x + y)
        let sig = try P256.Signing.ECDSASignature(rawRepresentation: try #require(base64URLDecode(parts[2])))
        #expect(pub.isValidSignature(sig, for: Data("\(parts[0]).\(parts[1])".utf8)))

        // Round-trips through storage.
        let restored = try DPoPKey(rawRepresentation: key.rawRepresentation)
        #expect(restored.publicJWK == key.publicJWK)
    }

    @Test func formEncodingEscapesReservedCharacters() {
        let body = String(data: OAuthHTTP.formEncode(["a": "x y+z&=", "b": "https://x/?q=1"]), encoding: .utf8)
        #expect(body == "a=x%20y%2Bz%26%3D&b=https%3A%2F%2Fx%2F%3Fq%3D1")
    }

    @Test func redirectURIs() {
        let prod = OAuthClient(nodeURL: URL(string: "https://stream.place")!, appScheme: "place.stream.companion")
        #expect(prod.redirectURI == "https://stream.place/api/app-return")
        #expect(!prod.isLoopback)
        let local = OAuthClient(nodeURL: URL(string: "http://localhost:38080")!, appScheme: "place.stream.companion")
        #expect(local.isLoopback)
        #expect(local.redirectURI == "http://127.0.0.1:38080/app-return/place.stream.companion")
    }
}

@Suite("Chat composer")
struct ComposerTests {
    @Test func detectsMentionsAndLinksWithByteOffsets() {
        let text = "héllo 👋 @Alice.bsky.social see https://example.com/x?y=1. (@bob.test)"
        let c = ChatComposer.detect(in: text)
        #expect(c.count == 3)
        func slice(_ cand: ChatComposer.Candidate) -> String {
            String(decoding: Array(text.utf8)[cand.byteStart..<cand.byteEnd], as: UTF8.self)
        }
        #expect(c[0].kind == .mention(handle: "alice.bsky.social"))
        #expect(slice(c[0]) == "@Alice.bsky.social")
        #expect(c[1].kind == .link("https://example.com/x?y=1"))
        #expect(slice(c[1]) == "https://example.com/x?y=1")
        #expect(c[2].kind == .mention(handle: "bob.test"))
        #expect(slice(c[2]) == "@bob.test")
    }

    @Test func linksKeepBalancedBrackets() {
        let wiki = "see https://en.wikipedia.org/wiki/Swift_(programming_language)."
        let a = ChatComposer.detect(in: wiki)
        #expect(a.count == 1)
        if case .link(let url) = a.first?.kind { #expect(url == "https://en.wikipedia.org/wiki/Swift_(programming_language)") }
        let wrapped = ChatComposer.detect(in: "(https://stream.place)")
        if case .link(let url) = wrapped.first?.kind { #expect(url == "https://stream.place") }
        #expect(wrapped.first?.byteEnd == 21)
    }

    @Test func signInRefusesCleartextNonLoopbackNodes() async {
        let lan = OAuthClient(nodeURL: URL(string: "http://192.168.1.20:38080")!, appScheme: "place.stream.companion")
        await #expect(throws: OAuthError.insecureNode) { _ = try await lan.beginLogin(handle: "me.test") }
    }

    @Test func emailIsNotAMention() {
        #expect(ChatComposer.detect(in: "mail me@example.com").isEmpty)
    }

    @Test func validation() {
        #expect(throws: ChatComposer.ValidationError.empty) { try ChatComposer.validate("   \n") }
        #expect(throws: ChatComposer.ValidationError.tooLong) { try ChatComposer.validate(String(repeating: "a", count: 301)) }
        #expect((try? ChatComposer.validate("  hi  ")) == "hi")
    }

    @Test func buildsRecordWithResolvedMentionsAndReply() async throws {
        let parent = ChatMessage(uri: "at://did:plc:p/place.stream.chat.message/1", cid: "cidp", author: Author(did: "did:plc:p", handle: "p.test"),
                                 record: ChatMessageRecord(text: "q", createdAt: "", streamer: "did:plc:s", facets: nil, reply: nil), indexedAt: "")
        let record = try await ChatComposer.makeRecord(text: "@known.test @unknown.test hi", streamerDID: "did:plc:s", replyTo: parent,
                                                       now: Date(timeIntervalSince1970: 0)) { handle in
            handle == "known.test" ? "did:plc:known" : nil
        }
        #expect(record.facets == [Facet(index: .init(byteStart: 0, byteEnd: 11), features: [.mention(did: "did:plc:known")])])
        #expect(record.reply?.parent == StrongRef(uri: parent.uri, cid: "cidp"))
        #expect(record.createdAt == "1970-01-01T00:00:00.000Z")

        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        #expect(json["$type"] as? String == "place.stream.chat.message")
        #expect(json["streamer"] as? String == "did:plc:s")
    }
}

@Suite("OAuth flow (mocked node)", .serialized)
struct OAuthFlowTests {
    static let node = URL(string: "https://node.test")!

    static func installHandler() {
        MockURLProtocol.lock.withLock { MockURLProtocol.requests = [] }
        MockURLProtocol.handler = { req in
            let path = req.url!.path
            let dpop = req.value(forHTTPHeaderField: "DPoP")
            let nonceInProof: String? = dpop.flatMap { jwt in
                let parts = jwt.split(separator: ".")
                return (try? decodeJWTPart(parts[1]))?["nonce"] as? String
            }
            switch path {
            case "/.well-known/oauth-authorization-server":
                return (200, [:], Data(#"{"issuer":"https://node.test","authorization_endpoint":"https://node.test/oauth/authorize","token_endpoint":"https://node.test/oauth/token","pushed_authorization_request_endpoint":"https://node.test/oauth/par","revocation_endpoint":"https://node.test/oauth/revoke"}"#.utf8))
            case "/oauth/downstream/client-metadata.json":
                return (200, [:], Data(#"{"client_id":"https://node.test/oauth/downstream/client-metadata.json","scope":"atproto","redirect_uris":["https://node.test/api/app-return"]}"#.utf8))
            case "/oauth/par", "/oauth/token":
                // Require a server nonce, as real atproto servers do.
                guard nonceInProof == "srv-nonce-1" else {
                    return (400, ["DPoP-Nonce": "srv-nonce-1"], Data(#"{"error":"use_dpop_nonce"}"#.utf8))
                }
                if path == "/oauth/par" { return (201, [:], Data(#"{"request_uri":"urn:ietf:params:oauth:request_uri:abc","expires_in":60}"#.utf8)) }
                let form = formValues(req.httpBody)
                if form["grant_type"] == "refresh_token" {
                    return (200, [:], Data(#"{"access_token":"at2","token_type":"DPoP","refresh_token":"rt2","expires_in":3600,"sub":"did:plc:me"}"#.utf8))
                }
                return (200, [:], Data(#"{"access_token":"at1","token_type":"DPoP","refresh_token":"rt1","expires_in":3600,"sub":"did:plc:me"}"#.utf8))
            case "/xrpc/com.atproto.repo.createRecord":
                if req.value(forHTTPHeaderField: "Authorization") == "DPoP at1" {
                    // Simulate an expired token on the resource server.
                    return (401, ["WWW-Authenticate": #"DPoP error="invalid_token""#], Data(#"{"error":"invalid_token"}"#.utf8))
                }
                return (200, [:], Data(#"{"uri":"at://did:plc:me/place.stream.chat.message/new","cid":"bafynew"}"#.utf8))
            default:
                return (404, [:], Data())
            }
        }
    }

    @Test func fullLoginThenSendWithRefresh() async throws {
        Self.installHandler()
        let http = MockURLProtocol.session()
        let client = OAuthClient(nodeURL: Self.node, appScheme: "place.stream.companion", session: http)

        let pending = try await client.beginLogin(handle: " @me.test ")
        #expect(pending.callbackScheme == "tv.aquareum")
        #expect(pending.authorizeURL.absoluteString.hasPrefix("https://node.test/oauth/authorize?"))
        #expect(pending.authorizeURL.query?.contains("request_uri=urn") == true)

        let par = try #require(MockURLProtocol.requests.last { $0.url?.path == "/oauth/par" })
        let parForm = formValues(par.httpBody)
        #expect(parForm["login_hint"] == "me.test")
        #expect(parForm["code_challenge_method"] == "S256")
        #expect(parForm["redirect_uri"] == "https://node.test/api/app-return")

        // Wrong state is rejected.
        await #expect(throws: OAuthError.stateMismatch) {
            _ = try await client.completeLogin(pending, callbackURL: URL(string: "tv.aquareum:/?code=c&state=nope")!)
        }
        // A denied authorization surfaces the description.
        await #expect(throws: OAuthError.authorizationDenied("Sign-in was cancelled.")) {
            _ = try await client.completeLogin(pending, callbackURL: URL(string: "tv.aquareum:/?error=access_denied&state=\(pending.state)")!)
        }

        // RFC 9207: a response without `iss`, or from another issuer, is rejected.
        await #expect(throws: OAuthError.issuerMismatch) {
            _ = try await client.completeLogin(pending, callbackURL: URL(string: "tv.aquareum:/?code=c1&state=\(pending.state)")!)
        }
        await #expect(throws: OAuthError.issuerMismatch) {
            _ = try await client.completeLogin(pending, callbackURL: URL(string: "tv.aquareum:/?code=c1&state=\(pending.state)&iss=https%3A%2F%2Fevil.test")!)
        }

        let session = try await client.completeLogin(pending, callbackURL: URL(string: "tv.aquareum:/?code=c1&state=\(pending.state)&iss=https%3A%2F%2Fnode.test")!)
        #expect(session.did == "did:plc:me")
        #expect(session.accessToken == "at1")
        #expect(session.dpopNonce == "srv-nonce-1")

        let token = try #require(MockURLProtocol.requests.last { $0.url?.path == "/oauth/token" })
        #expect(formValues(token.httpBody)["code_verifier"] == pending.verifier)

        // Sending: the first attempt is 401 → refresh → retry succeeds.
        let store = MemorySessionStore()
        let authed = try AuthenticatedClient(session: session, store: store, http: http)
        let ref = try await authed.createRecord(collection: "place.stream.chat.message",
                                                record: ChatMessageRecord(text: "hi", createdAt: "2026-01-01T00:00:00Z", streamer: "did:plc:s", facets: nil, reply: nil))
        #expect(ref.uri == "at://did:plc:me/place.stream.chat.message/new")
        #expect(store.load()?.accessToken == "at2")
        #expect(store.load()?.refreshToken == "rt2")

        let create = try #require(MockURLProtocol.requests.last { $0.url?.path == "/xrpc/com.atproto.repo.createRecord" })
        let body = try JSONSerialization.jsonObject(with: try #require(create.httpBody)) as! [String: Any]
        #expect(body["repo"] as? String == "did:plc:me")
        #expect(body["collection"] as? String == "place.stream.chat.message")
        let proof = try decodeJWTPart(create.value(forHTTPHeaderField: "DPoP")!.split(separator: ".")[1])
        #expect(proof["ath"] as? String == Data(SHA256.hash(data: Data("at2".utf8))).base64URLEncoded())
    }

    /// Talks to the real stream.place: fetches metadata and pushes an
    /// authorization request. Opt in with SP_LIVE_TESTS=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SP_LIVE_TESTS"] == "1"))
    func liveParAgainstStreamPlace() async throws {
        let client = OAuthClient(nodeURL: URL(string: "https://stream.place")!, appScheme: "place.stream.companion")
        let pending = try await client.beginLogin(handle: "bsky.app")
        #expect(pending.authorizeURL.host == "stream.place")
        #expect(pending.callbackScheme == "tv.aquareum")
    }
}
