import Foundation

/// `app.bsky.actor.defs#profileViewBasic`-shaped author info, as embedded in
/// Streamplace chat and livestream views.
public struct Author: Codable, Hashable, Sendable {
    public let did: String
    public let handle: String
    public let displayName: String?
    public let avatar: URL?
    public let pronouns: String?

    public init(did: String, handle: String, displayName: String? = nil, avatar: URL? = nil, pronouns: String? = nil) {
        self.did = did
        self.handle = handle
        self.displayName = displayName
        self.avatar = avatar
        self.pronouns = pronouns
    }

    /// The display name, or the handle when the display name is missing or blank.
    public var name: String {
        displayName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? handle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        did = try c.decode(String.self, forKey: .did)
        handle = try c.decode(String.self, forKey: .handle)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        // Ignore malformed avatar URLs rather than failing the whole message.
        avatar = (try? c.decodeIfPresent(String.self, forKey: .avatar)).flatMap { $0.flatMap(URL.init(string:)) }
        pronouns = try c.decodeIfPresent(String.self, forKey: .pronouns)
    }

    enum CodingKeys: String, CodingKey { case did, handle, displayName, avatar, pronouns }
}

public struct StrongRef: Codable, Hashable, Sendable {
    public let uri: String
    public let cid: String

    public init(uri: String, cid: String) {
        self.uri = uri
        self.cid = cid
    }
}

/// A rich-text facet: a byte range (UTF-8) plus what it means.
public struct Facet: Codable, Hashable, Sendable {
    public struct ByteSlice: Codable, Hashable, Sendable {
        public let byteStart: Int
        public let byteEnd: Int
        public init(byteStart: Int, byteEnd: Int) {
            self.byteStart = byteStart
            self.byteEnd = byteEnd
        }
    }

    public enum Feature: Codable, Hashable, Sendable {
        case mention(did: String)
        case link(uri: String)
        case tag(String)
        case unknown(type: String)

        enum CodingKeys: String, CodingKey { case type = "$type", did, uri, tag }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
            switch type {
            case "app.bsky.richtext.facet#mention": self = .mention(did: try c.decode(String.self, forKey: .did))
            case "app.bsky.richtext.facet#link": self = .link(uri: try c.decode(String.self, forKey: .uri))
            case "app.bsky.richtext.facet#tag": self = .tag(try c.decode(String.self, forKey: .tag))
            default: self = .unknown(type: type)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .mention(let did):
                try c.encode("app.bsky.richtext.facet#mention", forKey: .type)
                try c.encode(did, forKey: .did)
            case .link(let uri):
                try c.encode("app.bsky.richtext.facet#link", forKey: .type)
                try c.encode(uri, forKey: .uri)
            case .tag(let tag):
                try c.encode("app.bsky.richtext.facet#tag", forKey: .type)
                try c.encode(tag, forKey: .tag)
            case .unknown(let type):
                try c.encode(type, forKey: .type)
            }
        }
    }

    public let index: ByteSlice
    public let features: [Feature]

    public init(index: ByteSlice, features: [Feature]) {
        self.index = index
        self.features = features
    }
}

/// `place.stream.chat.message` record.
public struct ChatMessageRecord: Codable, Hashable, Sendable {
    public struct Reply: Codable, Hashable, Sendable {
        public let root: StrongRef
        public let parent: StrongRef
        public init(root: StrongRef, parent: StrongRef) {
            self.root = root
            self.parent = parent
        }
    }

    public let text: String
    public let createdAt: String
    public let streamer: String
    public let facets: [Facet]?
    public let reply: Reply?

    public init(text: String, createdAt: String, streamer: String, facets: [Facet]?, reply: Reply?) {
        self.text = text
        self.createdAt = createdAt
        self.streamer = streamer
        self.facets = facets
        self.reply = reply
    }

    enum CodingKeys: String, CodingKey { case type = "$type", text, createdAt, streamer, facets, reply }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        streamer = try c.decodeIfPresent(String.self, forKey: .streamer) ?? ""
        // Older or malformed facets shouldn't drop the message.
        facets = try? c.decodeIfPresent([Facet].self, forKey: .facets)
        reply = try? c.decodeIfPresent(Reply.self, forKey: .reply)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode("place.stream.chat.message", forKey: .type)
        try c.encode(text, forKey: .text)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(streamer, forKey: .streamer)
        if let facets, !facets.isEmpty { try c.encode(facets, forKey: .facets) }
        try c.encodeIfPresent(reply, forKey: .reply)
    }
}

public struct RGB: Codable, Hashable, Sendable {
    public let red: Int
    public let green: Int
    public let blue: Int

    public init(red: Int, green: Int, blue: Int) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

public struct ChatProfile: Codable, Hashable, Sendable {
    public let color: RGB?
    public let selfLabels: [String]?
}

public struct Badge: Codable, Hashable, Sendable {
    public let badgeType: String
    public let name: String?
    public let description: String?
    public let imageUrl: URL?

