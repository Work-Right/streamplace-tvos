import Foundation

/// What a viewer may do in a streamer's chat.
public struct ChatPermissions: Equatable, Sendable {
    public var isOwner = false
    public var canBan = false
    public var canHide = false
    public var canPin = false

    public init(isOwner: Bool = false, canBan: Bool = false, canHide: Bool = false, canPin: Bool = false) {
        self.isOwner = isOwner
        self.canBan = canBan
        self.canHide = canHide
        self.canPin = canPin
    }

    public static let owner = ChatPermissions(isOwner: true, canBan: true, canHide: true, canPin: true)
    public var canModerate: Bool { canBan || canHide || canPin }
}

/// `place.stream.moderation.permission`, a streamer's grant to a moderator.
public struct ModerationPermission: Codable, Hashable, Sendable {
    public let moderator: String
    public let permissions: [String]
    public let expirationTime: String?

    /// Whether the grant has passed its expiry (grants without one never expire).
    public func isExpired(now: Date = Date()) -> Bool {
        guard let expirationTime else { return false }
        // Fail closed: an expiry we can't read doesn't grant anything.
        guard let date = ISO8601.parse(expirationTime) else { return true }
        return date <= now
    }
}

/// Why a message is being reported (`com.atproto.moderation.defs#reason…`).
public enum ReportReason: String, CaseIterable, Sendable, Identifiable {
    case spam = "com.atproto.moderation.defs#reasonSpam"
    case rude = "com.atproto.moderation.defs#reasonRude"
    case sexual = "com.atproto.moderation.defs#reasonSexual"
    case violation = "com.atproto.moderation.defs#reasonViolation"
    case misleading = "com.atproto.moderation.defs#reasonMisleading"
    case other = "com.atproto.moderation.defs#reasonOther"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .spam: "Spam"
        case .rude: "Harassment or rudeness"
        case .sexual: "Unwanted sexual content"
        case .violation: "Breaks the rules"
        case .misleading: "Misleading"
        case .other: "Something else"
        }
    }
}

extension StreamplaceAPI {
    /// Moderator grants in a streamer's repo, read through the node.
    public func moderationPermissions(streamer: String) async throws -> [ModerationPermission] {
        struct Response: Decodable {
            struct Item: Decodable { let value: ModerationPermission? }
            let records: [Item]
            let cursor: String?

            init(from decoder: Decoder) throws {
                // Skip records that don't decode instead of failing the whole list.
                let c = try decoder.container(keyedBy: CodingKeys.self)
                var items = try c.nestedUnkeyedContainer(forKey: .records)
                var out: [Item] = []
                while !items.isAtEnd {
                    if let item = try? items.decode(Item.self) { out.append(item) } else { _ = try? items.decode(Skip.self) }
                }
                records = out
                cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
            }
            enum CodingKeys: String, CodingKey { case records, cursor }
            struct Skip: Decodable {}
        }
        var all: [ModerationPermission] = []
        var cursor: String?
        // A few pages is plenty; a streamer with more grants than that is not a real case.
        for _ in 0..<5 {
            var query = ["repo": streamer, "collection": "place.stream.moderation.permission", "limit": "100"]
            if let cursor { query["cursor"] = cursor }
            let r: Response = try await xrpc("com.atproto.repo.listRecords", query: query)
            all += r.records.compactMap(\.value)
            guard let next = r.cursor, !next.isEmpty, next != cursor else { break }
            cursor = next
        }
        return all
    }

    /// What `viewer` may do in `streamer`'s chat.
    public func chatPermissions(viewer: String, streamer: String) async throws -> ChatPermissions {
        if viewer == streamer { return .owner }
        let grants = try await moderationPermissions(streamer: streamer).filter { $0.moderator == viewer && !$0.isExpired() }
        let all = Set(grants.flatMap(\.permissions))
        return ChatPermissions(canBan: all.contains("ban"), canHide: all.contains("hide"), canPin: all.contains("message.pin"))
    }

    /// A user's raw `place.stream.chat.profile/self` record, or nil if they have none.
    ///
    /// Read from the user's own PDS: the node's proxy turns a missing record
    /// into an opaque 500, and "missing" must be certain before a fresh
    /// record is written over it. Returns nil only on `RecordNotFound`.
    public func chatProfileRecord(did: String) async throws -> [String: Any]? {
        guard let obj = try await record(did: did, collection: "place.stream.chat.profile", rkey: "self") else { return nil }
        guard let value = obj["value"] as? [String: Any] else { throw StreamplaceError.invalidResponse }
        return value
    }

