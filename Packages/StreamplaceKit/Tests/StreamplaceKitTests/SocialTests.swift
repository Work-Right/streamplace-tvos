import Foundation
import Testing
@testable import StreamplaceKit

/// A URL protocol whose handlers are keyed by host, so suites that run in
/// parallel (each on its own host) never see each other's requests. Separate
/// from `MockURLProtocol`, which the serialized OAuth suite owns.
final class SocialMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (Int, Data)
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    nonisolated(unsafe) private static var log: [String: [URLRequest]] = [:]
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
        let host = req.url?.host() ?? ""
        let handler = Self.lock.withLock { () -> Handler? in
            Self.log[host, default: []].append(req)
            return Self.handlers[host]
        }
        guard let handler else { return client!.urlProtocol(self, didFailWithError: URLError(.badServerResponse)) }
        let (status, body) = handler(req)
        let resp = HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client!.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: body)
        client!.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func install(host: String, _ handler: @escaping Handler) -> URLSession {
        lock.withLock {
            log[host] = []
            handlers[host] = handler
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SocialMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func requests(_ host: String) -> [URLRequest] {
        lock.withLock { log[host] ?? [] }
    }

    static func query(_ req: URLRequest) -> [String: String] {
        let items = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }
}

@Suite("Search, profiles and follows", .serialized)
struct SocialTests {
    static let node = URL(string: "https://social.test")!
    static var requests: [URLRequest] { SocialMockURLProtocol.requests("social.test") }

    @Test func searchStripsAtAndSkipsEmptyQueries() async throws {
        let http = SocialMockURLProtocol.install(host: "social.test") { req in
            #expect(req.url?.path == "/xrpc/place.stream.live.searchActorsTypeahead")
            return (200, Data(#"{"actors":[{"did":"did:plc:a","handle":"alice.test"}]}"#.utf8))
        }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        let actors = try await api.searchActors("  @ali ")
        #expect(actors == [ProfileRef(did: "did:plc:a", handle: "alice.test")])
        let req = try #require(Self.requests.last)
        #expect(SocialMockURLProtocol.query(req) == ["q": "ali", "limit": "20"])

        let none = try await api.searchActors(" @ ")
        #expect(none.isEmpty)
        #expect(Self.requests.count == 1)
    }

    @Test func followRecordIsNilWhenNotFollowing() async throws {
        let http = SocialMockURLProtocol.install(host: "social.test") { req in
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
        let first = try #require(Self.requests.first)
        #expect(first.url?.path == "/xrpc/place.stream.graph.getFollowingUser")
        #expect(SocialMockURLProtocol.query(first)["userDID"] == "did:plc:me")
    }

    @Test func latestLivestreamIsNilOn404() async throws {
        let http = SocialMockURLProtocol.install(host: "social.test") { _ in (404, Data()) }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        let stream = try await api.latestLivestream("did:plc:nobody")
        #expect(stream == nil)
        #expect(Self.requests.last?.url?.path == "/api/livestream/did:plc:nobody")
    }

    @Test func followAndUnfollowWriteFollowRecords() async throws {
        let http = SocialMockURLProtocol.install(host: "social.test") { req in
            switch req.url?.path {
            case "/xrpc/com.atproto.repo.createRecord":
                return (200, Data(#"{"uri":"at://did:plc:me/app.bsky.graph.follow/3kf","cid":"bafy"}"#.utf8))
            case "/xrpc/com.atproto.repo.deleteRecord":
                return (200, Data("{}".utf8))
            default:
                return (404, Data())
            }
        }
        let session = OAuthSession(nodeURL: Self.node, issuer: "https://issuer.test", clientID: "cid",
                                   tokenEndpoint: Self.node.appending(path: "oauth/token"), revocationEndpoint: nil,
                                   did: "did:plc:me", handle: "me.test", accessToken: "at", refreshToken: "rt",
                                   expiresAt: Date().addingTimeInterval(3600), dpopKey: DPoPKey().rawRepresentation, dpopNonce: "n")
        let client = try AuthenticatedClient(session: session, store: MemorySessionStore(), http: http)

        let ref = try await client.follow("did:plc:streamer")
        let create = try #require(Self.requests.last)
        let createData = try #require(create.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: createData) as? [String: Any])
        let record = try #require(body["record"] as? [String: Any])
        #expect(body["collection"] as? String == "app.bsky.graph.follow")
        #expect(record["$type"] as? String == "app.bsky.graph.follow")
        #expect(record["subject"] as? String == "did:plc:streamer")

        try await client.unfollow(ref)
        let delete = try #require(Self.requests.last)
        let deleteData = try #require(delete.httpBody)
        let deleteBody = try #require(try JSONSerialization.jsonObject(with: deleteData) as? [String: String])
        #expect(deleteBody == ["repo": "did:plc:me", "collection": "app.bsky.graph.follow", "rkey": "3kf"])

        // Never deletes a record from another collection, even if handed one.
        await #expect(throws: StreamplaceError.invalidResponse) {
            try await client.unfollow(StrongRef(uri: "at://did:plc:me/place.stream.chat.message/x", cid: "c"))
        }
        // Or a follow record from someone else's repo.
        await #expect(throws: StreamplaceError.invalidResponse) {
            try await client.unfollow(StrongRef(uri: "at://did:plc:other/app.bsky.graph.follow/3kf", cid: "c"))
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

@Suite("Videos", .serialized)
struct VideoTests {
    static let node = URL(string: "https://videos.test")!
    static var requests: [URLRequest] { SocialMockURLProtocol.requests("videos.test") }

    @Test func decodesRealVideoList() throws {
        let page = try JSONDecoder().decode(VideoListPage.self, from: try fixture("getVideoList"))
        #expect(page.videos.count == 3)
        let first = try #require(page.videos.first)
        #expect(first.title == "Starting soon")
        #expect(first.duration == .milliseconds(525_000))
        #expect(first.views == 17)
        #expect(first.createdDate != nil)
        #expect(first.thumbnailURL?.absoluteString
            == "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:2zmxikig2sj7gqaezl5gntae/bafkreianktw3fogwpt5bva4uay4hcm6otqmjffm4m4z25be3r5ngg2s7oi@jpeg")
    }

    @Test func thumbnailRejectsUnexpectedCharacters() throws {
        let json = #"{"uri":"at://did:plc:a/place.stream.video/1","cid":"c","author":{"did":"did:plc:a/../x","handle":"a"},"record":{"thumb":{"ref":{"$link":"bafk"}}}}"#
        let bad = try JSONDecoder().decode(VideoView.self, from: Data(json.utf8))
        #expect(bad.thumbnailURL == nil)
        let json2 = #"{"uri":"at://did:plc:a/place.stream.video/1","cid":"c","author":{"did":"did:plc:a","handle":"a"},"record":{"thumb":{"ref":{"$link":"bafk?x=1"}}}}"#
        let bad2 = try JSONDecoder().decode(VideoView.self, from: Data(json2.utf8))
        #expect(bad2.thumbnailURL == nil)
    }

    @Test func playlistURLAndListQuery() async throws {
        let http = SocialMockURLProtocol.install(host: "videos.test") { _ in (200, Data(#"{"videos":[]}"#.utf8)) }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        _ = try await api.videos(repo: "did:plc:s", limit: 500)
        let req = try #require(Self.requests.last)
        #expect(req.url?.path == "/xrpc/place.stream.media.getVideoList")
        #expect(SocialMockURLProtocol.query(req) == ["repo": "did:plc:s", "limit": "100"])

        let url = api.videoPlaylistURL(uri: "at://did:plc:s/place.stream.video/3k")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(url.path == "/xrpc/place.stream.playback.getVideoPlaylist")
        #expect(items?.first { $0.name == "uri" }?.value == "at://did:plc:s/place.stream.video/3k")
        #expect(items?.first { $0.name == "ext" }?.value == "hls.m3u8")
    }

    @Test func findsTheViewersOwnLike() async throws {
        let http = SocialMockURLProtocol.install(host: "videos.test") { _ in
            (200, Data(#"{"subject":"at://s","count":2,"likes":[{"uri":"at://did:plc:x/place.stream.like/1","cid":"c1","author":{"did":"did:plc:x","handle":"x"},"record":{},"indexedAt":"t"},{"uri":"at://did:plc:me/place.stream.like/2","cid":"c2","author":{"did":"did:plc:me","handle":"me"},"record":{},"indexedAt":"t"}]}"#.utf8))
        }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        let result = try await api.likes(subject: "at://s", viewer: "did:plc:me")
        #expect(result.count == 2)
        #expect(result.mine == StrongRef(uri: "at://did:plc:me/place.stream.like/2", cid: "c2"))
        let anon = try await api.likes(subject: "at://s", viewer: nil)
        #expect(anon.mine == nil)
    }

    @Test func pagesLikesToFindTheViewers() async throws {
        let http = SocialMockURLProtocol.install(host: "videos.test") { req in
            SocialMockURLProtocol.query(req)["cursor"] == "p2"
                ? (200, Data(#"{"subject":"at://s","count":0,"likes":[{"uri":"at://did:plc:me/place.stream.like/9","cid":"c9","author":{"did":"did:plc:me","handle":"me"},"record":{},"indexedAt":"t"}]}"#.utf8))
                : (200, Data(#"{"subject":"at://s","count":150,"cursor":"p2","likes":[{"uri":"at://did:plc:x/place.stream.like/1","cid":"c1","author":{"did":"did:plc:x","handle":"x"},"record":{},"indexedAt":"t"}]}"#.utf8))
        }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        let result = try await api.likes(subject: "at://s", viewer: "did:plc:me")
        #expect(result.count == 150)
        #expect(result.mine?.uri == "at://did:plc:me/place.stream.like/9")
    }

    @Test func fallsBackToTheViewersRepoWhenLikesRunLong() async throws {
        let http = SocialMockURLProtocol.install(host: "videos.test") { req in
            let n = Int(SocialMockURLProtocol.query(req)["cursor"] ?? "0") ?? 0
            return (200, Data(#"{"subject":"at://s","count":5000,"cursor":"\#(n + 1)","likes":[{"uri":"at://did:plc:x/place.stream.like/\#(n)","cid":"c","author":{"did":"did:plc:x","handle":"x"},"record":{},"indexedAt":"t"}]}"#.utf8))
        }
        _ = SocialMockURLProtocol.install(host: "plc-likes.test") { _ in
            (200, Data(##"{"service":[{"id":"#atproto_pds","serviceEndpoint":"https://pds-likes.test"}]}"##.utf8))
        }
        _ = SocialMockURLProtocol.install(host: "pds-likes.test") { _ in
            (200, Data(#"{"records":[{"uri":"at://did:plc:me/place.stream.like/a","cid":"ca","value":{"subject":"at://other"}},{"uri":"at://did:plc:me/place.stream.like/b","cid":"cb","value":{"subject":"at://s"}}]}"#.utf8))
        }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http, plcDirectory: URL(string: "https://plc-likes.test")!)
        let result = try await api.likes(subject: "at://s", viewer: "did:plc:me", maxPages: 2)
        #expect(result.count == 5000)
        #expect(result.mine?.uri == "at://did:plc:me/place.stream.like/b")
        #expect(result.complete)
        #expect(Self.requests.count == 2)

        // Neither source could settle it: say so rather than "not liked".
        _ = SocialMockURLProtocol.install(host: "pds-likes.test") { req in
            let n = Int(SocialMockURLProtocol.query(req)["cursor"] ?? "0") ?? 0
            return (200, Data(#"{"cursor":"\#(n + 1)","records":[{"uri":"at://did:plc:me/place.stream.like/\#(n)","cid":"c","value":{"subject":"at://other"}}]}"#.utf8))
        }
        let unsure = try await api.likes(subject: "at://s", viewer: "did:plc:me", maxPages: 2)
        #expect(unsure.mine == nil)
        #expect(!unsure.complete)
    }

    @Test func unlikeOnlyDeletesYourOwnLikeRecords() async throws {
        let http = SocialMockURLProtocol.install(host: "videos.test") { _ in (200, Data("{}".utf8)) }
        let session = OAuthSession(nodeURL: Self.node, issuer: "https://issuer.test", clientID: "cid",
                                   tokenEndpoint: Self.node.appending(path: "oauth/token"), revocationEndpoint: nil,
                                   did: "did:plc:me", handle: "me.test", accessToken: "at", refreshToken: "rt",
                                   expiresAt: Date().addingTimeInterval(3600), dpopKey: DPoPKey().rawRepresentation, dpopNonce: "n")
        let client = try AuthenticatedClient(session: session, store: MemorySessionStore(), http: http)
        await #expect(throws: StreamplaceError.invalidResponse) {
            try await client.unlike(StrongRef(uri: "at://did:plc:other/place.stream.like/1", cid: "c"))
        }
        await #expect(throws: StreamplaceError.invalidResponse) {
            try await client.unlike(StrongRef(uri: "at://did:plc:me/app.bsky.graph.follow/1", cid: "c"))
        }
        #expect(Self.requests.isEmpty)
        try await client.unlike(StrongRef(uri: "at://did:plc:me/place.stream.like/1", cid: "c"))
        #expect(Self.requests.last?.url?.path == "/xrpc/com.atproto.repo.deleteRecord")
    }
}

@Suite("Chat moderation", .serialized)
struct ModerationTests {
    static let node = URL(string: "https://mod.test")!
    static var requests: [URLRequest] { SocialMockURLProtocol.requests("mod.test") }

    static func client(_ http: URLSession, did: String = "did:plc:me") throws -> AuthenticatedClient {
        let session = OAuthSession(nodeURL: node, issuer: "https://issuer.test", clientID: "cid",
                                   tokenEndpoint: node.appending(path: "oauth/token"), revocationEndpoint: nil,
                                   did: did, handle: "me.test", accessToken: "at", refreshToken: "rt",
                                   expiresAt: Date().addingTimeInterval(3600), dpopKey: DPoPKey().rawRepresentation, dpopNonce: "n")
        return try AuthenticatedClient(session: session, store: MemorySessionStore(), http: http)
    }

    static func body(_ req: URLRequest?) throws -> [String: Any] {
        let data = try #require(req?.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func permissionsComeFromUnexpiredGrantsForThisViewer() async throws {
        let http = SocialMockURLProtocol.install(host: "mod.test") { _ in
            (200, Data(#"""
            {"records":[
              {"uri":"at://s/p/1","cid":"c","value":{"moderator":"did:plc:me","permissions":["hide"],"createdAt":"2026-01-01T00:00:00Z"}},
              {"uri":"at://s/p/2","cid":"c","value":{"moderator":"did:plc:me","permissions":["ban"],"expirationTime":"2020-01-01T00:00:00Z"}},
              {"uri":"at://s/p/3","cid":"c","value":{"moderator":"did:plc:other","permissions":["message.pin"]}},
              {"uri":"at://s/p/4","cid":"c","value":{"garbage":true}},
              {"uri":"at://s/p/5","cid":"c","value":{"moderator":"did:plc:me","permissions":["message.pin"],"expirationTime":"next tuesday"}}
            ]}
            """#.utf8))
        }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        let perms = try await api.chatPermissions(viewer: "did:plc:me", streamer: "did:plc:s")
        #expect(perms == ChatPermissions(canHide: true))
        let req = try #require(Self.requests.last)
        #expect(SocialMockURLProtocol.query(req)["collection"] == "place.stream.moderation.permission")

        let own = try await api.chatPermissions(viewer: "did:plc:s", streamer: "did:plc:s")
        #expect(own == .owner)
    }

    @Test func permissionsFollowTheCursor() async throws {
        let http = SocialMockURLProtocol.install(host: "mod.test") { req in
            let page2 = SocialMockURLProtocol.query(req)["cursor"] == "p2"
            let body = page2
                ? #"{"records":[{"uri":"at://s/p/2","cid":"c","value":{"moderator":"did:plc:me","permissions":["ban"]}}]}"#
                : #"{"cursor":"p2","records":[{"uri":"at://s/p/1","cid":"c","value":{"moderator":"did:plc:me","permissions":["hide"]}}]}"#
            return (200, Data(body.utf8))
        }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        let perms = try await api.chatPermissions(viewer: "did:plc:me", streamer: "did:plc:s")
        #expect(perms == ChatPermissions(canBan: true, canHide: true))
        #expect(Self.requests.count == 2)
    }

    @Test func chatProfileIsReadFromThePDS() async throws {
        let plc = SocialMockURLProtocol.install(host: "plc.test") { _ in
            (200, Data(##"{"id":"did:plc:me","service":[{"id":"#atproto_pds","type":"AtprotoPersonalDataServer","serviceEndpoint":"https://pds.test"}]}"##.utf8))
        }
        func pds(_ status: Int, _ body: String) {
            _ = SocialMockURLProtocol.install(host: "pds.test") { _ in (status, Data(body.utf8)) }
        }
        pds(200, #"{"uri":"at://did:plc:me/place.stream.chat.profile/self","value":{"color":{"red":1,"green":2,"blue":3}}}"#)
        let api = StreamplaceAPI(nodeURL: Self.node, session: plc, plcDirectory: URL(string: "https://plc.test")!)
        let record = try await api.chatProfileRecord(did: "did:plc:me")
        let color = try #require(record?["color"] as? [String: Any])
        #expect(color["red"] as? Int == 1)
        #expect(SocialMockURLProtocol.requests("plc.test").last?.url?.path == "/did:plc:me")

        pds(400, #"{"error":"RecordNotFound"}"#)
        let missing = try await api.chatProfileRecord(did: "did:plc:me")
        #expect(missing == nil)

        // A cleartext PDS is refused rather than trusted to say "no record".
        _ = SocialMockURLProtocol.install(host: "plc-http.test") { _ in
            (200, Data(##"{"service":[{"id":"#atproto_pds","serviceEndpoint":"http://pds.test"}]}"##.utf8))
        }
        let cleartext = StreamplaceAPI(nodeURL: Self.node, session: plc, plcDirectory: URL(string: "https://plc-http.test")!)
        await #expect(throws: StreamplaceError.self) { _ = try await cleartext.chatProfileRecord(did: "did:plc:me") }

        // Anything other than an explicit RecordNotFound must not read as "no record".
        pds(500, #"{"message":"upstream failed"}"#)
        await #expect(throws: StreamplaceError.self) { _ = try await api.chatProfileRecord(did: "did:plc:me") }
    }

    @Test func ownersWriteRecordsAndModsCallTheNode() async throws {
        let http = SocialMockURLProtocol.install(host: "mod.test") { _ in
            (200, Data(#"{"uri":"at://did:plc:me/x/1","cid":"c"}"#.utf8))
        }
        let owner = try Self.client(http, did: "did:plc:s")
        try await owner.hide("at://did:plc:v/place.stream.chat.message/1", in: "did:plc:s")
        #expect(Self.requests.last?.url?.path == "/xrpc/com.atproto.repo.createRecord")
        let gate = try Self.body(Self.requests.last)
        #expect(gate["collection"] as? String == "place.stream.chat.gate")
        #expect((gate["record"] as? [String: Any])?["hiddenMessage"] as? String == "at://did:plc:v/place.stream.chat.message/1")

        try await owner.ban("did:plc:v", in: "did:plc:s")
        #expect(try Self.body(Self.requests.last)["collection"] as? String == "app.bsky.graph.block")

        let mod = try Self.client(http, did: "did:plc:mod")
        try await mod.hide("at://did:plc:v/place.stream.chat.message/1", in: "did:plc:s")
        #expect(Self.requests.last?.url?.path == "/xrpc/place.stream.moderation.createGate")
        let modBody = try Self.body(Self.requests.last)
        #expect(modBody["streamer"] as? String == "did:plc:s")
        #expect(modBody["messageUri"] as? String == "at://did:plc:v/place.stream.chat.message/1")

        try await mod.pin("at://did:plc:v/place.stream.chat.message/1", in: "did:plc:s")
        #expect(Self.requests.last?.url?.path == "/xrpc/place.stream.moderation.createPin")
        try await mod.ban("did:plc:v", in: "did:plc:s")
        #expect(Self.requests.last?.url?.path == "/xrpc/place.stream.moderation.createBlock")
    }

    @Test func reportSendsStrongRefSubject() async throws {
        let http = SocialMockURLProtocol.install(host: "mod.test") { _ in (200, Data("{}".utf8)) }
        let client = try Self.client(http)
        try await client.report(StrongRef(uri: "at://did:plc:v/place.stream.chat.message/1", cid: "bafy"), reason: .spam, details: "  ")
        let body = try Self.body(Self.requests.last)
        #expect(Self.requests.last?.url?.path == "/xrpc/com.atproto.moderation.createReport")
        #expect(body["reasonType"] as? String == "com.atproto.moderation.defs#reasonSpam")
        #expect(body["reason"] == nil)
        let subject = try #require(body["subject"] as? [String: Any])
        #expect(subject["$type"] as? String == "com.atproto.repo.strongRef")
        #expect(subject["cid"] as? String == "bafy")
    }

    @Test func chatColorKeepsOtherProfileFields() async throws {
        let http = SocialMockURLProtocol.install(host: "mod.test") { _ in (200, Data("{}".utf8)) }
        let client = try Self.client(http)
        let existing: [String: Any] = [
            "$type": "place.stream.chat.profile",
            "badges": ["global": ["uri": "at://x/place.stream.badge.issuance/1", "cid": "c"]],
            "color": ["red": 1, "green": 2, "blue": 3],
        ]
        try await client.setChatColor(RGB(red: 300, green: 128, blue: -5), existing: existing)
        let body = try Self.body(Self.requests.last)
        #expect(Self.requests.last?.url?.path == "/xrpc/com.atproto.repo.putRecord")
        #expect(body["rkey"] as? String == "self")
        let record = try #require(body["record"] as? [String: Any])
        #expect(record["badges"] != nil)
        let color = try #require(record["color"] as? [String: Int])
        #expect(color == ["red": 255, "green": 128, "blue": 0])
    }
}