    /// The badge type's short name, e.g. `streamer` or `mod`.
    public var kind: String {
        badgeType.split(separator: "#").last.map(String.init) ?? badgeType
    }
}

/// `place.stream.chat.defs#messageView`.
public final class ChatMessage: Codable, Hashable, Sendable, Identifiable {
    public let uri: String
    public let cid: String
    public let author: Author
    public let record: ChatMessageRecord
    public let indexedAt: String
    public let chatProfile: ChatProfile?
    public let replyTo: ChatMessage?
    public let deleted: Bool?
    public let badges: [Badge]?

    public var id: String { uri }
    public var isDeleted: Bool { deleted == true }
    public var isBot: Bool { chatProfile?.selfLabels?.contains("bot") == true }

    public init(uri: String, cid: String, author: Author, record: ChatMessageRecord, indexedAt: String,
                chatProfile: ChatProfile? = nil, replyTo: ChatMessage? = nil, deleted: Bool? = nil, badges: [Badge]? = nil) {
        self.uri = uri
        self.cid = cid
        self.author = author
        self.record = record
        self.indexedAt = indexedAt
        self.chatProfile = chatProfile
        self.replyTo = replyTo
        self.deleted = deleted
        self.badges = badges
    }

    public required init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uri = try c.decode(String.self, forKey: .uri)
        cid = try c.decode(String.self, forKey: .cid)
        author = try c.decode(Author.self, forKey: .author)
        record = try c.decode(ChatMessageRecord.self, forKey: .record)
        indexedAt = try c.decodeIfPresent(String.self, forKey: .indexedAt) ?? ""
        chatProfile = try? c.decodeIfPresent(ChatProfile.self, forKey: .chatProfile)
        replyTo = try? c.decodeIfPresent(ChatMessage.self, forKey: .replyTo)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted)
        badges = try? c.decodeIfPresent([Badge].self, forKey: .badges)
    }

    enum CodingKeys: String, CodingKey { case uri, cid, author, record, indexedAt, chatProfile, replyTo, deleted, badges }

    public static func == (lhs: ChatMessage, rhs: ChatMessage) -> Bool {
        lhs.uri == rhs.uri && lhs.cid == rhs.cid && lhs.deleted == rhs.deleted
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(uri)
        hasher.combine(cid)
    }

    public var strongRef: StrongRef { StrongRef(uri: uri, cid: cid) }

    /// Sort key: when the node indexed the message, falling back to when it was created.
    public var sortDate: Date {
        ISO8601.parse(indexedAt) ?? ISO8601.parse(record.createdAt) ?? .distantPast
    }
}

public struct PinnedMessage: Codable, Hashable, Sendable {
    public let uri: String
    public let message: ChatMessage?
}

public struct ViewerCount: Codable, Hashable, Sendable {
    public let count: Int
    public let presence: Int?
    public let total: Int?
}

/// `place.stream.livestream#livestreamView` with a fully decorated author,
/// as it arrives over the WebSocket.
public struct LivestreamDetail: Codable, Hashable, Sendable {
    public let uri: String
    public let cid: String
    public let author: Author
    public let record: LivestreamRecord
}

/// Everything the chat WebSocket can deliver that the apps care about.
public enum ChatEvent: Sendable, Equatable {
    case streamerProfile(Author)
    case livestream(LivestreamDetail)
    case viewerCount(ViewerCount)
    case message(ChatMessage)
    case pinned(PinnedMessage)
    case unpinned
    case block(blockedDID: String)
    case hidden(messageURI: String)
    case error(code: String, message: String)
    case renditions([String])
    /// A new media segment. `hasBFrames` means WebRTC can't carry it (use HLS).
    case segment(hasBFrames: Bool)
    /// The streamer is sending viewers elsewhere when the countdown ends.
    case teleport(Teleport)
    /// A teleport was deleted, denied or expired. `cid` names the version, when known.
    case teleportCanceled(uri: String, cid: String?)
    /// Viewers arrived here from another stream's teleport.
    case teleportArrival(TeleportArrival)

