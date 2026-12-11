import Foundation
import Testing
@testable import StreamplaceKit

/// A URL protocol with its own handler, so these tests don't race the
/// serialized OAuth suite that owns `MockURLProtocol.handler`.
final class SocialMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (Int, Data)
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
        let (status, body) = handler(req)
        let resp = HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client!.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: body)
        client!.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func install(_ handler: @escaping Handler) -> URLSession {
        lock.withLock {
            requests = []
            self.handler = handler
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SocialMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func query(_ req: URLRequest) -> [String: String] {
        let items = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }
}

@Suite("Search, profiles and follows", .serialized)
struct SocialTests {
    static let node = URL(string: "https://node.test")!

    @Test func searchStripsAtAndSkipsEmptyQueries() async throws {
        let http = SocialMockURLProtocol.install { req in
            #expect(req.url?.path == "/xrpc/place.stream.live.searchActorsTypeahead")
            return (200, Data(#"{"actors":[{"did":"did:plc:a","handle":"alice.test"}]}"#.utf8))
        }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        let actors = try await api.searchActors("  @ali ")
        #expect(actors == [ProfileRef(did: "did:plc:a", handle: "alice.test")])
        let req = try #require(SocialMockURLProtocol.requests.last)
        #expect(SocialMockURLProtocol.query(req) == ["q": "ali", "limit": "20"])

        let none = try await api.searchActors(" @ ")
        #expect(none.isEmpty)
        #expect(SocialMockURLProtocol.requests.count == 1)
    }

    @Test func followRecordIsNilWhenNotFollowing() async throws {
        let http = SocialMockURLProtocol.install { req in
            let q = SocialMockURLProtocol.query(req)
            if q["subjectDID"] == "did:plc:followed" {
                return (200, Data(#"{"follow":{"uri":"at://did:plc:me/app.bsky.graph.follow/3k","cid":"bafy"}}"#.utf8))
            }
            return (200, Data("{}".utf8))
        }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        let yes = try await api.followRecord(viewer: "did:plc:me", subject: "did:plc:followed")
        let no = try await api.followRecord(viewer: "did:plc:me", subject: "did:plc:other")
        #expect(yes?.uri == "at://did:plc:me/app.bsky.graph.follow/3k")
        #expect(no == nil)
        let first = try #require(SocialMockURLProtocol.requests.first)
        #expect(first.url?.path == "/xrpc/place.stream.graph.getFollowingUser")
        #expect(SocialMockURLProtocol.query(first)["userDID"] == "did:plc:me")
    }

    @Test func latestLivestreamIsNilOn404() async throws {
        let http = SocialMockURLProtocol.install { _ in (404, Data()) }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        let stream = try await api.latestLivestream("did:plc:nobody")
        #expect(stream == nil)
        #expect(SocialMockURLProtocol.requests.last?.url?.path == "/api/livestream/did:plc:nobody")
    }

    @Test func followAndUnfollowWriteFollowRecords() async throws {
        let http = SocialMockURLProtocol.install { req in
            switch req.url?.path {
            case "/xrpc/com.atproto.repo.createRecord":
                return (200, Data(#"{"uri":"at://did:plc:me/app.bsky.graph.follow/3kf","cid":"bafy"}"#.utf8))
            case "/xrpc/com.atproto.repo.deleteRecord":
                return (200, Data("{}".utf8))
            default:
                return (404, Data())
            }
        }
        let session = OAuthSession(nodeURL: Self.node, issuer: "https://node.test", clientID: "cid",
                                   tokenEndpoint: Self.node.appending(path: "oauth/token"), revocationEndpoint: nil,
                                   did: "did:plc:me", handle: "me.test", accessToken: "at", refreshToken: "rt",
                                   expiresAt: Date().addingTimeInterval(3600), dpopKey: DPoPKey().rawRepresentation, dpopNonce: "n")
        let client = try AuthenticatedClient(session: session, store: MemorySessionStore(), http: http)

        let ref = try await client.follow("did:plc:streamer")
        let create = try #require(SocialMockURLProtocol.requests.last)
        let createData = try #require(create.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: createData) as? [String: Any])
        let record = try #require(body["record"] as? [String: Any])
        #expect(body["collection"] as? String == "app.bsky.graph.follow")
        #expect(record["$type"] as? String == "app.bsky.graph.follow")
        #expect(record["subject"] as? String == "did:plc:streamer")

        try await client.unfollow(ref)
        let delete = try #require(SocialMockURLProtocol.requests.last)
        let deleteData = try #require(delete.httpBody)
        let deleteBody = try #require(try JSONSerialization.jsonObject(with: deleteData) as? [String: String])
        #expect(deleteBody == ["repo": "did:plc:me", "collection": "app.bsky.graph.follow", "rkey": "3kf"])

        // Never deletes a record from another collection, even if handed one.
        await #expect(throws: StreamplaceError.invalidResponse) {
            try await client.unfollow(StrongRef(uri: "at://did:plc:me/place.stream.chat.message/x", cid: "c"))
        }
    }

    @Test func parsesAtURIs() {
        let uri = AtURI("at://did:plc:me/app.bsky.graph.follow/3kf")
        #expect(uri?.repo == "did:plc:me")
        #expect(uri?.collection == "app.bsky.graph.follow")
        #expect(uri?.rkey == "3kf")
        #expect(AtURI("https://x/y/z") == nil)
        #expect(AtURI("at://did:plc:me/app.bsky.graph.follow") == nil)
        #expect(AtURI("at://did:plc:me//3kf") == nil)
    }
}
