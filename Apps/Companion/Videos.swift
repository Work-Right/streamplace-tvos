import AVKit
import Combine
import StreamplaceKit
import SwiftUI

extension View {
    /// The pages any tab can push: a streamer (live or offline) or a video.
    func streamplaceDestinations() -> some View {
        navigationDestination(for: ProfileRef.self) { StreamScreen(streamer: $0) }
            .navigationDestination(for: VideoView.self) { VideoScreen(video: $0) }
    }
}

/// Recent videos on the node (or one streamer's), loading more as you scroll.
struct VideoGrid: View {
    var repo: String?
    @Environment(CompanionModel.self) private var model
    @State private var videos: [VideoView] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var error: String?
    @State private var reachedEnd = false
    /// Bumped on every reset so a page from the previous node or repo is dropped.
    @State private var generation = 0

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16)], spacing: 20) {
            ForEach(videos) { video in
                NavigationLink(value: video) { VideoCard(video: video, avatar: model.avatars[video.author.did]) }
                    .buttonStyle(.plain)
                    .onAppear { if video.id == videos.last?.id { Task { await loadMore() } } }
            }
        }
        .padding()
        .overlay {
            if videos.isEmpty {
                if let error {
                    ContentUnavailableView("Couldn't load videos", systemImage: "film", description: Text(error))
                } else if reachedEnd {
                    ContentUnavailableView("No videos yet", systemImage: "film")
                } else {
                    ProgressView().padding(.top, 80)
                }
            }
        }
        .task(id: "\(model.nodeURL)|\(repo ?? "")") {
            generation += 1
            videos = []
            cursor = nil
            reachedEnd = false
            loading = false
            error = nil
            await loadMore()
        }
    }

    private func loadMore() async {
        guard !loading, !reachedEnd else { return }
        let gen = generation
        loading = true
        defer { if gen == generation { loading = false } }
        do {
            let page = try await model.api.videos(repo: repo, cursor: cursor)
            guard gen == generation else { return }
            let known = Set(videos.map(\.id))
            videos += page.videos.filter { !known.contains($0.id) }
            cursor = page.cursor
            reachedEnd = page.cursor == nil || page.videos.isEmpty
            error = nil
            await model.loadAvatars(page.videos.map(\.author.did))
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            if gen == generation { self.error = error.localizedDescription }
        }
    }
}

struct VideoCard: View {
    let video: VideoView
    let avatar: Author?
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: video.thumbnailURL, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFill()
                default: Rectangle().fill(.quaternary).overlay(Image(systemName: "film").foregroundStyle(.secondary))
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .bottomTrailing) {
                if let duration = video.duration {
                    Text(duration.formatted(.time(pattern: duration >= .seconds(3600) ? .hourMinuteSecond : .minuteSecond)))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                        .padding(6)
                }
            }

            if compact {
                Text(video.title).font(.caption).fontWeight(.semibold).lineLimit(2)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    AvatarView(url: avatar?.avatar, name: avatar?.name ?? video.author.handle, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.title).font(.subheadline).fontWeight(.semibold).lineLimit(2)
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        var parts = [avatar?.name ?? "@\(video.author.handle)"]
        if video.views > 0 { parts.append("\(video.views.formatted(.number.notation(.compactName))) views") }
        if let date = video.createdDate { parts.append(date.formatted(.relative(presentation: .named))) }
        return parts.joined(separator: " · ")
    }
}

/// A streamer's recent videos, shown on their page while they're offline.
struct PastStreamsStrip: View {
    let did: String
    @Environment(CompanionModel.self) private var model
    @State private var videos: [VideoView] = []

