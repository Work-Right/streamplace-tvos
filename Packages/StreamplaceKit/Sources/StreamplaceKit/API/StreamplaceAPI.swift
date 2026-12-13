import Foundation

public enum StreamplaceError: Error, LocalizedError, Equatable {
    case http(status: Int, code: String?, message: String?)
    case invalidResponse
    case invalidNodeURL(String)
    case notLive

    public var errorDescription: String? {
        switch self {
        case .http(let status, let code, let message):
            if let message, !message.isEmpty { return message }
            if let code { return "\(code) (HTTP \(status))" }
            return "The server returned HTTP \(status)."
        case .invalidResponse: return "The server sent a response we couldn't read."
        case .invalidNodeURL(let s): return "“\(s)” isn't a valid Streamplace server address."
        case .notLive: return "This stream isn't live right now."
        }
    }
}

/// Anonymous, read-only access to a Streamplace node: discovery, playback
/// URLs, thumbnails, and public profile lookups.
public struct StreamplaceAPI: Sendable {
    public let nodeURL: URL
    let session: URLSession
    let appView: URL
    /// Where `did:plc` documents are resolved (to find a user's PDS).
    let plcDirectory: URL

    public static let defaultNodeURL = URL(string: "https://stream.place")!

    public init(nodeURL: URL, session: URLSession = .shared, appView: URL = URL(string: "https://public.api.bsky.app")!,
                plcDirectory: URL = URL(string: "https://plc.directory")!) {
        self.nodeURL = nodeURL
        self.session = session
        self.appView = appView
        self.plcDirectory = plcDirectory
    }

    /// Normalises user input like `stream.place` or `http://192.168.1.5:38080/`.
    public static func normalizeNodeURL(_ input: String) throws -> URL {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host, !host.isEmpty,
              url.path.isEmpty || url.path == "/",
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil else {
            throw StreamplaceError.invalidNodeURL(input)
        }
        return url
    }

    // MARK: Discovery

    public enum LiveSort: String, Sendable {
        case ranked
        case latest
    }

    /// Streams currently live on this node.
    public func liveUsers(limit: Int = 50, sort: LiveSort = .ranked) async throws -> [LivestreamView] {
        let response: LiveUsersResponse = try await xrpc("place.stream.live.getLiveUsers", query: [
            "limit": String(min(max(limit, 1), 100)),
            "sort": sort.rawValue,
        ])
        return response.streams
    }

    /// Public Bluesky profiles (avatars, display names), batched in groups of 25.
    public func profiles(dids: [String]) async throws -> [String: Author] {
        var result: [String: Author] = [:]
        let unique = Array(Set(dids)).sorted()
        for start in stride(from: 0, to: unique.count, by: 25) {
            let batch = unique[start..<min(start + 25, unique.count)]
            var comps = URLComponents(url: appView.appending(path: "xrpc/app.bsky.actor.getProfiles"), resolvingAgainstBaseURL: false)!
            comps.queryItems = batch.map { URLQueryItem(name: "actors", value: $0) }
            let resp: ProfilesResponse = try await get(comps.url!)
            for p in resp.profiles { result[p.did] = p }
        }
        return result
    }

    /// Resolves a handle to a DID through the public AppView.
    public func resolveHandle(_ handle: String) async throws -> String {
        var comps = URLComponents(url: appView.appending(path: "xrpc/com.atproto.identity.resolveHandle"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "handle", value: handle)]
        struct R: Decodable { let did: String }
        let r: R = try await get(comps.url!)
        return r.did
    }

    // MARK: Playback

    /// The HLS master playlist for a streamer (DID or handle). The playlist's
    /// variant and segment URLs are relative, so AVPlayer resolves them
    /// against this node.
    public func hlsURL(streamer: String) -> URL {
        var comps = URLComponents(url: nodeURL.appending(path: "xrpc/place.stream.playback.getLivePlaylist"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "streamer", value: streamer)]
        return comps.url!
    }

    /// A recent JPEG thumbnail of the stream. The `ts` query parameter
    /// changes every two minutes, so caches refresh without hammering the node.
    public func thumbnailURL(streamer: String, now: Date = Date()) -> URL {
        var comps = URLComponents(url: nodeURL.appending(path: "api/playback/\(streamer)/stream.jpg"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "ts", value: String(Int(now.timeIntervalSince1970 / 120)))]
        return comps.url!
    }

    /// The chat/event WebSocket for a streamer.
    /// - Parameter resumeTeleport: the teleport (URI and CID) this viewer was
    ///   counting down to when the socket dropped. The node then includes it in
    ///   the snapshot even if its start time has just passed.
    public func websocketURL(streamer: String, resumeTeleport: StrongRef? = nil) -> URL {
        var comps = URLComponents(url: nodeURL.appending(path: "api/websocket/\(streamer)"), resolvingAgainstBaseURL: false)!
        comps.scheme = nodeURL.scheme == "http" ? "ws" : "wss"
        if let resumeTeleport {
            comps.queryItems = [URLQueryItem(name: "teleportUri", value: resumeTeleport.uri),
                                URLQueryItem(name: "teleportCid", value: resumeTeleport.cid)]
        }
        return comps.url!
    }

    /// Web link to the stream, for sharing or QR codes.
    public func webURL(streamer: String) -> URL {
        nodeURL.appending(path: streamer)
    }

    // MARK: Transport

    func xrpc<T: Decodable>(_ method: String, query: [String: String]) async throws -> T {
        var comps = URLComponents(url: nodeURL.appending(path: "xrpc/\(method)"), resolvingAgainstBaseURL: false)!
        comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return try await get(comps.url!)
    }

    func get<T: Decodable>(_ url: URL) async throws -> T {
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15
        let (data, response) = try await session.data(for: req)
        try Self.check(response, data: data)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw StreamplaceError.invalidResponse
        }
    }

    static func check(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw StreamplaceError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            struct XRPCError: Decodable { let error: String?; let message: String? }
            let e = try? JSONDecoder().decode(XRPCError.self, from: data)
            if e?.error == "StreamNotLive" { throw StreamplaceError.notLive }
            throw StreamplaceError.http(status: http.statusCode, code: e?.error, message: e?.message)
        }
    }

    private struct ProfilesResponse: Decodable { let profiles: [Author] }
}
