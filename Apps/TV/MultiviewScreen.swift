import StreamplaceKit
import SwiftUI

/// Up to four streams at once. Clicking a tile switches the sound to it;
/// holding Select opens its menu.
struct MultiviewScreen: View {
    private enum Target: Hashable {
        case tile(TileID)
        case plus
    }

    @Environment(TVAppModel.self) private var model
    @FocusState private var focus: Target?
    /// Where the viewer left the highlight. When a tile goes away the system
    /// moves `focus` by itself first, so `focus` can't say which one it was on.
    @State private var highlight: Target?
    /// The tiles `highlight` was chosen among.
    @State private var highlightTiles: [TileID] = []
    /// Set for a moment after we move the highlight ourselves.
    @State private var settling: Task<Void, Never>?
    /// When a hold menu or the picker last started closing.
    @State private var overlayClosing: ContinuousClock.Instant?
    @State private var showPicker = false
    /// True while the remote is in use: shows names and the "+" slot.
    @State private var active = true
    /// Bumped by each press, to restart the countdown that hides them.
    @State private var activity = 0

    private static let spacing: CGFloat = 16
    private static let chatWidth: CGFloat = 520
    private static let idleDelay: Duration = .seconds(5)

    private var lineup: MultiviewState { model.lineup }
    private var tileIDs: [TileID] { lineup.tiles.map(\.id) }

