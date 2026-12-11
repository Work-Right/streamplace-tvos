import Foundation

/// A Bluesky profile with the details shown on a streamer's page.
public struct ProfileDetail: Codable, Hashable, Sendable {
    public let did: String
    public let handle: String
    public let displayName: String?
    public let avatar: URL?
    public let banner: URL?
    public let description: String?
    public let followersCount: Int?

    public var name: String { displayName?.nilIfEmpty ?? handle }
    public var ref: ProfileRef { ProfileRef(did: did, handle: handle) }
}

/// Why the node recommends a streamer (`place.stream.live.getRecommendations`).
public struct Recommendation: Codable, Hashable, Sendable {
    public let did: String
    public let source: String?
}

extension StreamplaceAPI {
    // MARK: Search

    /// Accounts on this node whose handle starts with `query` (a leading `@` is ignored).
    /// Returns DIDs and handles only; look up avatars with `profiles(dids:)`.
    public func searchActors(_ query: String, limit: Int = 20) async throws -> [ProfileRef] {
        var q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.hasPrefix("@") { q.removeFirst() }
        guard !q.isEmpty else { return [] }
        struct Response: Decodable { let actors: [ProfileRef] }
        let r: Response = try await xrpc("place.stream.live.searchActorsTypeahead", query: [
            "q": q,
            "limit": String(min(max(limit, 1), 100)),
        ])
        return r.actors
    }

    // MARK: Profiles

    /// One full profile (banner, bio) from the public Bluesky AppView.
    public func profile(_ actor: String) async throws -> ProfileDetail {
        var comps = URLComponents(url: appView.appending(path: "xrpc/app.bsky.actor.getProfile"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "actor", value: actor)]
        return try await get(comps.url!)
    }

    /// The streamer's latest livestream record, live or ended, or nil if they have never streamed here.
    public func latestLivestream(_ did: String) async throws -> LivestreamView? {
        do {
            return try await get(nodeURL.appending(path: "api/livestream/\(did)"))
        } catch StreamplaceError.http(status: 404, _, _) {
            return nil
        }
    }

    /// Streamers the node suggests to viewers of `did` (shown when they're offline).
    public func recommendations(for did: String) async throws -> [Recommendation] {
        struct Response: Decodable { let recommendations: [Recommendation] }
        let r: Response = try await xrpc("place.stream.live.getRecommendations", query: ["userDID": did])
        return r.recommendations
    }

    // MARK: Follows

    /// The viewer's follow record for `subject`, or nil if they don't follow them.
    public func followRecord(viewer: String, subject: String) async throws -> StrongRef? {
        struct Response: Decodable { let follow: StrongRef? }
        let r: Response = try await xrpc("place.stream.graph.getFollowingUser", query: [
            "userDID": viewer,
            "subjectDID": subject,
        ])
        return r.follow
    }
}

/// `app.bsky.graph.follow`
struct FollowRecord: Codable, Sendable {
    var type = "app.bsky.graph.follow"
    let subject: String
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case type = "$type"
        case subject, createdAt
    }
}

extension AuthenticatedClient {
    /// Follows `did` from the signed-in account.
    public func follow(_ did: String) async throws -> StrongRef {
        try await createRecord(collection: "app.bsky.graph.follow",
                               record: FollowRecord(subject: did, createdAt: ISO8601.format(Date())))
    }

    /// Removes a follow created by `follow(_:)` or found with `followRecord(viewer:subject:)`.
    public func unfollow(_ follow: StrongRef) async throws {
        guard let rkey = AtURI(follow.uri)?.rkey, AtURI(follow.uri)?.collection == "app.bsky.graph.follow" else {
            throw StreamplaceError.invalidResponse
        }
        try await deleteRecord(collection: "app.bsky.graph.follow", rkey: rkey)
    }
}

/// The parts of an `at://did/collection/rkey` URI.
public struct AtURI: Hashable, Sendable {
    public let repo: String
    public let collection: String
    public let rkey: String

    public init?(_ string: String) {
        guard string.hasPrefix("at://") else { return nil }
        let parts = string.dropFirst(5).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        repo = String(parts[0])
        collection = String(parts[1])
        rkey = String(parts[2])
    }
}
