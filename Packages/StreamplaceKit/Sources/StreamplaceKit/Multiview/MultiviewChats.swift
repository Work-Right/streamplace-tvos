import Foundation
import Observation

/// An unsent message. It's kept apart from the chat view, because layout
/// changes and switching between chats rebuild that.
public struct ChatDraft: Equatable, Sendable {
    public var text = "" {
        // Once it's edited it's a new message, even if the same words are typed again.
        didSet { if let failed, !Self.same(text, failed.text) { self.failed = nil } }
    }
    public var replyTo: ChatMessage?
    /// The message on its way. It leaves `text` right away, so it can't be sent
    /// again, and comes back if it fails.
    public private(set) var sending: ChatComposer.Outgoing?
    /// The message that failed and is back in `text`, to be retried as the same message.
    private var failed: ChatComposer.Outgoing?
    /// `sending` was meant for a chat this draft has since left.
    private var leftChat = false

    /// A growing text box turns the keyboard's Send key into a new line. If
    /// that's what just happened, the text without it; nil for any other edit.
    /// Autocorrect can fix the last word in the same step, hence the leeway.
    public static func returnPressed(from old: String, to new: String) -> String? {
        for i in new.indices where new[i].isNewline {
            var without = new
            without.remove(at: i)
            if without == old { return old }
        }
        guard new.last?.isNewline == true else { return nil }
        let text = String(new.dropLast())
        let wordStart = old.lastIndex(where: \.isWhitespace).map { old.index(after: $0) } ?? old.startIndex
        let before = old[..<wordStart], typed = Array(old[wordStart...])
        guard !typed.isEmpty, text.hasPrefix(before) else { return nil }
        // More than a few letters changed: it was pasted.
        let fixed = Array(text.dropFirst(before.count)), leeway = typed.count < 6 ? 2 : 3
        guard !fixed.isEmpty, !fixed.contains(where: \.isNewline), abs(fixed.count - typed.count) <= leeway,
              edits(typed, fixed) <= leeway else { return nil }
        return text
    }

    /// How many letters to add, remove or replace to get from one word to the other.
    private static func edits(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in a.indices {
            var diagonal = row[0]
            row[0] = i + 1
            for j in b.indices {
                let replaced = diagonal + (a[i] == b[j] ? 0 : 1)
                diagonal = row[j + 1]
                row[j + 1] = min(replaced, diagonal + 1, row[j] + 1)
            }
        }
        return row[b.count]
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines) == b.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Takes the message out of the composer. Nil if there's nothing to send or
    /// one is still on its way.
    public mutating func startSending() -> ChatComposer.Outgoing? {
        guard sending == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let retry = failed.flatMap { Self.same($0.text, text) && $0.replyTo?.uri == replyTo?.uri ? $0 : nil }
        let message = retry ?? ChatComposer.Outgoing(text: text, replyTo: replyTo)
        sending = message
        failed = nil
        leftChat = false
        text = ""
        replyTo = nil
        return message
    }

    /// The message was posted, or wasn't and goes back in front of anything typed since.
    public mutating func finishSending(succeeded: Bool) {
        guard let message = sending else { return }
        sending = nil
        guard !succeeded else { return }
        text = text.isEmpty ? message.text : message.text + " " + text
        guard !leftChat else { return }
        if replyTo == nil { replyTo = message.replyTo }
        if Self.same(text, message.text) { failed = message }
    }

    /// The viewer is being taken to another chat. The words come along, but not
    /// what ties them to this one: the message being answered, and any retry.
    public mutating func leaveChat() {
        replyTo = nil
        failed = nil
        leftChat = true
    }

    /// What to take along to another page for the same chat: not what's already on its way.
    var remainder: ChatDraft {
        var draft = ChatDraft(text: text, replyTo: replyTo)
        draft.failed = failed
        return draft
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
