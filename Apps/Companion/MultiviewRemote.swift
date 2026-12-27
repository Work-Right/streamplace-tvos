import StreamplaceKit
import SwiftUI

/// The phone's side of a multiview: a map of the TV to control it with, and the
/// chat of any of its streams.
struct MultiviewRemoteScreen: View {
    @Environment(CompanionModel.self) private var model
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Whether the map is folded away to leave more room for chat. Remembered.
    @AppStorage("place.stream.multiviewCollapsed") private var collapsed = false
    @State private var adding = false
    /// The page's size without the keyboard. An upright iPad with the keyboard up
    /// is wider than what's left above it, and mustn't switch to side by side.
    @State private var pageSize: CGSize?

    private var chats: MultiviewChats { model.tvChats }
    private var connected: Bool { model.companion.nowPlayingIsCurrent }

    var body: some View {
        GeometryReader { geo in
            if let snapshot = chats.snapshot {
                let size = pageSize ?? geo.size
                let wide = size.width > size.height && (hSize == .regular || vSize == .compact)
                let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                // One chat view in every arrangement, so folding the map or
                // turning the phone keeps the keyboard and scroll position.
                layout {
                    Group {
                        if collapsed {
                            if !wide { bar(snapshot) }
                        } else if wide {
                            ScrollView { remote(snapshot) }.scrollBounceBehavior(.basedOnSize)
                                .frame(width: geo.size.width * (hSize == .regular ? 0.58 : 0.48))
                        } else {
                            remote(snapshot).frame(maxWidth: 560)
                        }
                    }
                    Divider()
                    VStack(spacing: 0) {
                        if collapsed, wide { bar(snapshot) }
                        ChatSwitcher()
                        Divider()
                        chat
                    }
                }
            }
        }
        .background {
            Color.clear.ignoresSafeArea(.keyboard)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
        }
        .brandBackground()
        .navigationTitle(model.companion.connectedTVName ?? "Multiview")
        .navigationBarTitleDisplayMode(.inline)
        // iPhone: chat gets the full height; Back returns to the tabs.
        .toolbar(hSize == .compact || vSize == .compact ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Stop TV Playback", systemImage: "stop.fill", role: .destructive) { model.stopTV() }
                        .disabled(!connected)
                } label: {
                    Image(systemName: "appletv.fill").accessibilityLabel("TV controls")
                }
            }
        }
        .sheet(isPresented: $adding) { AddToTVSheet().environment(model) }
    }

    @ViewBuilder
    private var chat: some View {
        if let session = chats.selected {
            @Bindable var session = session
            ChatPanel(streamer: session.streamer, room: session.room, draft: $session.draft)
                .id("\(session.id)|\(session.streamer.did)")
                .onAppear { session.markSeen() }
                .onChange(of: session.room.messages.last?.id) { _, _ in session.markSeen() }
        }
    }

    private func setCollapsed(_ value: Bool) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { collapsed = value }
    }

    private func name(_ tile: MultiviewSnapshot.Tile) -> String { model.name(of: tile) }

    // MARK: The map and its controls

    private func remote(_ snapshot: MultiviewSnapshot) -> some View {
        VStack(spacing: 10) {
            if !connected { reconnecting }
            TVMap(snapshot: snapshot) { adding = true }
                .disabled(!connected)
                .opacity(connected ? 1 : 0.5)
            HStack(spacing: 12) {
                Picker("Layout", selection: Binding(get: { snapshot.layout }, set: { model.multiview(.setLayout($0)) })) {
                    Image(systemName: "rectangle.grid.2x2").accessibilityLabel("Same size").tag(MultiviewLayout.grid)
                    Image(systemName: "rectangle.bottomthird.inset.filled").accessibilityLabel("Others below").tag(MultiviewLayout.stripBelow)
                    Image(systemName: "rectangle.topthird.inset.filled").accessibilityLabel("Others above").tag(MultiviewLayout.stripAbove)
                }
                .pickerStyle(.segmented)
                .disabled(!connected)
                Button { model.multiview(.setChat(visible: !snapshot.chatVisible)) } label: {
                    Image(systemName: snapshot.chatVisible ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
                        .frame(minWidth: 32, minHeight: 28)
                }
                .accessibilityLabel(snapshot.chatVisible ? "Hide chat on TV" : "Show chat on TV")
                .disabled(!connected)
                if snapshot.fullScreen != nil {
                    Button { model.multiview(.exitFullScreen) } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left").frame(minWidth: 32, minHeight: 28)
                    }
                    .accessibilityLabel("Back to multiview on TV")
                    .disabled(!connected)
                }
                Button { setCollapsed(true) } label: {
                    Image(systemName: "chevron.up").frame(minWidth: 32, minHeight: 28)
                }
                .accessibilityLabel("Hide TV controls")
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private var reconnecting: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Reconnecting to TV…")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    /// The map folded down to one line.
    private func bar(_ snapshot: MultiviewSnapshot) -> some View {
        Button { setCollapsed(false) } label: {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.grid.2x2.fill").foregroundStyle(Brand.link)
                if connected {
                    Text("\(snapshot.tiles.count) streams on TV").fontWeight(.semibold)
                    if let id = snapshot.audible, let tile = snapshot.tiles.first(where: { $0.id == id }) {
                        Label(name(tile), systemImage: "speaker.wave.2.fill").foregroundStyle(.secondary)
                    }
                } else {
                    reconnecting
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.down").fontWeight(.semibold).foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .lineLimit(1)
            .padding(.horizontal)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Brand.link.opacity(0.18))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows the TV controls")
    }
}

/// The TV's screen in miniature. Tap a stream to hear it, or tap the one you
/// hear to mute it; touch and hold for more.
private struct TVMap: View {
    let snapshot: MultiviewSnapshot
    let add: () -> Void
    @Environment(CompanionModel.self) private var model

    var body: some View {
        GeometryReader { geo in
            // The TV's proportions: its chat column is 520 of 1920 points.
            let frames = MultiviewGeometry.frames(in: geo.size, count: snapshot.tiles.count, layout: snapshot.layout, limit: snapshot.limit,
                                                  chatWidth: snapshot.chatVisible ? geo.size.width * 520 / 1920 : 0,
                                                  spacing: geo.size.width / 120)
            ZStack(alignment: .topLeading) {
                ForEach(snapshot.tiles) { tile in
                    if let index = snapshot.tiles.firstIndex(of: tile), frames.tiles.indices.contains(index) {
                        tileMenu(tile).accessibilityIdentifier("map-\(index + 1)").placed(in: frames.tiles[index])
                    }
                }
                if let plus = frames.plus {
                    Button(action: add) {
                        RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.12))
                            .overlay { Image(systemName: "plus").foregroundStyle(.white) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add a stream")
                    .accessibilityIdentifier("map-plus")
                    .placed(in: plus)
                }
                if let chat = frames.chat {
                    RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.08))
                        .overlay { Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(.white.opacity(0.5)) }
                        .placed(in: chat)
                        .accessibilityHidden(true)
                }
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .padding(6)
        .background(.black, in: RoundedRectangle(cornerRadius: 12))
        .animation(.snappy(duration: 0.3), value: snapshot)
    }

    private func tileMenu(_ tile: MultiviewSnapshot.Tile) -> some View {
        let audible = snapshot.audible == tile.id
        return Menu {
            Section(model.name(of: tile)) {
                if snapshot.fullScreen == tile.id {
                    Button("Back to Multiview", systemImage: "rectangle.grid.2x2") { model.multiview(.exitFullScreen) }
                } else {
                    Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { model.multiview(.fullScreen(tile: tile.id)) }
                }
                if snapshot.layout == .grid || snapshot.tiles.first?.id != tile.id {
                    Button("Make Big", systemImage: "rectangle.inset.filled") { model.multiview(.makeBig(tile: tile.id)) }
                }
                Button("Open Chat", systemImage: "bubble.left.and.bubble.right") { model.tvChats.select(tile.id) }
                Button("Remove", systemImage: "minus.circle", role: .destructive) { model.multiview(.remove(tile: tile.id)) }
            }
        } label: {
            picture(tile, audible: audible)
        } primaryAction: {
            model.multiview(audible ? .mute : .hear(tile: tile.id))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.name(of: tile))
        .accessibilityValue(audible ? "Playing sound" : "Muted")
        .accessibilityHint(audible ? "Mutes it" : "Switches the sound to it")
    }

    private func picture(_ tile: MultiviewSnapshot.Tile, audible: Bool) -> some View {
        Color.gray.opacity(0.3)
            .overlay {
                AsyncImage(url: model.api.thumbnailURL(streamer: tile.streamer.did)) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
            }
            .overlay {
                if let problem = problem(tile.status) {
                    Text(problem).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.65))
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if audible { Image(systemName: "speaker.wave.2.fill") }
                    Text(model.name(of: tile)).lineLimit(1)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(audible ? Brand.onAccent : .white)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(audible ? AnyShapeStyle(Brand.sky) : AnyShapeStyle(.black.opacity(0.6)), in: Capsule())
                .padding(4)
            }
            .overlay(alignment: .topTrailing) {
                if snapshot.fullScreen == tile.id {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption2.weight(.bold)).foregroundStyle(.white)
                        .padding(5).background(.black.opacity(0.6), in: Circle()).padding(4)
                        .accessibilityLabel("Full screen on TV")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Brand.sky, lineWidth: audible ? 2 : 0) }
            .contentShape(Rectangle())
    }

    private func problem(_ status: MultiviewSnapshot.Status) -> String? {
        switch status {
        case .offline: "Offline"
        case .ended: "Ended"
        case .failed: "Can't play"
        case .loading, .playing, .unknown: nil
        }
    }
}

/// One button per stream in the multiview. Choosing a chat doesn't touch the TV.
private struct ChatSwitcher: View {
    @Environment(CompanionModel.self) private var model

    var body: some View {
        let chats = model.tvChats
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(chats.sessions.enumerated()), id: \.element.id) { index, session in
                        chip(session, selected: chats.selectedID == session.id,
                             audible: chats.snapshot?.audible == session.id)
                            .accessibilityIdentifier("chat-\(index + 1)")
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
            }
            .onChange(of: chats.selectedID) { _, id in
                if let id { withAnimation { proxy.scrollTo(id) } }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chip(_ session: MultiviewChats.Session, selected: Bool, audible: Bool) -> some View {
        let unread = selected ? 0 : session.unread(excluding: model.blockedLocally)
        let author = session.room.state.streamer ?? model.avatars[session.streamer.did]
        let name = author?.name ?? "@\(session.streamer.handle)"
        return Button { model.tvChats.select(session.id) } label: {
            HStack(spacing: 6) {
                AvatarView(url: author?.avatar, name: name, size: 22)
                Text(name).lineLimit(1).frame(maxWidth: 140).fixedSize()
                if audible { Image(systemName: "speaker.wave.2.fill").font(.caption2) }
                if unread > 0 {
                    Text(unread > 99 ? "99+" : "\(unread)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(Brand.onAccent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Brand.live, in: Capsule())
                }
            }
            .font(.subheadline.weight(selected ? .semibold : .regular))
            .padding(.leading, 6).padding(.trailing, 12)
            .frame(minHeight: 36)
            .background(selected ? AnyShapeStyle(Brand.link.opacity(0.25)) : AnyShapeStyle(.quaternary), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) chat\(audible ? ", playing sound on TV" : "")\(unread > 0 ? ", \(unread) unread" : "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Live streams the TV isn't showing yet.
private struct AddToTVSheet: View {
    @Environment(CompanionModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let streams = model.streams.filter { model.companion.nowPlaying?.shows($0.author.did) != true }
        NavigationStack {
            List(streams) { stream in
                Button {
                    model.multiview(.add(streamer: stream.author))
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        AsyncImage(url: model.api.thumbnailURL(streamer: stream.author.did)) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.3) }
                            .frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stream.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text(model.avatars[stream.author.did]?.name ?? "@\(stream.author.handle)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Brand.surface)
            }
            .brandBackground()
            .overlay {
                if streams.isEmpty {
                    ContentUnavailableView("Nobody else is live right now", systemImage: "video.slash")
                }
            }
            .navigationTitle("Add to TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await model.refreshStreams() }
        }
    }
}

private extension View {
    func placed(in frame: CGRect) -> some View {
        self.frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
    }
}

/// "Add to TV", for menus. Hidden unless the TV supports it and isn't already
/// showing this stream.
struct AddToTVButton: View {
    let streamer: ProfileRef
    @Environment(CompanionModel.self) private var model

    var body: some View {
        let playing = model.companion.nowPlaying
        if model.companion.supportsMultiview, playing?.shows(streamer.did) != true, streamer.did.hasPrefix("did:") {
            let room = playing?.canAddStream ?? true
            Button { model.multiview(.add(streamer: streamer)) } label: {
                // Over another app the TV can't open a multiview, only keep it for later.
                let add = playing?.overAnotherApp == true ? "Save for TV Multiview" : "Add to TV"
                Label(room ? add : "TV Multiview Is Full", systemImage: "plus.rectangle.on.rectangle")
            }
            .disabled(!room)
        }
    }
}
