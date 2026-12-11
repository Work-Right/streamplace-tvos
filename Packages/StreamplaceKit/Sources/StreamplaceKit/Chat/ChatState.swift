import Foundation

/// Pure reducer over chat WebSocket events. Kept free of I/O so it can be
/// unit-tested against recorded frames.
public struct ChatState: Sendable, Equatable {
    public static let maxMessages = 300

    /// Oldest first.
    public private(set) var messages: [ChatMessage] = []
    public private(set) var pinned: ChatMessage?
    public private(set) var viewerCount: Int?
    public private(set) var streamer: Author?
    public private(set) var livestream: LivestreamDetail?
    public private(set) var lastError: String?
    public private(set) var blockedDIDs: Set<String> = []
    public private(set) var hiddenURIs: Set<String> = []
    /// Rendition names the node offers (always includes "source" and "audio" when live).
    public private(set) var renditions: [String] = []
    /// True when the latest segment uses B-frames, which WebRTC can't play.
    public private(set) var segmentHasBFrames = false

    public init() {}

    public var isEnded: Bool { livestream?.record.endedAt != nil }

    public mutating func apply(_ event: ChatEvent) {
        switch event {
        case .streamerProfile(let author):
            streamer = author
        case .livestream(let detail):
            livestream = detail
            if streamer == nil { streamer = detail.author }
        case .viewerCount(let vc):
            viewerCount = vc.count
        case .message(let msg):
            upsert(msg)
        case .pinned(let p):
            pinned = p.message.flatMap { visible($0) ? $0 : nil }
        case .unpinned:
            pinned = nil
        case .block(let did):
            blockedDIDs.insert(did)
            messages.removeAll { $0.author.did == did }
            if pinned?.author.did == did { pinned = nil }
        case .hidden(let uri):
            hiddenURIs.insert(uri)
            messages.removeAll { $0.uri == uri }
            if pinned?.uri == uri { pinned = nil }
        case .error(_, let message):
            lastError = message
        case .renditions(let names):
            renditions = names
        case .segment(let hasBFrames):
            segmentHasBFrames = hasBFrames
        }
    }

    public mutating func apply(_ events: [ChatEvent]) {
        for e in events { apply(e) }
    }

    /// Resets per-connection state. History is kept, because the server
    /// replays it on reconnect and duplicates are merged by URI.
    public mutating func clearError() {
        lastError = nil
    }

    private func visible(_ m: ChatMessage) -> Bool {
        !m.isDeleted && !blockedDIDs.contains(m.author.did) && !hiddenURIs.contains(m.uri)
    }

    private mutating func upsert(_ msg: ChatMessage) {
        if let i = messages.firstIndex(where: { $0.uri == msg.uri }) {
            if visible(msg) { messages[i] = msg } else { messages.remove(at: i) }
        } else if visible(msg) {
            // Most messages arrive newest-last, so search from the end for
            // the insertion point.
            let date = msg.sortDate
            var idx = messages.endIndex
            while idx > messages.startIndex, messages[idx - 1].sortDate > date { idx -= 1 }
            messages.insert(msg, at: idx)
            if messages.count > Self.maxMessages {
                messages.removeFirst(messages.count - Self.maxMessages)
            }
        }
        if pinned?.uri == msg.uri, !visible(msg) { pinned = nil }
    }
}
