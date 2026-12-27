import StreamplaceKit
import SwiftUI

struct BrowseView: View {
    @Environment(TVAppModel.self) private var model
    @State private var showPairing = false
    @State private var showSettings = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 48), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                header
                content
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 40)
        }
        .background {
            Brand.background
                .overlay { RadialGradient(colors: [Brand.glow, Brand.glow.opacity(0)], center: .topLeading, startRadius: 0, endRadius: 1300) }
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showPairing) { PairingView().environment(model) }
        #if DEBUG
        .onAppear { if UserDefaults.standard.bool(forKey: "SPShowPairing") { showPairing = true } }
        #endif
        .sheet(isPresented: $showSettings) { SettingsView().environment(model) }
        // The player can't open over a sheet. It can be asked to from a phone,
        // or by the Picture in Picture window's full-screen button.
        .onChange(of: model.isWatching) { _, watching in
            guard watching else { return }
            showPairing = false
            showSettings = false
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 20) {
            OxbowMark(size: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text("Oxbow").font(.title2).fontWeight(.bold)
                Text(model.nodeURL.host() ?? model.nodeURL.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            lineupButton
            Button {
                showPairing = true
            } label: {
                Label(pairLabel, systemImage: model.companion.connectedDevices.isEmpty ? "iphone.gen3" : "iphone.gen3.radiowaves.left.and.right")
            }
            Button {
                showSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
    }

    /// Opens the saved multiview. Hold it to take streams out.
    @ViewBuilder
    private var lineupButton: some View {
        let tiles = model.lineup.tiles
        if tiles.count > 1 {
            Button { model.watchMultiview() } label: {
                Label("Watch Multiview (\(tiles.count))", systemImage: "rectangle.grid.2x2.fill")
            }
            .contextMenu { lineupMenu }
        } else if tiles.count == 1 {
            Menu { lineupMenu } label: {
                Label("1 stream in multiview", systemImage: "rectangle.grid.2x2")
            }
        }
    }

    @ViewBuilder
    private var lineupMenu: some View {
        ForEach(model.lineup.tiles) { tile in
            Button("Remove @\(tile.streamer.handle)", systemImage: "minus.circle") { model.removeFromLineup(tile.id) }
        }
        Button("Clear Multiview", systemImage: "trash", role: .destructive) { model.clearLineup() }
    }

    /// The hold menu on a stream's card.
    @ViewBuilder
    private func multiviewMenu(for stream: LivestreamView) -> some View {
        if let tile = model.lineup.tile(streamer: stream.author.did) {
            Button("Remove from Multiview", systemImage: "minus.circle") { model.removeFromLineup(tile.id) }
        } else if model.lineup.isFull {
            Button("Multiview Is Full (\(model.lineup.limit))", systemImage: "rectangle.grid.2x2") {}.disabled(true)
        } else {
            Button("Add to Multiview", systemImage: "plus.rectangle.on.rectangle") { model.addToLineup(stream.author) }
        }
    }

    private var pairLabel: String {
        let n = model.companion.connectedDevices.count
        return n == 0 ? "Pair iPhone or iPad" : (n == 1 ? "1 device connected" : "\(n) devices connected")
    }

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .idle, .loading:
            HStack { Spacer(); ProgressView("Finding live streams…"); Spacer() }
                .padding(.top, 200)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't reach \(model.nodeURL.host() ?? "the server")", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { Task { await model.refresh() } }
                Button("Change Server") { showSettings = true }
            }
            .padding(.top, 120)
        default:
            if model.streams.isEmpty {
                ContentUnavailableView {
                    Label("Nobody's live right now", systemImage: "video.slash")
                } description: {
                    Text("This list refreshes on its own. Check back soon.")
                } actions: {
                    Button("Refresh") { Task { await model.refresh() } }
                }
                .padding(.top, 120)
            } else {
                streamsSection
            }
        }
    }

    private var streamsSection: some View {
        VStack(alignment: .leading, spacing: 56) {
            if let featured = model.streams.first {
                FeaturedStreamCard(stream: featured, avatar: model.avatars[featured.author.did], api: model.api) {
                    model.play(featured.author)
                } menu: {
                    multiviewMenu(for: featured)
                }
            }
            if model.streams.count > 1 {
                VStack(alignment: .leading, spacing: 28) {
                    Text("Live Now").font(.title3).fontWeight(.semibold)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 64) {
                        ForEach(model.streams.dropFirst()) { stream in
                            StreamCard(stream: stream, avatar: model.avatars[stream.author.did], api: model.api) {
                                model.play(stream.author)
                            } menu: {
                                multiviewMenu(for: stream)
                            }
                        }
                    }
                }
            }
        }
        .focusSection()
    }
}

