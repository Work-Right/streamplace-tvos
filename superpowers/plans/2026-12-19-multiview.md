# Multiview Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Executed inline in one session; steps use checkboxes.

**Goal:** Up to four live streams at once on Apple TV, controlled by remote or phone, with per-stream chat on the phone.

**Architecture:** A pure `MultiviewState` in StreamplaceKit owns every rule. `TVAppModel` owns one `StreamSession` (player + chat room) per tile and applies commands from the remote and phone to that state. The phone renders a snapshot sent over the existing companion link and keeps one chat session per tile ID.

**Tech stack:** Swift 6, SwiftUI, AVFoundation, Swift Testing, Network.framework.

**Spec:** `docs/superpowers/specs/2026-12-19-multiview-design.md` (the source for all behaviour and copy).

## Global constraints

- tvOS 18.0 / iOS 18.0, Swift 6 with complete concurrency checking. Availability-check anything newer.
- StreamplaceKit stays dependency-free. Protocol version stays 2; all wire changes are additive.
- Every multiview command requires an authenticated connection and carries the wanted result, never a toggle.
- Living Room TV only. Ask Bryan before touching the Guest Room TV.
- Stage files by name. Conventional commits. No pushes to main.

---

### Task 1: Hardware test (gate for everything else)

**Files:** create `Apps/TV/MultiviewBench.swift` (DEBUG only); modify `Apps/TV/StreamplaceTVApp.swift` (show it for `-SPMultiviewBench`), `infra/push-stream.sh` (key file, size, rate, bitrate from env).

**Produces:** `-SPMultiviewBench <did,did,did,did>`, printing one line per tile every 10 s: stalls, dropped frames, frame rate, bitrate, thermal state, memory.

- [ ] Push four 1080p60 9 Mbps streams to a local node with separate keys; check all four playlists report 1920x1080.
- [ ] Bench: four `AVPlayerLayer` tiles, scripted sound switch every 15 s (time it), full screen in/out every 60 s, one move of a playing `AVPlayer` into `AVPlayerViewController` and back.
- [ ] Run 10 min synthetic, 10 min real, one background/return. Compare with the spec's pass list.
- [ ] If four fails, repeat with three, then two. Report numbers to Bryan. Stop node and streams. Commit.

### Task 2: `MultiviewState` and `MultiviewGeometry`

**Files:** create `Packages/StreamplaceKit/Sources/StreamplaceKit/Multiview/MultiviewState.swift`, `MultiviewGeometry.swift`; test `Tests/StreamplaceKitTests/MultiviewTests.swift`.

**Produces:**

```swift
public typealias TileID = Int
public enum MultiviewLayout: String, Codable, Sendable, CaseIterable { case grid, stripBelow, stripAbove, unknown }
public struct MultiviewState: Equatable, Sendable {
    public struct Tile: Identifiable, Equatable, Sendable { public let id: TileID; public var streamer: ProfileRef; public var movedFrom: ProfileRef? }
    public private(set) var tiles: [Tile]
    public private(set) var layout: MultiviewLayout, lastStripLayout: MultiviewLayout
    public private(set) var audible: TileID?, lastHeard: TileID?, fullScreen: TileID?
    public private(set) var merged: [TileID: TileID]      // gone tile -> tile it joined
    public var limit: Int
    public var big: TileID? { tiles.first?.id }           // first tile is the big one
    public init(limit: Int = 4, layout: MultiviewLayout = .grid)
    public func canAdd(_ refs: [ProfileRef]) -> Bool
    @discardableResult public mutating func add(_ s: ProfileRef) -> TileID?   // nil: full, or not a DID; existing ID if present
    public mutating func remove(_ id: TileID)
    public mutating func hear(_ id: TileID)               // moves full screen too
    public mutating func mute()
    public mutating func click(_ id: TileID)              // remote: hear, or mute if audible
    public mutating func togglePlayPause()
    public mutating func makeBig(_ id: TileID)            // swaps with first; grid -> lastStripLayout
    public mutating func setLayout(_ l: MultiviewLayout)  // ignores .unknown
    public mutating func enterFullScreen(_ id: TileID)
    public mutating func exitFullScreen()
    public mutating func teleport(_ id: TileID, to: ProfileRef)
    public mutating func clear()
}
public enum MultiviewGeometry {
    public struct Frames: Equatable, Sendable { public var tiles: [CGRect]; public var plus: CGRect?; public var chat: CGRect? }
    public static func frames(in size: CGSize, count: Int, layout: MultiviewLayout, limit: Int, chatWidth: CGFloat = 0, spacing: CGFloat) -> Frames
}
```

- [ ] Write failing tests, one per rule: limit, duplicates, non-DID, first audible, later muted, click toggles, remove moves sound to big/first, remove while muted stays muted and retargets `lastHeard`, full screen takes sound and keeps it, hear moves full screen, removing the full-screen tile exits, make-big swap and layout switch, order kept, teleport keeps ID/place/sound, teleport merge moves sound/big/full-screen. Geometry: 1–4 tiles × 3 layouts are 16:9, inside bounds, not overlapping, unchanged by "+".
- [ ] Run `swift test --filter Multiview` (fails), implement, run (passes), commit.

