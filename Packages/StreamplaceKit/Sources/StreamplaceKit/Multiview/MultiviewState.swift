import Foundation

/// Identifies a tile for as long as it exists. It survives a teleport (the
/// streamer changes, the tile doesn't) and is never reused.
public typealias TileID = Int

public enum MultiviewLayout: String, Codable, Sendable, CaseIterable {
    /// Every stream the same size.
    case grid
    /// One big stream with the others in a row below or above it.
    case stripBelow
    case stripAbove
    /// A layout this build doesn't know, sent by a newer one.
    case unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }

    public var isStrip: Bool { self == .stripBelow || self == .stripAbove }
}

/// The streams in a multiview and the rules for what's big, audible and full
/// screen. It holds no players: the TV app applies remote and phone input here,
/// then makes the players match.
public struct MultiviewState: Equatable, Sendable {
    public struct Tile: Identifiable, Equatable, Sendable {
        public let id: TileID
        public internal(set) var streamer: ProfileRef
        /// Who this tile showed before its last teleport.
        public internal(set) var movedFrom: ProfileRef?
    }

    public static let maxTiles = 4

    /// In display order. The first tile is the big one in the strip layouts.
    public private(set) var tiles: [Tile] = []
    public private(set) var layout: MultiviewLayout
    public private(set) var lastStripLayout: MultiviewLayout
    /// The one tile you can hear; nil when everything is muted.
    public private(set) var audible: TileID?
    /// The tile that unmuting brings back.
    public private(set) var lastHeard: TileID?
    public private(set) var fullScreen: TileID?
    /// Tiles that teleported into a stream already showing, and the tile they joined.
    public private(set) var merged: [TileID: TileID] = [:]
    /// How many streams this TV can play at once.
    public let limit: Int
    private var nextID: TileID = 1

    public init(limit: Int = Self.maxTiles, layout: MultiviewLayout = .grid) {
        self.limit = min(max(limit, 2), Self.maxTiles)
        self.layout = layout == .unknown ? .grid : layout
        self.lastStripLayout = layout.isStrip ? layout : .stripBelow
    }

    public var big: TileID? { tiles.first?.id }
    public var isFull: Bool { tiles.count >= limit }

    public func tile(_ id: TileID) -> Tile? { tiles.first { $0.id == id } }
    public func tile(streamer did: String) -> Tile? { tiles.first { $0.streamer.did == did } }

    /// Whether all of these fit, not counting ones already in the lineup.
    public func canAdd(_ streamers: [ProfileRef]) -> Bool {
        let new = Set(streamers.map(\.did)).subtracting(tiles.map(\.streamer.did))
        return tiles.count + new.count <= limit
    }

    // MARK: Lineup

    /// Adds a stream, or finds the tile it already has. Nil if the lineup is
    /// full or the streamer isn't identified by a DID (a handle could be a
    /// second name for a stream that's already here).
    @discardableResult
    public mutating func add(_ streamer: ProfileRef) -> TileID? {
        guard streamer.did.hasPrefix("did:") else { return nil }
        if let existing = tile(streamer: streamer.did) { return existing.id }
        guard !isFull else { return nil }
        let id = nextID
        nextID += 1
        tiles.append(Tile(id: id, streamer: streamer))
        if tiles.count == 1 {
            audible = id
            lastHeard = id
        }
        return id
    }

    public mutating func remove(_ id: TileID) {
        guard let index = index(id) else { return }
        tiles.remove(at: index)
        if fullScreen == id { fullScreen = nil }
        if audible == id { audible = big }
        if lastHeard == id { lastHeard = big }
    }

    /// Empties the lineup. The layout stays for the next one.
    public mutating func clear() {
        tiles = []
        audible = nil
        lastHeard = nil
        fullScreen = nil
        merged = [:]
    }

    /// The tile's streamer sent everyone to another stream.
    public mutating func teleport(_ id: TileID, to target: ProfileRef) {
        guard let index = index(id), target.did.hasPrefix("did:"), tiles[index].streamer.did != target.did else { return }
        guard let other = tile(streamer: target.did) else {
            tiles[index].movedFrom = tiles[index].streamer
            tiles[index].streamer = target
            return
        }
        // Already showing the target: join that tile, which takes over this one's role.
        if index == 0, let from = self.index(other.id) { tiles.swapAt(0, from) }
        tiles.removeAll { $0.id == id }
        merged[id] = other.id
        if audible == id { audible = other.id }
        if lastHeard == id { lastHeard = other.id }
        if fullScreen == id { fullScreen = other.id }
    }

    // MARK: Sound

    /// Switches the sound to this tile. Full screen follows, so you always see
    /// what you hear.
    public mutating func hear(_ id: TileID) {
        guard index(id) != nil else { return }
        audible = id
        lastHeard = id
        if fullScreen != nil { fullScreen = id }
    }

    public mutating func mute() { audible = nil }

    /// The remote's click: hear this tile, or mute it if it's the one you hear.
    public mutating func click(_ id: TileID) {
        if audible == id { mute() } else { hear(id) }
    }

    public mutating func togglePlayPause() {
        if audible != nil { mute() } else if let id = fullScreen ?? lastHeard ?? big { hear(id) }
    }

    // MARK: Arrangement

    /// Swaps this tile with the big one.
    public mutating func makeBig(_ id: TileID) {
        guard let index = index(id) else { return }
        tiles.swapAt(0, index)
        if !layout.isStrip { layout = lastStripLayout }
    }

    public mutating func setLayout(_ new: MultiviewLayout) {
        guard new != .unknown else { return }
        layout = new
        if new.isStrip { lastStripLayout = new }
    }

    public mutating func enterFullScreen(_ id: TileID) {
        guard index(id) != nil else { return }
        fullScreen = id
        hear(id)
    }

    public mutating func exitFullScreen() { fullScreen = nil }

    private func index(_ id: TileID) -> Int? { tiles.firstIndex { $0.id == id } }
}
