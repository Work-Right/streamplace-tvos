import Foundation

/// What a paired phone can ask a multiview to do. Each command says the result
/// it wants and never "toggle", so two phones, or one with an out-of-date
/// picture, can't flip something the wrong way.
public enum MultiviewCommand: Codable, Equatable, Sendable {
    case add(streamer: ProfileRef)
    case remove(tile: TileID)
    case hear(tile: TileID)
    case mute
    case makeBig(tile: TileID)
    case setLayout(MultiviewLayout)
    case fullScreen(tile: TileID)
    case exitFullScreen
    case setChat(visible: Bool)
}

/// The TV's multiview as phones see it.
public struct MultiviewSnapshot: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case loading, playing, offline, ended, failed
        /// A status this build doesn't know, sent by a newer one.
        case unknown

        public init(from decoder: Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public struct Tile: Codable, Equatable, Sendable, Identifiable {
        public let id: TileID
        public let streamer: ProfileRef
        public let title: String
        public let status: Status
        /// Who this tile showed before its last teleport.
        public let movedFrom: ProfileRef?

        public init(id: TileID, streamer: ProfileRef, title: String, status: Status, movedFrom: ProfileRef? = nil) {
            self.id = id
            self.streamer = streamer
            self.title = title
            self.status = status
            self.movedFrom = movedFrom
        }
    }

    public let tiles: [Tile]
    public let layout: MultiviewLayout
    public let limit: Int
    public let chatVisible: Bool
    public let audible: TileID?
    public let lastHeard: TileID?
    public let fullScreen: TileID?
    /// Tiles that teleported into a stream already showing, and the tile they joined.
    public let merged: [TileID: TileID]

    public init(tiles: [Tile], layout: MultiviewLayout, limit: Int, chatVisible: Bool, audible: TileID?,
                lastHeard: TileID?, fullScreen: TileID?, merged: [TileID: TileID] = [:]) {
        self.tiles = tiles
        self.layout = layout
        self.limit = limit
        self.chatVisible = chatVisible
        self.audible = audible
        self.lastHeard = lastHeard
        self.fullScreen = fullScreen
        self.merged = merged
    }

    public init(state: MultiviewState, chatVisible: Bool, describe: (MultiviewState.Tile) -> (title: String, status: Status)) {
        self.init(tiles: state.tiles.map { tile in
                      let d = describe(tile)
                      return Tile(id: tile.id, streamer: tile.streamer, title: String(d.title.prefix(Self.maxTitle)),
                                  status: d.status, movedFrom: tile.movedFrom)
                  },
                  layout: state.layout, limit: state.limit, chatVisible: chatVisible, audible: state.audible,
                  lastHeard: state.lastHeard, fullScreen: state.fullScreen, merged: state.merged)
    }

    public static let maxTitle = 300

    /// The tile to treat as current: the one you hear, or last heard.
    public var current: Tile? {
        (audible ?? lastHeard).flatMap { id in tiles.first { $0.id == id } } ?? tiles.first
    }

    public var isFull: Bool { tiles.count >= limit }

    public func tile(streamer did: String) -> Tile? { tiles.first { $0.streamer.did == did } }

    /// Where a tile that's gone ended up, if it teleported into another one.
    public func destination(of id: TileID) -> TileID? {
        var id = id
        // Bounded: a hostile map could point in a circle.
        for _ in 0...merged.count {
            if tiles.contains(where: { $0.id == id }) { return id }
            guard let next = merged[id] else { return nil }
            id = next
        }
        return nil
    }

    /// A copy that's safe to show. The TV is a LAN peer, so its numbers and
    /// names are checked: few tiles, real DIDs, no duplicates, short titles,
    /// and no reference to a tile that isn't there.
    public func sanitized() -> MultiviewSnapshot {
        var ids = Set<TileID>(), dids = Set<String>()
        var kept: [Tile] = []
        for t in tiles where kept.count < MultiviewState.maxTiles {
            guard t.streamer.did.hasPrefix("did:"), !ids.contains(t.id), !dids.contains(t.streamer.did) else { continue }
            ids.insert(t.id)
            dids.insert(t.streamer.did)
            kept.append(Tile(id: t.id, streamer: t.streamer, title: String(t.title.prefix(Self.maxTitle)),
                             status: t.status, movedFrom: t.movedFrom))
        }
        func known(_ id: TileID?) -> TileID? { id.flatMap { ids.contains($0) ? $0 : nil } }
        return MultiviewSnapshot(tiles: kept, layout: layout, limit: min(max(limit, 1), MultiviewState.maxTiles),
                                 chatVisible: chatVisible, audible: known(audible), lastHeard: known(lastHeard),
                                 fullScreen: known(fullScreen), merged: merged)
    }
}
