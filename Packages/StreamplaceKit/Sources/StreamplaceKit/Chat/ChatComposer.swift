import Foundation

/// Builds and sends `place.stream.chat.message` records.
public struct ChatComposer: Sendable {
    public static let maxGraphemes = 300
    public static let maxBytes = 3000

    public enum ValidationError: Error, LocalizedError, Equatable {
        case empty
        case tooLong

        public var errorDescription: String? {
            switch self {
            case .empty: "Type a message first."
            case .tooLong: "Messages can be up to \(ChatComposer.maxGraphemes) characters."
            }
        }
    }

    public init() {}

    public static func validate(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ValidationError.empty }
        guard trimmed.count <= maxGraphemes, trimmed.utf8.count <= maxBytes else { throw ValidationError.tooLong }
        return trimmed
    }

    /// A candidate facet before mentions are resolved to DIDs.
    public struct Candidate: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case mention(handle: String)
            case link(String)
        }
        public let kind: Kind
        public let byteStart: Int
        public let byteEnd: Int
    }

    /// Finds `@handle.domain` mentions and http(s) links, with UTF-8 byte
    /// offsets as atproto facets require.
    public static func detect(in text: String) -> [Candidate] {
        var out: [Candidate] = []
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)

        func byteRange(_ r: NSRange) -> (Int, Int)? {
            guard let range = Range(r, in: text) else { return nil }
            let start = text.utf8.distance(from: text.utf8.startIndex, to: range.lowerBound.samePosition(in: text.utf8) ?? text.utf8.startIndex)
            let end = text.utf8.distance(from: text.utf8.startIndex, to: range.upperBound.samePosition(in: text.utf8) ?? text.utf8.endIndex)
            return (start, end)
        }

        // Mentions: @ at start or after whitespace/punctuation, handle is a domain.
        let mention = try! NSRegularExpression(pattern: #"(?:^|[\s(])(@([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)"#)
        for m in mention.matches(in: text, range: full) {
            let r = m.range(at: 1)
            guard let (s, e) = byteRange(r) else { continue }
            let handle = String(ns.substring(with: r).dropFirst()).lowercased()
            out.append(Candidate(kind: .mention(handle: handle), byteStart: s, byteEnd: e))
        }

        // Links: explicit http(s) URLs, trimming trailing punctuation.
        let link = try! NSRegularExpression(pattern: #"https?://[^\s<>"']+"#)
        for m in link.matches(in: text, range: full) {
            var r = m.range
            var s = ns.substring(with: r)
            let pairs: [Character: Character] = [")": "(", "]": "[", "}": "{"]
            while let last = s.last, ".,;:!?)]}".contains(last) {
                // Keep a closing bracket that balances one inside the URL,
                // e.g. https://en.wikipedia.org/wiki/Swift_(programming_language)
                if let open = pairs[last], s.filter({ $0 == last }).count <= s.filter({ $0 == open }).count { break }
                s.removeLast()
                r.length -= 1
            }
            guard URL(string: s) != nil, let (bs, be) = byteRange(r) else { continue }
            out.append(Candidate(kind: .link(s), byteStart: bs, byteEnd: be))
        }
        return out.sorted { $0.byteStart < $1.byteStart }
    }

    /// Builds the record, resolving mention handles to DIDs. Mentions that
    /// don't resolve stay as plain text.
    public static func makeRecord(
        text raw: String,
        streamerDID: String,
        replyTo: ChatMessage?,
        now: Date = Date(),
        resolveHandle: @Sendable (String) async -> String?
    ) async throws -> ChatMessageRecord {
        let text = try validate(raw)
        var facets: [Facet] = []
        for c in detect(in: text) {
            let index = Facet.ByteSlice(byteStart: c.byteStart, byteEnd: c.byteEnd)
            switch c.kind {
            case .link(let uri):
                facets.append(Facet(index: index, features: [.link(uri: uri)]))
            case .mention(let handle):
                if let did = await resolveHandle(handle) {
                    facets.append(Facet(index: index, features: [.mention(did: did)]))
                }
            }
        }
        // Like the official app, a reply uses the replied-to message as both root and parent.
        let reply = replyTo.map { ChatMessageRecord.Reply(root: $0.strongRef, parent: $0.strongRef) }
        return ChatMessageRecord(text: text, createdAt: ISO8601.format(now), streamer: streamerDID, facets: facets.isEmpty ? nil : facets, reply: reply)
    }

    /// Sends a message and returns an optimistic view to show right away.
    public static func send(
        text: String,
        streamerDID: String,
        replyTo: ChatMessage?,
        as author: Author,
        client: AuthenticatedClient,
        api: StreamplaceAPI
    ) async throws -> ChatMessage {
        let record = try await makeRecord(text: text, streamerDID: streamerDID, replyTo: replyTo) { handle in
            try? await api.resolveHandle(handle)
        }
        let ref = try await client.createRecord(collection: "place.stream.chat.message", record: record)
        return ChatMessage(uri: ref.uri, cid: ref.cid, author: author, record: record, indexedAt: record.createdAt, replyTo: replyTo)
    }
}