/// Thumbnail with a live badge. Thumbnails refresh every couple of minutes.
struct StreamThumbnail: View {
    let stream: LivestreamView
    let api: StreamplaceAPI

    var body: some View {
        TimelineView(.periodic(from: .now, by: 120)) { context in
            AsyncImage(url: api.thumbnailURL(streamer: stream.author.did, now: context.date)) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    ZStack {
                        LinearGradient(colors: [Brand.glow, Brand.background], startPoint: .topLeading, endPoint: .bottomTrailing)
                        OxbowMark(size: 72, tint: .white.opacity(0.25))
                    }
                }
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .overlay(alignment: .topLeading) {
            LiveBadge(viewers: stream.viewers).padding(14)
        }
        .clipped()
    }
}

struct StreamCard<MenuItems: View>: View {
    let stream: LivestreamView
    let avatar: Author?
    let api: StreamplaceAPI
    let action: () -> Void
    @ViewBuilder let menu: () -> MenuItems

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            card
            caption
        }
    }

    private var card: some View {
        Button(action: action) {
            StreamThumbnail(stream: stream, api: api)
        }
        .buttonStyle(.card)
        .contextMenu { menu() }
        .accessibilityLabel("\(stream.title), \(avatar?.name ?? stream.author.handle), \(stream.viewers) watching")
    }

    /// Sits below the card so focus scaling doesn't clip it.
    private var caption: some View {
        HStack(alignment: .top, spacing: 14) {
            AvatarView(url: avatar?.avatar, name: avatar?.name ?? stream.author.handle, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(stream.title).font(.callout).fontWeight(.semibold).lineLimit(2)
                Text(avatar?.name ?? "@\(stream.author.handle)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let activity = stream.activityLabel {
                    Text(activity).font(.caption2).foregroundStyle(Brand.link).lineLimit(1)
                }
            }
        }
        .padding(.top, 12)
        .accessibilityHidden(true)
    }
}

struct FeaturedStreamCard<MenuItems: View>: View {
    let stream: LivestreamView
    let avatar: Author?
    let api: StreamplaceAPI
    let action: () -> Void
    @ViewBuilder let menu: () -> MenuItems

    var body: some View {
        HStack(alignment: .center, spacing: 56) {
            Button(action: action) {
                StreamThumbnail(stream: stream, api: api)
                    .frame(width: 1040)
            }
            .buttonStyle(.card)
            .contextMenu { menu() }
            .accessibilityLabel("Featured: \(stream.title), \(avatar?.name ?? stream.author.handle)")

            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 16) {
                    AvatarView(url: avatar?.avatar, name: avatar?.name ?? stream.author.handle, size: 72)
                    VStack(alignment: .leading) {
                        Text(avatar?.name ?? stream.author.handle).font(.headline)
                        Text("@\(stream.author.handle)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(stream.title).font(.title3).fontWeight(.bold).lineLimit(3)
                if let activity = stream.activityLabel {
                    Label(activity, systemImage: "sparkles").font(.callout).foregroundStyle(Brand.link)
                }
                if !stream.record.displayTags.isEmpty {
                    Text(stream.record.displayTags.prefix(4).map { "#\($0)" }.joined(separator: "  "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .accessibilityHidden(true)
        }
    }
}