### Task 3: Phone link

**Files:** modify `CompanionMessage.swift`, `CompanionServer.swift`, `CompanionClient.swift`; test `CompanionTests.swift`.

**Produces:**

```swift
public enum MultiviewCommand: Codable, Equatable, Sendable {
    case add(streamer: ProfileRef), remove(tile: TileID), hear(tile: TileID), mute
    case makeBig(tile: TileID), setLayout(MultiviewLayout), fullScreen(tile: TileID), exitFullScreen, setChat(visible: Bool)
}
case multiview(MultiviewCommand)                       // CompanionMessage, phone -> TV
Welcome.features: [String]?                            // "multiview"
NowPlaying.multiview: MultiviewSnapshot?               // dropped (nil) if malformed
public struct MultiviewSnapshot: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case playing, loading, offline, ended, failed, unknown }
    public struct Tile: ... { id, streamer, title, status, movedFrom }
    tiles, layout, limit, chatVisible, audible, lastHeard, fullScreen, merged
    public func sanitized() -> MultiviewSnapshot       // ≤ 4 tiles, DIDs only, no duplicates, titles ≤ 300 characters
}
CompanionServer.Command.multiview(MultiviewCommand)
CompanionClient.supportsMultiview: Bool
```

- [ ] Failing tests: round trips, old `nowPlaying`/`welcome` JSON decodes, unknown layout/status → `.unknown`, malformed `multiview` → nil with the rest intact, `sanitized()`, unauthenticated command rejected over a real socket, authenticated one delivered.
- [ ] Implement, pass, run the full suite, commit.

### Task 4: TV sessions and ownership

**Files:** create `Apps/TV/StreamSession.swift`; modify `TVAppModel.swift`, `PlayerScreen.swift`, `StreamplaceTVApp.swift`, `Apps/Shared/Playback.swift` (muting, reload at live edge).

**Produces:** `StreamSession(streamer:api:)` with `playback`, `room`, `title`, `status`, `start()`, `reload()`, `stop()`; `TVAppModel.Mode { idle, single(StreamSession), multiview }`, `lineup: MultiviewState`, `sessions: [TileID: StreamSession]`, `apply(_: MultiviewCommand)`, `addFromBrowse`, `addPlayingStream`, `watchMultiview`, `clearLineup`.

- [ ] Sessions own load, stop, ended, title; views never start or stop playback.
- [ ] One full-screen cover with fixed identity. Implement every row of the spec's lineup table. Resolve handles to DIDs before adding. Clear on server change. Stop on background, reload on return.
- [ ] Simulator: single stream, switch, teleport, Back, remote stop all work as before. Commit.

### Task 5: TV multiview screen

**Files:** create `Apps/TV/MultiviewScreen.swift`, `MultiviewTile.swift`, `StreamPicker.swift`; modify `BrowseView.swift`, `ChatOverlay.swift`, `TeleportBanner.swift`, `Playback.swift` (compact status views).

- [ ] Tiles, badges, hold menus, "+" reveal rules, chat column, full screen, Back handling, compact status and teleport.
- [ ] Browse: hold menu, header button, clear. Player: "Add to Multiview".
- [ ] DEBUG args `-SPMultiview <did,…>`, `-SPMultiviewLayout`, `-SPFakeTeleportTile <n>`. Screenshot every layout, full screen, chat, offline tile. Commit.

### Task 6: Phone chat sessions

**Files:** create `Apps/Companion/TVChatStore.swift`; modify `ChatPanel.swift`, `CompanionModel.swift`, `StreamScreen.swift`, `LiveTab.swift`.

**Produces:** `ChatSession` (room, `draft`, `replyTo`, `lastSeenID`, `unread`) and `TVChatStore.update(with: MultiviewSnapshot?)`, keyed by tile ID.

- [ ] `ChatPanel` reads from `ChatSession`. Teleport keeps the draft and clears the reply; merges and blocked targets follow the spec; link loss keeps everything.
- [ ] All single-streamer checks use the whole lineup. Commit.

### Task 7: Phone remote

**Files:** create `Apps/Companion/MultiviewRemote.swift`; modify `TVTab.swift`, `LiveTab.swift`, `StreamScreen.swift`.

- [ ] Map from `MultiviewGeometry`, tile menus, layout and chat controls, chat switcher with unread counts, collapse, iPad side by side, "Add to TV", "Reconnecting to TV".
- [ ] Verify with paired simulators on iPhone and iPad. Commit.

### Task 8: Finish

- [ ] New ADR for multiview; update README, `docs/DEVELOPMENT.md`, CHANGELOG, CLAUDE.md.
- [ ] Full `swift test`, both app builds, single-stream recheck, Living Room and iPhone pass; ask about the Guest Room.
- [ ] `/code-review` on the branch, fix findings, push, open PR.