    /// Where a record is in someone's repo, or nil if it isn't there.
    public func recordRef(did: String, collection: String, rkey: String) async throws -> StrongRef? {
        guard let obj = try await record(did: did, collection: collection, rkey: rkey) else { return nil }
        guard let uri = obj["uri"] as? String, let cid = obj["cid"] as? String else { throw StreamplaceError.invalidResponse }
        return StrongRef(uri: uri, cid: cid)
    }

    private func record(did: String, collection: String, rkey: String) async throws -> [String: Any]? {
        let pds = try await pdsURL(for: did)
        var comps = URLComponents(url: pds.appending(path: "xrpc/com.atproto.repo.getRecord"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "repo", value: did),
            URLQueryItem(name: "collection", value: collection),
            URLQueryItem(name: "rkey", value: rkey),
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode == 400 {
            struct E: Decodable { let error: String? }
            if (try? JSONDecoder().decode(E.self, from: data))?.error == "RecordNotFound" { return nil }
        }
        try Self.check(response, data: data)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw StreamplaceError.invalidResponse }
        return obj
    }

    /// The PDS hosting a DID's repo, from its DID document (`did:plc` via the
    /// PLC directory, `did:web` via `/.well-known/did.json`).
    public func pdsURL(for did: String) async throws -> URL {
        let docURL: URL
        if did.hasPrefix("did:plc:"), did.dropFirst(8).allSatisfy({ $0.isLetter || $0.isNumber }) {
            docURL = plcDirectory.appending(path: did)
        } else if did.hasPrefix("did:web:"), let host = String(did.dropFirst(8)).removingPercentEncoding,
                  !host.contains("/"), let url = URL(string: "https://\(host)/.well-known/did.json") {
            docURL = url
        } else {
            throw StreamplaceError.invalidResponse
        }
        var req = URLRequest(url: docURL)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: req)
        try Self.check(response, data: data)
        struct Doc: Decodable {
            struct Service: Decodable { let id: String; let type: String?; let serviceEndpoint: String }
            let service: [Service]?
        }
        guard let doc = try? JSONDecoder().decode(Doc.self, from: data),
              let service = doc.service?.first(where: { $0.id == "#atproto_pds" || $0.id.hasSuffix("#atproto_pds") }),
              let url = URL(string: service.serviceEndpoint),
              // TLS only: a spoofed "RecordNotFound" would make the app write a fresh chat profile over the real one.
              url.scheme == "https", url.host != nil else {
            throw StreamplaceError.invalidResponse
        }
        return url
    }
}

// MARK: - Signed-in actions

/// A JSON value for request bodies whose shape is only known at runtime.
struct AnyEncodable: Encodable, @unchecked Sendable {
    let value: Any

    func encode(to encoder: Encoder) throws {
        let data = try JSONSerialization.data(withJSONObject: value)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        try decoded.encode(to: encoder)
    }
}