    var body: some View {
        GeometryReader { geo in
            let chatWidth = model.multiviewChatVisible ? Self.chatWidth : 0
            let frames = MultiviewGeometry.frames(in: geo.size, count: lineup.tiles.count, layout: lineup.layout,
                                                  limit: lineup.limit, chatWidth: chatWidth, spacing: Self.spacing)
            let full = MultiviewGeometry.fullScreen(in: geo.size, chatWidth: chatWidth, spacing: Self.spacing)
            ZStack(alignment: .topLeading) {
                Color.black
                // By ID, so a tile keeps its player and its view as it moves.
                ForEach(lineup.tiles) { tile in
                    if let session = model.sessions[tile.id], let index = tileIDs.firstIndex(of: tile.id), frames.tiles.indices.contains(index) {
                        let isFull = lineup.fullScreen == tile.id
                        tileButton(tile, session: session, isFull: isFull)
                            .placed(in: isFull ? full : frames.tiles[index])
                            .zIndex(isFull ? 2 : 0)
                    }
                }
                if lineup.fullScreen != nil {
                    // Beside chat the stream doesn't fill the height; hide the tiles behind it.
                    Color.black.zIndex(1).transition(.opacity)
                }
                if let plus = frames.plus {
                    plusButton.placed(in: plus)
                }
                if let frame = frames.chat, let session = chatSession {
                    ChatOverlay(room: session.room, pairedDevices: model.companion.connectedDevices.count, name: session.displayName)
                        .id(session.id)
                        .padding(.vertical, 40)
                        .padding(.trailing, 30)
                        .placed(in: frame)
                        .zIndex(3)
                        .allowsHitTesting(false)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.35), value: lineup)
        .animation(.easeInOut(duration: 0.35), value: model.multiviewChatVisible)
        .defaultFocus($focus, startFocus)
        .onExitCommand(perform: back)
        .onPlayPauseCommand {
            wake()
            model.togglePlayPause()
        }
        .onMoveCommand { _ in wake() }
        .onChange(of: focus) { _, new in
            wake()
            if let new, highlightTiles == tileIDs, settling == nil { highlight = new }
        }
        .onAppear { highlightTiles = tileIDs }
        .onChange(of: tileIDs) { old, new in tilesChanged(from: old, to: new) }
        .onChange(of: lineup.fullScreen) { old, new in
            if let id = new ?? old, lineup.tile(id) != nil { moveHighlight(to: .tile(id)) }
        }
        .task(id: activity) {
            try? await Task.sleep(for: Self.idleDelay)
            if !Task.isCancelled { active = false }
        }
        .sheet(isPresented: $showPicker) {
            StreamPicker(excluding: Set(lineup.tiles.map(\.streamer.did))) { choose(.add(streamer: $0)) }
                .environment(model)
        }
    }

    // MARK: Tiles

    private func tileButton(_ tile: MultiviewState.Tile, session: StreamSession, isFull: Bool) -> some View {
        Button {
            wake()
            model.click(tile.id)
        } label: {
            MultiviewTile(session: session, isAudible: lineup.audible == tile.id, isFocused: focus == .tile(tile.id),
                          showsDetails: active, isFullScreen: isFull)
        }
        .buttonStyle(PlainTileStyle())
        .focused($focus, equals: .tile(tile.id))
        // Behind a full-screen stream nothing else can take the highlight.
        .disabled(lineup.fullScreen != nil && !isFull)
        .contextMenu { menu(for: tile, session: session, isFull: isFull) }
        .teleportWatcher(session.room.state.activeTeleport, currentDID: session.did, api: model.api,
                         alignment: .top, compact: true) { target in
            model.teleport(tile.id, to: target)
        }
        .accessibilityIdentifier("tile-\(tile.id)")
        .accessibilityLabel("\(session.displayName), \(session.title)")
        .accessibilityValue(lineup.audible == tile.id ? "Playing sound" : "Muted")
    }

    @ViewBuilder
    private func menu(for tile: MultiviewState.Tile, session: StreamSession, isFull: Bool) -> some View {
        if isFull {
            Button("Back to Multiview", systemImage: "rectangle.grid.2x2") { choose(.exitFullScreen) }
        } else {
            Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { choose(.fullScreen(tile: tile.id)) }
            if !(lineup.layout.isStrip && lineup.big == tile.id) {
                Button("Make Big", systemImage: "rectangle.inset.filled") { choose(.makeBig(tile: tile.id)) }
            }
            Menu("Layout", systemImage: "rectangle.3.group") {
                layoutButton(.grid, "Same Size", "rectangle.grid.2x2")
                layoutButton(.stripBelow, "Others Below", "rectangle.bottomthird.inset.filled")
                layoutButton(.stripAbove, "Others Above", "rectangle.topthird.inset.filled")
            }
        }
        Button(model.multiviewChatVisible ? "Hide Chat" : "Show Chat", systemImage: "bubble.left.and.bubble.right") {
            choose(.setChat(visible: !model.multiviewChatVisible))
        }
        if case .failed = session.playback.problem {
            Button("Try Again", systemImage: "arrow.clockwise") { session.playback.retry() }
        }
        if !isFull {
            Button("Remove", systemImage: "minus.circle", role: .destructive) { choose(.remove(tile: tile.id)) }
        }
    }

    private func layoutButton(_ layout: MultiviewLayout, _ title: String, _ image: String) -> some View {
        Button { choose(.setLayout(layout)) } label: {
            Label(title, systemImage: lineup.layout == layout ? "checkmark" : image)
        }
    }

    /// A hold-menu choice.
    private func choose(_ command: MultiviewCommand) {
        overlayClosing = .now
        model.apply(command)
    }

    /// Its space is always reserved and it can always take the highlight, so
    /// moving onto the empty slot brings it back after it hides.
    private var plusButton: some View {
        let focused = focus == .plus
        return Button { showPicker = true } label: {
            RoundedRectangle(cornerRadius: 10)
                .fill(.white.opacity(focused ? 0.25 : 0.08))
                .strokeBorder(.white.opacity(focused ? 1 : 0.2), lineWidth: focused ? 6 : 2)
                .overlay { Image(systemName: "plus").font(.system(size: 44, weight: .semibold)) }
        }
        .buttonStyle(PlainTileStyle())
        .focused($focus, equals: .plus)
        .disabled(lineup.fullScreen != nil)
        // Not quite zero when hidden: the system won't highlight a fully clear view.
        .opacity(lineup.fullScreen == nil && (active || focused) ? 1 : 0.02)
        .accessibilityIdentifier("tile-plus")
        .accessibilityLabel("Add a stream")
    }

    private var chatSession: StreamSession? {
        (lineup.audible ?? lineup.lastHeard ?? lineup.big).flatMap { model.sessions[$0] }
    }

    // MARK: Remote

    private var startFocus: Target? {
        (lineup.fullScreen ?? lineup.audible ?? lineup.big).map { .tile($0) }
    }

    private func wake() {
        active = true
        activity += 1
    }

    private func back() {
        if lineup.fullScreen != nil { model.apply(.exitFullScreen) } else { model.stopPlayback() }
    }

    /// Keeps the highlight somewhere sensible when tiles come and go. It stays
    /// put unless the tile (or "+") it was on is the one that went.
    private func tilesChanged(from old: [TileID], to new: [TileID]) {
        defer { highlightTiles = new }
        switch highlight {
        case .tile(let id) where !new.contains(id):
            if let joined = lineup.merged[id], new.contains(joined) {
                moveHighlight(to: .tile(joined))
            } else if let index = old.firstIndex(of: id), !new.isEmpty {
                moveHighlight(to: .tile(new[min(index, new.count - 1)]))
            }
        case .plus where lineup.isFull:
            if let last = new.last { moveHighlight(to: .tile(last)) }
        case let target?:
            moveHighlight(to: target)
        case nil:
            break
        }
    }

    /// Moves the highlight. A menu or sheet that's still closing then puts it
    /// on a tile of the system's choosing, so hold it in place until that's over.
    /// Otherwise let go almost at once, or it fights the viewer's next press.
    private func moveHighlight(to target: Target) {
        settling?.cancel()
        highlight = target
        focus = target
        let closing = overlayClosing.map { $0.duration(to: .now) < .seconds(1) } ?? false
        settling = Task {
            for _ in 0..<(closing ? 10 : 1) {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
                if focus != target { focus = target }
            }
            settling = nil
        }
    }
}

/// No lift or tint: the tile draws its own highlight, and video shouldn't scale.
private struct PlainTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.85 : 1)
    }
}

private extension View {
    func placed(in frame: CGRect) -> some View {
        self.frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
    }
}
