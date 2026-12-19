import Foundation
import Observation

/// An unsent message. It's kept apart from the chat view, because layout
/// changes and switching between chats rebuild that.
public struct ChatDraft: Equatable, Sendable {
    public var text = ""
    public var replyTo: ChatMessage?
    /// What's being sent right now. It's still in `text` until that succeeds.
    public var sending: String?

    /// What to take along to another chat or page: not what's already on its way,
    /// which would otherwise sit there ready to be sent twice.
    var remainder: ChatDraft {
        guard let sending, text.hasPrefix(sending) else { return ChatDraft(text: text, replyTo: replyTo) }
        return ChatDraft(text: String(text.dropFirst(sending.count)))
    }

    public init(text: String = "", replyTo: ChatMessage? = nil) {
        self.text = text
        self.replyTo = replyTo
    }
}

/// The phone's chats for the streams in the TV's multiview: one per tile, all
/// connected, each with its own draft and unread count.
@MainActor
@Observable
public final class MultiviewChats {
    @MainActor
    @Observable
    public final class Session: Identifiable {
        public let id: TileID
        public let streamer: ProfileRef
        public let room: ChatRoom
        public var draft: ChatDraft
        /// Messages up to here have been seen. History replayed by the node on a
        /// reconnect is older than this, so it never counts as unread.
        private var seenUntil = Date()

        init(id: TileID, streamer: ProfileRef, room: ChatRoom, draft: ChatDraft) {
            self.id = id
            self.streamer = streamer
            self.room = room
            self.draft = draft
        }

        public func unread(excluding hidden: Set<String> = []) -> Int {
            room.messages.reduce(0) { n, m in
                n + (m.sortDate > seenUntil && !m.isSystem && !hidden.contains(m.author.did) ? 1 : 0)
            }
        }

        /// Everything up to the newest message has been read. (The newest one can
        /// be ahead of this device's clock.)
        public func markSeen(now: Date = Date()) {
            seenUntil = max(seenUntil, now, room.messages.last?.sortDate ?? now)
        }
    }

    /// In the TV's order. Kept while the link to the TV is down.
    public private(set) var sessions: [Session] = []
    /// The TV's multiview as last heard.
    public private(set) var snapshot: MultiviewSnapshot?
    /// The chat being read. Follows the viewer's taps, not the TV's sound.
    public private(set) var selectedID: TileID?
    /// Drafts for streams the TV shows on its own, so going between one stream
    /// and several doesn't lose them.
    private var singleDrafts: [String: ChatDraft] = [:]
    private var tvID: String?

    public init() {}

    public var selected: Session? { session(selectedID) }

    private func session(_ id: TileID?) -> Session? { id.flatMap { id in sessions.first { $0.id == id } } }

    public func select(_ id: TileID) {
        guard let next = session(id) else { return }
        selected?.markSeen()
        selectedID = id
        next.markSeen()
    }

    /// Catches up with what the TV is playing. Call it only with news from the
    /// TV: while the link is down, leave the chats as they are.
    ///
    /// - Parameter blocked: accounts the viewer blocked. A teleport never takes
    ///   them to one.
    public func update(_ nowPlaying: CompanionMessage.NowPlaying?, tvID: String, blocked: Set<String>,
                       makeRoom: (ProfileRef) -> ChatRoom) {
        if self.tvID != tvID { clear() } // another TV's tile IDs mean nothing here
        self.tvID = tvID
        guard let nowPlaying else { return clear(keeping: tvID) }
        guard let new = nowPlaying.multiview, !new.tiles.isEmpty else {
            // One stream now: hand its draft to the normal stream page.
            let did = nowPlaying.streamer.did
            var draft = sessions.first { $0.streamer.did == did }?.draft.remainder ?? singleDrafts[did]
            // The other stream teleported into this one.
            if draft?.text.isEmpty != false, let from = nowPlaying.movedFrom, let gone = sessions.first(where: { $0.streamer.did == from }) {
                draft = ChatDraft(text: gone.draft.remainder.text)
            }
            clear(keeping: tvID)
            if let draft { singleDrafts[did] = draft }
            return
        }
        let old = sessions
        sessions = new.tiles.map { tile in
            let existing = old.first { $0.id == tile.id }
            if let existing, existing.streamer.did == tile.streamer.did { return existing }
            var draft = singleDrafts[tile.streamer.did] ?? ChatDraft()
            // Same tile, new streamer: a teleport. Keep the words, but the message
            // being answered is in the chat we're leaving. (Without `movedFrom` the
            // TV app restarted and reused the number: nothing to carry over.)
            if let existing, tile.movedFrom != nil { draft = ChatDraft(text: existing.draft.remainder.text) }
            let session = Session(id: tile.id, streamer: tile.streamer, room: makeRoom(tile.streamer), draft: draft)
            session.room.start()
            return session
        }
        singleDrafts = [:]
        var next = selectedID
        for gone in old where !sessions.contains(where: { $0 === gone }) {
            gone.room.stop()
            let joined = session(new.destination(of: gone.id))
            if let joined, joined.id != gone.id, joined.draft.text.isEmpty { joined.draft.text = gone.draft.remainder.text }
            if selectedID == gone.id {
                next = joined.flatMap { blocked.contains($0.streamer.did) ? nil : $0.id }
            }
        }
        snapshot = new
        selectedID = session(next)?.id
            ?? new.current.flatMap { blocked.contains($0.streamer.did) ? nil : $0.id }
            ?? sessions.first { !blocked.contains($0.streamer.did) }?.id
            ?? sessions.first?.id
        if selectedID != next { selected?.markSeen() }
    }

    /// Remembers what's typed on the page of a stream the TV plays on its own.
    public func remember(_ draft: ChatDraft, for did: String) { singleDrafts[did] = draft.remainder }

    public func draft(for did: String) -> ChatDraft { singleDrafts[did] ?? ChatDraft() }

    /// The viewer disconnected from the TV.
    public func clear() { clear(keeping: nil) }

    private func clear(keeping tvID: String?) {
        for s in sessions { s.room.stop() }
        sessions = []
        snapshot = nil
        selectedID = nil
        singleDrafts = [:]
        self.tvID = tvID
    }
}
