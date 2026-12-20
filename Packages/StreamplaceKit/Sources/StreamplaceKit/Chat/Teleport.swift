import Foundation

/// A pending `place.stream.live.teleport`: the streamer is sending their
/// viewers to `target` when `startsAt` arrives. The node pushes the record over
/// the stream's WebSocket (with the record's URI and CID alongside), both when
/// it is created and as a snapshot on connect while its countdown runs.
public struct Teleport: Sendable, Hashable {
    /// The teleport record. Nil only if the node left it out.
    public let uri: String?
    public let cid: String?
    /// The DID of the streamer viewers are sent to.
    public let target: String
    public let startsAt: Date

    public init(uri: String?, cid: String?, target: String, startsAt: Date) {
        self.uri = uri
        self.cid = cid
        self.target = target
        self.startsAt = startsAt
    }

    /// Identifies one version of the record, as cancellations name it.
    var version: String? {
        guard let uri, let cid else { return nil }
        return "\(uri)#\(cid)"
    }

    /// Seconds left on the countdown at `now`, never negative.
    public func secondsRemaining(at now: Date) -> Int {
        max(0, Int(startsAt.timeIntervalSince(now).rounded(.up)))
    }

    /// The countdown as `m:ss`.
    public func countdownText(at now: Date) -> String {
        let s = secondsRemaining(at: now)
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    /// Waits for the countdown, then says where to go. Nil if cancelled, as
    /// when the streamer calls it off.
    ///
    /// The new stream's title and share link want a handle, so a slow `lookup`
    /// (say, right after a reconnect) gets a moment, but nothing hangs on it.
    /// - Parameter knownHandle: asked once the countdown is over.
    public func destination(knownHandle: @MainActor () -> String?,
                            lookup: @escaping @Sendable (String) async throws -> String?,
                            timeout: Duration = .seconds(3)) async -> ProfileRef? {
        let wait = startsAt.timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard !Task.isCancelled else { return nil }
        var handle = await knownHandle()
        if handle == nil { handle = await Self.retry(lookup, for: target, timeout: timeout) }
        guard !Task.isCancelled else { return nil }
        return ProfileRef(did: target, handle: handle ?? target)
    }

    private static func retry(_ lookup: @escaping @Sendable (String) async throws -> String?, for did: String,
                              timeout: Duration) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            // Retry a quick failure until the timeout child wins the race.
            group.addTask {
                while !Task.isCancelled {
                    if let handle = try? await lookup(did) { return handle }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                return nil
            }
            group.addTask { try? await Task.sleep(for: timeout); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    fileprivate struct Wire: Decodable {
        let uri: String?
        let cid: String?
        let streamer: String
        let startsAt: String
    }

    /// Nil when the target isn't a DID or the start time doesn't parse: the
    /// record comes from another user's repo, so it isn't trusted to be valid.
    fileprivate init?(_ w: Wire) {
        guard w.streamer.hasPrefix("did:"), let date = ISO8601.parse(w.startsAt) else { return nil }
        self.init(uri: w.uri, cid: w.cid, target: w.streamer, startsAt: date)
    }
}

/// `place.stream.livestream#teleportArrival`: viewers arrived here from
/// another streamer's teleport. Sent to the target stream's WebSocket.
public struct TeleportArrival: Sendable, Hashable, Decodable {
    public let teleportUri: String
    public let source: Author
    public let chatProfile: ChatProfile?
    public let viewerCount: Int
    public let startsAt: String

    public init(teleportUri: String, source: Author, chatProfile: ChatProfile? = nil, viewerCount: Int, startsAt: String) {
        self.teleportUri = teleportUri
        self.source = source
        self.chatProfile = chatProfile
        self.viewerCount = viewerCount
        self.startsAt = startsAt
    }

    /// The announcement shown in chat, worded as upstream's web client does.
    public var announcement: String {
        let from = "@\(source.handle)"
        switch viewerCount {
        case ...0: return "Someone teleported from \(from)'s stream! Say hi!"
        case 1: return "1 viewer teleported from \(from)'s stream! Say hi!"
        default: return "\(viewerCount) viewers teleported from \(from)'s stream! Say hi!"
        }
    }

    /// The announcement as a system chat message. Its URI comes from the
    /// teleport record, so the live event and the replay on connect merge.
    public var systemMessage: ChatMessage { systemMessage(receivedAt: Date()) }

    func systemMessage(receivedAt: Date) -> ChatMessage {
        let id = teleportUri.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? teleportUri
        // `startsAt` comes from another user's record: if it doesn't parse, place
        // the notice now rather than at the very top, where the history cap drops it.
        let at = ISO8601.parse(startsAt) != nil ? startsAt : ISO8601.format(receivedAt)
        return ChatMessage(
            uri: "at://\(ChatMessage.systemDID)/place.stream.chat.message/teleport-\(id)",
            cid: "system-teleport-\(id)",
            author: Author(did: ChatMessage.systemDID, handle: "notification", displayName: "Streamplace"),
            record: ChatMessageRecord(text: announcement, createdAt: at, streamer: "system", facets: nil, reply: nil),
            indexedAt: at,
            chatProfile: ChatProfile(color: RGB(red: 128, green: 128, blue: 128), selfLabels: nil)
        )
    }
}

extension ChatMessage {
    /// The author upstream uses for messages the client makes up (not records).
    public static let systemDID = "did:sys:system"

    /// A client-made notice, not a real record: nobody to reply to or report.
    public var isSystem: Bool { author.did == Self.systemDID }
}

extension ChatEvent {
    static func decodeTeleport(_ data: Data) throws -> ChatEvent? {
        let wire = try JSONDecoder().decode(Teleport.Wire.self, from: data)
        return Teleport(wire).map(ChatEvent.teleport)
    }
}