    /// Decodes one WebSocket text frame, or returns nil for types we don't use.
    public static func decode(_ data: Data) throws -> ChatEvent? {
        let probe = try JSONDecoder().decode(TypeProbe.self, from: data)
        let d = JSONDecoder()
        switch probe.type {
        case "app.bsky.actor.defs#profileViewBasic":
            return .streamerProfile(try d.decode(Author.self, from: data))
        case "place.stream.livestream#livestreamView":
            return .livestream(try d.decode(LivestreamDetail.self, from: data))
        case "place.stream.livestream#viewerCount":
            return .viewerCount(try d.decode(ViewerCount.self, from: data))
        case "place.stream.chat.defs#messageView":
            return .message(try d.decode(ChatMessage.self, from: data))
        case "place.stream.chat.defs#pinnedRecordView":
            return .pinned(try d.decode(PinnedMessage.self, from: data))
        case "place.stream.chat.pinnedRecord":
            return (try? d.decode(Deletable.self, from: data))?.deleted == true ? .unpinned : nil
        case "place.stream.defs#blockView":
            let block = try d.decode(BlockView.self, from: data)
            return .block(blockedDID: block.record.subject)
        case "place.stream.chat.gate":
            let gate = try d.decode(Gate.self, from: data)
            return gate.hiddenMessage.map { .hidden(messageURI: $0) }
        case "place.stream.error":
            let e = try d.decode(ErrorFrame.self, from: data)
            return .error(code: e.code ?? "error", message: e.message ?? "Something went wrong")
        case "place.stream.defs#renditions":
            let r = try d.decode(Renditions.self, from: data)
            return .renditions(r.renditions.map(\.name))
        case "place.stream.segment":
            // A segment we can't read says nothing either way: ignore it and keep
            // the last known value rather than declaring the stream WebRTC-safe.
            // (`video` is optional in the lexicon: an audio-only segment has no B-frames.)
            guard let seg = try? d.decode(Segment.self, from: data) else { return nil }
            return .segment(hasBFrames: seg.video?.contains { $0.bframes == true } ?? false)
        case "place.stream.live.teleport":
            return try decodeTeleport(data)
        case "place.stream.livestream#teleportCanceled":
            let c = try d.decode(TeleportCanceled.self, from: data)
            return .teleportCanceled(uri: c.teleportUri, cid: c.cid)
        case "place.stream.livestream#teleportArrival":
            return .teleportArrival(try d.decode(TeleportArrival.self, from: data))
        default:
            return nil
        }
    }

    private struct TypeProbe: Decodable {
        let type: String?
        enum CodingKeys: String, CodingKey { case type = "$type" }
    }
    private struct Deletable: Decodable { let deleted: Bool? }
    private struct BlockView: Decodable {
        struct Record: Decodable { let subject: String }
        let record: Record
    }
    private struct Gate: Decodable { let hiddenMessage: String? }
    private struct TeleportCanceled: Decodable { let teleportUri: String; let cid: String? }
    private struct ErrorFrame: Decodable { let code: String?; let message: String? }
    private struct Segment: Decodable {
        struct Video: Decodable { let bframes: Bool? }
        let video: [Video]?
    }
    private struct Renditions: Decodable {
        struct R: Decodable { let name: String }
        let renditions: [R]
    }
}

enum ISO8601 {
    nonisolated(unsafe) private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    // Formatters are only touched under `lock`.
    private static let lock = NSLock()

    /// Parses RFC 3339 timestamps, including nanosecond fractions, which
    /// ISO8601DateFormatter rejects, so the fraction is trimmed to milliseconds.
    static func parse(_ s: String) -> Date? {
        lock.withLock {
            if let d = plain.date(from: s) ?? withFraction.date(from: s) { return d }
            guard let dot = s.firstIndex(of: ".") else { return nil }
            let afterDot = s[s.index(after: dot)...]
            let digits = afterDot.prefix { $0.isNumber }
            let rest = afterDot.dropFirst(digits.count)
            let trimmed = String(s[..<dot]) + "." + String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0) + rest
            return withFraction.date(from: trimmed)
        }
    }

    static func format(_ date: Date) -> String {
        lock.withLock { withFraction.string(from: date) }
    }
}

extension Facet {
    /// The `String` range this facet covers, or nil if its UTF-8 byte offsets
    /// are out of bounds or don't land on Character boundaries. Facets come
    /// from other users' records, so they must never be trusted to be valid.
    public func range(in text: String) -> Range<String.Index>? {
        let s = index.byteStart, e = index.byteEnd
        let utf8 = text.utf8
        guard s >= 0, e > s, e <= utf8.count else { return nil }
        let lowerUTF8 = utf8.index(utf8.startIndex, offsetBy: s)
        let upperUTF8 = utf8.index(utf8.startIndex, offsetBy: e)
        guard let lower = lowerUTF8.samePosition(in: text),
              let upper = upperUTF8.samePosition(in: text) else { return nil }
        return lower..<upper
    }
}

extension Facet.Feature {
    /// A link that is safe to open: http(s) only, and only when the visible
    /// text is itself a URL whose host exactly matches the target's host
    /// (ignoring case and a leading `www.`), so "bank.com" can't point elsewhere.
    public func safeLinkURL(visibleText: String) -> URL? {
        guard case .link(let uri) = self, let url = URL(string: uri),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let target = url.host()?.lowercased(), !target.isEmpty,
              let shown = Self.displayedHost(visibleText) else { return nil }
        func bare(_ h: String) -> String { h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        return bare(shown) == bare(target) ? url : nil
    }

    /// The host a reader would see in link text, or nil if the text isn't a
    /// single URL-like token.
    static func displayedHost(_ text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !t.isEmpty, !t.contains(where: \.isWhitespace) else { return nil }
        for prefix in ["https://", "http://"] where t.hasPrefix(prefix) {
            t.removeFirst(prefix.count)
        }
        let host = t.prefix { !"/?#:".contains($0) }
        guard !host.isEmpty, host.contains("."), !host.contains("@") else { return nil }
        return String(host)
    }
}