    var body: some View {
        Group {
            if !videos.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Past streams").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(videos) { video in
                                NavigationLink(value: video) { VideoCard(video: video, avatar: nil, compact: true).frame(width: 180) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
        }
        .task(id: did) {
            guard did.hasPrefix("did:") else { return }
            videos = (try? await model.api.videos(repo: did, limit: 12).videos) ?? []
        }
    }
}

/// Plays a recorded video, with its details and a like button.
struct VideoScreen: View {
    let video: VideoView
    @Environment(CompanionModel.self) private var model
    @State private var player = AVPlayer()
    @State private var likeCount: Int?
    @State private var myLike: StrongRef?
    /// Whether `myLike` reflects the server for the current account; until it
    /// does, liking re-checks first so it can't create a second like.
    @State private var likesKnown = false
    @State private var liking = false
    @State private var showSignIn = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            // Pinned above the details; AVPlayerViewController doesn't render inside a ScrollView.
            ZStack {
                Color.black
                PhonePlayerView(player: player, live: false)
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(video.title).font(.title3.weight(.semibold))
                    Text(meta).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        NavigationLink(value: video.author) {
                            HStack(spacing: 10) {
                                let author = model.avatars[video.author.did]
                                AvatarView(url: author?.avatar, name: author?.name ?? video.author.handle, size: 36)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(author?.name ?? video.author.handle).font(.subheadline.weight(.semibold))
                                    Text("@\(video.author.handle)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        FollowButton(did: video.author.did)
                        likeButton
                    }
                    if let text = video.record.description?.nilIfBlank {
                        Text(text).font(.subheadline)
                    }
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .brandBackground()
        .navigationTitle(video.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showSignIn) { SignInView().environment(model) }
        .task(id: video.uri) {
            let item = AVPlayerItem(url: model.api.videoPlaylistURL(uri: video.uri))
            player.replaceCurrentItem(with: item)
            player.play()
            await model.loadAvatars([video.author.did])
            // Surface a playback failure instead of leaving a black box.
            for await status in item.publisher(for: \.status).values where status == .failed {
                error = item.error?.localizedDescription ?? "This video can't be played."
                break
            }
        }
        .task(id: "\(video.uri)|\(model.me?.did ?? "")") {
            likesKnown = false
            myLike = nil
            await loadLikes()
        }
        .onDisappear { player.pause() }
    }

    private var meta: String {
        var parts: [String] = []
        if video.views > 0 { parts.append("\(video.views.formatted()) views") }
        if let date = video.createdDate { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        if let activity = video.record.activity.flatMap({ $0.name ?? $0.label?.replacingOccurrences(of: "_", with: " ").capitalized }) {
            parts.append(activity)
        }
        return parts.joined(separator: " · ")
    }

    private var likeButton: some View {
        Button {
            guard model.isSignedIn else { showSignIn = true; return }
            Task { await toggleLike() }
        } label: {
            Label("\(likeCount ?? video.likeCount ?? 0)", systemImage: myLike == nil ? "heart" : "heart.fill")
                .monospacedDigit()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(myLike == nil ? nil : Brand.accentText)
        .disabled(liking)
        .accessibilityLabel(myLike == nil ? "Like" : "Unlike")
    }

    private func loadLikes() async {
        let viewer = model.me?.did
        guard let result = try? await model.api.likes(subject: video.uri, viewer: viewer),
              !liking, viewer == model.me?.did else { return }
        likeCount = result.count
        myLike = result.mine
        likesKnown = viewer != nil && result.complete
    }

    private func toggleLike() async {
        guard let client = model.authClient else { return }
        liking = true
        defer { liking = false }
        do {
            if !likesKnown {
                let result = try await model.api.likes(subject: video.uri, viewer: client.did)
                likeCount = result.count
                myLike = result.mine
                // Already liked elsewhere: show it rather than flipping it.
                if result.mine != nil { likesKnown = true; return }
                // Couldn't rule out an existing like: don't risk a second one.
                guard result.complete else {
                    error = "Couldn't check whether you've already liked this video. Try again later."
                    return
                }
                likesKnown = true
            }
            if let mine = myLike {
                try await client.unlike(mine)
                myLike = nil
                likeCount = max(0, (likeCount ?? 1) - 1)
            } else {
                myLike = try await client.like(video.uri)
                likeCount = (likeCount ?? 0) + 1
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
