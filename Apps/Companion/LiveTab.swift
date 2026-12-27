import StreamplaceKit
import SwiftUI

/// Who's live right now, as a grid of thumbnails. Tap one to watch.
struct LiveTab: View {
    enum Section: String, CaseIterable { case live = "Live", videos = "Videos" }

    @Environment(CompanionModel.self) private var model
    @Binding var path: NavigationPath
    @State private var section = Section.live

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                Picker("Show", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                if section == .videos {
                    VideoGrid()
                } else {
                    liveGrid
                }
            }
            .refreshable { await model.refreshStreams() }
            .task(id: model.nodeURL) {
                while !Task.isCancelled {
                    await model.refreshStreams()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
            .brandBackground()
            .navigationTitle(section.rawValue)
            #if DEBUG
            // -SPSection videos: start on Videos. -SPOpenVideo latest|<at-uri>: open a video.
            .task {
                if UserDefaults.standard.string(forKey: "SPSection") == "videos" { section = .videos }
                if let target = UserDefaults.standard.string(forKey: "SPOpenVideo"),
                   let page = try? await model.api.videos(limit: 24),
                   let video = page.videos.first(where: { $0.uri == target }) ?? page.videos.first {
                    path.append(video)
                }
            }
            #endif
            .streamplaceDestinations()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if let tv = model.companion.connectedTVName {
                        Label(tv, systemImage: "appletv.fill")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(Brand.link)
                            .accessibilityLabel("Connected to \(tv)")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var liveGrid: some View {
        if model.streams.isEmpty {
            emptyState.padding(.top, 80)
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 20) {
            ForEach(model.streams) { stream in
                NavigationLink(value: stream.author) {
                    StreamCard(stream: stream, avatar: model.avatars[stream.author.did],
                               thumbnail: model.api.thumbnailURL(streamer: stream.author.did),
                               isOnTV: model.companion.nowPlaying?.shows(stream.author.did) == true)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if model.companion.connectedTVName != nil {
                        Button { model.playOnTV(stream.author) } label: {
                            Label("Play on TV", systemImage: "appletv.fill")
                        }
                        AddToTVButton(streamer: stream.author)
                    }
                    ShareLink(item: model.api.webURL(streamer: stream.author.handle))
                }
            }
        }
        .padding()
    }

    @ViewBuilder
    private var emptyState: some View {
        if let error = model.browseError {
            ContentUnavailableView {
                Label("Can't reach \(model.nodeURL.host() ?? "the server")", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { Task { await model.refreshStreams() } }
            }
        } else {
            VStack(spacing: 12) {
                ProgressView()
                Text("Finding live streams…").foregroundStyle(.secondary)
            }
        }
    }
}

struct StreamCard: View {
    let stream: LivestreamView
    let avatar: Author?
    let thumbnail: URL
    let isOnTV: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AsyncImage(url: thumbnail, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFill()
                default: Rectangle().fill(.quaternary)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topLeading) {
                LiveBadge(viewers: stream.viewers).padding(8)
            }
            .overlay(alignment: .topTrailing) {
                if isOnTV {
                    Label("On TV", systemImage: "appletv.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(8)
                }
            }

            HStack(alignment: .top, spacing: 10) {
                AvatarView(url: avatar?.avatar, name: avatar?.name ?? stream.author.handle, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stream.title).font(.subheadline).fontWeight(.semibold).lineLimit(2)
                    HStack(spacing: 6) {
                        Text(avatar?.name ?? "@\(stream.author.handle)")
                        if let activity = stream.activityLabel {
                            Text("· \(activity)").foregroundStyle(Brand.link)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