/// A minimal JSON tree, used to pass dictionaries through `Encodable` APIs.
enum JSONValue: Codable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n.rounded() == n, abs(n) < 1e15 { try c.encode(Int(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

extension AuthenticatedClient {
    /// Calls an XRPC procedure on the node with a JSON body.
    public func procedure<Body: Encodable & Sendable>(_ nsid: String, body: Body) async throws -> Data {
        try await send(method: "POST", xrpc: nsid, body: try JSONEncoder().encode(body))
    }

    /// `com.atproto.repo.putRecord` for the signed-in user.
    func putRecord(collection: String, rkey: String, record: [String: Any]) async throws {
        struct Body: Encodable, Sendable {
            let repo: String
            let collection: String
            let rkey: String
            let record: AnyEncodable
        }
        _ = try await procedure("com.atproto.repo.putRecord", body: Body(repo: did, collection: collection, rkey: rkey, record: AnyEncodable(value: record)))
    }

    /// Reports a chat message to the node's moderators.
    public func report(_ message: StrongRef, reason: ReportReason, details: String?) async throws {
        struct Subject: Encodable, Sendable {
            let type = "com.atproto.repo.strongRef"
            let uri: String
            let cid: String
            enum CodingKeys: String, CodingKey { case type = "$type", uri, cid }
        }
        struct Body: Encodable, Sendable {
            let reasonType: String
            let reason: String?
            let subject: Subject
        }
        let trimmed = details?.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await procedure("com.atproto.moderation.createReport",
                                body: Body(reasonType: reason.rawValue, reason: trimmed?.isEmpty == false ? trimmed : nil,
                                           subject: Subject(uri: message.uri, cid: message.cid)))
    }

    /// Blocks a user from the signed-in account (an `app.bsky.graph.block`).
    /// In your own chat this also bans them.
    @discardableResult
    public func block(_ subject: String) async throws -> StrongRef {
        try await createRecord(collection: "app.bsky.graph.block", record: BlockRecord(subject: subject, createdAt: ISO8601.format(Date())))
    }

    /// Bans `subject` from `streamer`'s chat: a block record if you're the
    /// streamer, otherwise the node's delegated-moderator procedure.
    public func ban(_ subject: String, in streamer: String) async throws {
        if streamer == did {
            try await block(subject)
        } else {
            struct Body: Encodable, Sendable { let streamer: String; let subject: String }
            _ = try await procedure("place.stream.moderation.createBlock", body: Body(streamer: streamer, subject: subject))
        }
    }

    /// Hides one message in `streamer`'s chat.
    public func hide(_ messageURI: String, in streamer: String) async throws {
        if streamer == did {
            _ = try await createRecord(collection: "place.stream.chat.gate", record: GateRecord(hiddenMessage: messageURI))
        } else {
            struct Body: Encodable, Sendable { let streamer: String; let messageUri: String }
            _ = try await procedure("place.stream.moderation.createGate", body: Body(streamer: streamer, messageUri: messageURI))
        }
    }

    /// Pins one message at the top of `streamer`'s chat.
    public func pin(_ messageURI: String, in streamer: String) async throws {
        if streamer == did {
            _ = try await createRecord(collection: "place.stream.chat.pinnedRecord",
                                       record: PinRecord(pinnedMessage: messageURI, pinnedBy: did, createdAt: ISO8601.format(Date())))
        } else {
            struct Body: Encodable, Sendable { let streamer: String; let messageUri: String }
            _ = try await procedure("place.stream.moderation.createPin", body: Body(streamer: streamer, messageUri: messageURI))
        }
    }

    /// Sets the signed-in user's chat name colour, keeping the rest of their
    /// chat profile (badges, labels) as it was. Pass the current record from
    /// `StreamplaceAPI.chatProfileRecord(did:)`.
    public func setChatColor(_ color: RGB, existing: [String: Any]?) async throws {
        var record = existing ?? [:]
        record["$type"] = "place.stream.chat.profile"
        func clamp(_ v: Int) -> Int { min(max(v, 0), 255) }
        record["color"] = ["red": clamp(color.red), "green": clamp(color.green), "blue": clamp(color.blue)]
        try await putRecord(collection: "place.stream.chat.profile", rkey: "self", record: record)
    }
}

struct BlockRecord: Codable, Sendable {
    var type = "app.bsky.graph.block"
    let subject: String
    let createdAt: String
    enum CodingKeys: String, CodingKey { case type = "$type", subject, createdAt }
}

struct GateRecord: Codable, Sendable {
    var type = "place.stream.chat.gate"
    let hiddenMessage: String
    enum CodingKeys: String, CodingKey { case type = "$type", hiddenMessage }
}

struct PinRecord: Codable, Sendable {
    var type = "place.stream.chat.pinnedRecord"
    let pinnedMessage: String
    let pinnedBy: String
    let createdAt: String
    enum CodingKeys: String, CodingKey { case type = "$type", pinnedMessage, pinnedBy, createdAt }
}

extension RGB {
    /// The chat name colours upstream offers and picks from for new accounts
    /// (`js/components/src/streamplace-store/user.tsx`).
    public static let chatPalette: [RGB] = [
        RGB(red: 244, green: 67, blue: 54), RGB(red: 233, green: 30, blue: 99), RGB(red: 156, green: 39, blue: 176),
        RGB(red: 103, green: 58, blue: 183), RGB(red: 63, green: 81, blue: 181), RGB(red: 33, green: 150, blue: 243),
        RGB(red: 3, green: 169, blue: 244), RGB(red: 0, green: 188, blue: 212), RGB(red: 0, green: 150, blue: 136),
        RGB(red: 76, green: 175, blue: 80), RGB(red: 139, green: 195, blue: 74), RGB(red: 205, green: 220, blue: 57),
        RGB(red: 255, green: 235, blue: 59), RGB(red: 255, green: 193, blue: 7), RGB(red: 255, green: 152, blue: 0),
        RGB(red: 255, green: 87, blue: 34), RGB(red: 121, green: 85, blue: 72), RGB(red: 158, green: 158, blue: 158),
        RGB(red: 96, green: 125, blue: 139),
    ]

    /// Reads `{red, green, blue}` from a raw chat profile record.
    public init?(record: [String: Any]?) {
        guard let c = record?["color"] as? [String: Any],
              let r = (c["red"] as? NSNumber)?.intValue, let g = (c["green"] as? NSNumber)?.intValue,
              let b = (c["blue"] as? NSNumber)?.intValue else { return nil }
        self.init(red: r, green: g, blue: b)
    }
}
