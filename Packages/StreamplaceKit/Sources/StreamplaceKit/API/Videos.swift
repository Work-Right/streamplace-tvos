import Foundation

/// `place.stream.video`: a recorded stream or upload.
public struct VideoRecord: Codable, Hashable, Sendable {
    public let title: String?
    public let description: String?
    public let durationMs: Int?
    public let createdAt: String?
    public let thumb: BlobRef?
    public let tags: [String]?
    public let activity: LivestreamRecord.Activity?
}

/// `place.stream.media.getVideo#videoView`.
public struct VideoView: Codable, Hashable, Sendable, Identifiable {
    public struct ViewCounts: Codable, Hashable, Sendable {
        public let count: Int?
    }

    public let uri: String
    public let cid: String
    public let author: ProfileRef
    public let record: VideoRecord
    public let likeCount: Int?
    public let viewCounts: ViewCounts?

    public var id: String { uri }
    public var title: String { record.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Untitled video" }
    public var duration: Duration? { record.durationMs.map { .milliseconds($0) } }
    public var views: Int { viewCounts?.count ?? 0 }

    /// When it was recorded, if the record's timestamp parses.
    public var createdDate: Date? { record.createdAt.flatMap(ISO8601.parse) }

    /// The thumbnail through the Bluesky image CDN (the node doesn't serve blobs directly).
    public var thumbnailURL: URL? {
        // Both parts come from someone else's record: keep them to their expected alphabets.
        guard let cid = record.thumb?.cid, !cid.isEmpty, cid.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              author.did.hasPrefix("did:"),
              author.did.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ":.-_".contains($0)) }) else { return nil }
        return URL(string: "https://cdn.bsky.app/img/feed_thumbnail/plain/\(author.did)/\(cid)@jpeg")
    }
}

public struct VideoListPage: Codable, Sendable {
    public let videos: [VideoView]
    public let cursor: String?
}

/// One like on a video (`place.stream.getLikes#likeView`), enough to find your own.
public struct LikeView: Codable, Hashable, Sendable {
    public struct Author: Codable, Hashable, Sendable { public let did: String }
    public let uri: String
    public let cid: String
    public let author: Author
}

public struct LikesPage: Codable, Sendable {
    public let count: Int
    public let cursor: String?
    public let likes: [LikeView]?
}

extension StreamplaceAPI {
    /// Recent videos on this node, newest first; pass `repo` for one streamer's.
    public func videos(repo: String? = nil, limit: Int = 24, cursor: String? = nil) async throws -> VideoListPage {
        var query = ["limit": String(min(max(limit, 1), 100))]
        if let repo { query["repo"] = repo }
        if let cursor { query["cursor"] = cursor }
        return try await xrpc("place.stream.media.getVideoList", query: query)
    }

    /// The HLS playlist for a video. Variant URLs are node-relative.
    public func videoPlaylistURL(uri: String) -> URL {
        var comps = URLComponents(url: nodeURL.appending(path: "xrpc/place.stream.playback.getVideoPlaylist"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "uri", value: uri), URLQueryItem(name: "ext", value: "hls.m3u8")]
        return comps.url!
    }

    /// The like count for a video, plus `viewer`'s own like.
    ///
    /// The endpoint has no "did I like this" parameter, so this pages through
    /// up to `maxPages` pages of likes; if that runs out first, it checks the
    /// viewer's own repo instead. `complete` is false only when neither could
    /// say for sure, and then a nil `mine` must not be read as "not liked".
    public func likes(subject: String, viewer: String?, maxPages: Int = 10) async throws -> (count: Int, mine: StrongRef?, complete: Bool) {
        var cursor: String?
        var count = 0
        for pageIndex in 0..<max(maxPages, 1) {
            var query = ["subject": subject, "limit": "100"]
            if let cursor { query["cursor"] = cursor }
            let page: LikesPage = try await xrpc("place.stream.getLikes", query: query)
            if pageIndex == 0 { count = page.count }
            guard let viewer else { return (count, nil, true) }
            if let mine = page.likes?.first(where: { $0.author.did == viewer }) {
                return (count, StrongRef(uri: mine.uri, cid: mine.cid), true)
            }
            guard let next = page.cursor, !next.isEmpty, next != cursor, !(page.likes ?? []).isEmpty else {
                return (count, nil, true)
            }
            cursor = next
        }
        guard let viewer else { return (count, nil, true) }
        let own = try await ownLike(subject: subject, viewer: viewer, maxPages: maxPages)
        return (count, own.mine, own.complete)
    }

    /// Looks for `viewer`'s like of `subject` in their own repo
    /// (`place.stream.like` records on their PDS).
    func ownLike(subject: String, viewer: String, maxPages: Int) async throws -> (mine: StrongRef?, complete: Bool) {
        struct Page: Decodable {
            struct Item: Decodable {
                struct Value: Decodable { let subject: String? }
                let uri: String
                let cid: String
                let value: Value?
            }
            let records: [Item]
            let cursor: String?
        }
        let pds = try await pdsURL(for: viewer)
        var cursor: String?
        for _ in 0..<max(maxPages, 1) {
            var comps = URLComponents(url: pds.appending(path: "xrpc/com.atproto.repo.listRecords"), resolvingAgainstBaseURL: false)!
            comps.queryItems = [
                URLQueryItem(name: "repo", value: viewer),
                URLQueryItem(name: "collection", value: "place.stream.like"),
                URLQueryItem(name: "limit", value: "100"),
            ] + (cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [])
            var req = URLRequest(url: comps.url!)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: req)
            try Self.check(response, data: data)
            let page: Page
            do { page = try JSONDecoder().decode(Page.self, from: data) } catch { throw StreamplaceError.invalidResponse }
            if let mine = page.records.first(where: { $0.value?.subject == subject }) {
                return (StrongRef(uri: mine.uri, cid: mine.cid), true)
            }
            guard let next = page.cursor, !next.isEmpty, next != cursor, !page.records.isEmpty else { return (nil, true) }
            cursor = next
        }
        return (nil, false)
    }
}

/// `place.stream.like`
struct LikeRecord: Codable, Sendable {
    var type = "place.stream.like"
    let subject: String
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case type = "$type"
        case subject, createdAt
    }
}

extension AuthenticatedClient {
    /// Likes a video (or comment) by AT-URI.
    public func like(_ subject: String) async throws -> StrongRef {
        guard AtURI(subject) != nil else { throw StreamplaceError.invalidResponse }
        return try await createRecord(collection: "place.stream.like", record: LikeRecord(subject: subject, createdAt: ISO8601.format(Date())))
    }

    /// Removes the signed-in user's like.
    public func unlike(_ like: StrongRef) async throws {
        guard let uri = AtURI(like.uri), uri.collection == "place.stream.like", uri.repo == did else {
            throw StreamplaceError.invalidResponse
        }
        try await deleteRecord(collection: "place.stream.like", rkey: uri.rkey)
    }
}
