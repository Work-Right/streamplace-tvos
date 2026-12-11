import AVKit
import StreamplaceKit
import SwiftUI

/// One stream: video, who's streaming, and chat.
///
/// - iPhone portrait: video on top, chat below.
/// - iPhone landscape: video only, full screen.
/// - iPad (regular width): video and details on the left, chat on the right.
///
/// When the paired TV is already playing this stream, the phone shows chat
/// only (second-screen mode) unless the viewer asks to watch here too.
struct StreamScreen: View {
    let streamer: ProfileRef
    @Environment(CompanionModel.self) private var model
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    @State private var room: ChatRoom?
    @State private var playback = PlaybackController()
    /// Set when the viewer wants local video even though the TV is playing this stream.
    @State private var watchHereToo = false

    var body: some View {
        GeometryReader { geo in
            if vSize == .compact {
                // iPhone landscape: the video is the whole screen.
                videoArea.ignoresSafeArea()
            } else if hSize == .regular, geo.size.width > geo.size.height {
                // iPad landscape (or a wide window): chat in a column beside the video.
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            videoArea
                            StreamDetails(streamer: streamer, room: room)
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    Divider()
                    chatArea.frame(width: min(400, geo.size.width * 0.36))
                }
            } else {
                VStack(spacing: 0) {
                    videoArea
                    StreamDetails(streamer: streamer, room: room, compact: hSize == .compact)
                    Divider()
                    chatArea
                }
            }
        }
        .navigationTitle(room?.state.streamer?.name ?? "@\(streamer.handle)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(vSize == .compact ? .hidden : .automatic, for: .navigationBar)
        // iPhone: the stream page uses the full height; Back returns to the tabs.
        .toolbar(hSize == .compact || vSize == .compact ? .hidden : .automatic, for: .tabBar)
        .toolbar { toolbar }
        .task(id: streamer.did) { await run() }
        .onChange(of: showsLocalVideo) { _, show in
            if show { startPlayback() } else { playback.stop() }
        }
        .onChange(of: room?.state.isEnded) { old, ended in
            if ended == true {
                playback.markEnded()
            } else if old == true, playback.problem == .ended {
                // Live again: a new livestream record without endedAt.
                playback.retry()
            }
        }
        .onChange(of: room?.state.livestream?.record.title) { _, _ in
            playback.updateMetadata(title: title, subtitle: displayName)
        }
    }

    // MARK: Lifecycle

    /// Opens the chat socket and starts video for as long as the screen is shown.
    private func run() async {
        let room = model.makeChatRoom(for: streamer, nodeURL: model.nodeURL(for: streamer))
        self.room = room
        room.start()
        if showsLocalVideo { startPlayback() }
        // Keep the task alive until the view goes away (or the streamer changes).
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        room.stop()
        playback.stop()
    }

    private func startPlayback() {
        let api = StreamplaceAPI(nodeURL: model.nodeURL(for: streamer))
        playback.load(url: api.hlsURL(streamer: streamer.did), title: title, subtitle: displayName)
    }

    // MARK: Pieces

    private var isOnTV: Bool { model.companion.nowPlaying?.streamer.did == streamer.did }
    private var showsLocalVideo: Bool { !isOnTV || watchHereToo }

    private var title: String {
        room?.state.livestream?.record.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
            ?? model.streams.first { $0.author.did == streamer.did }?.title
            ?? "@\(streamer.handle)"
    }

    private var displayName: String { room?.state.streamer?.name ?? "@\(streamer.handle)" }

    @ViewBuilder
    private var videoArea: some View {
        ZStack {
            Color.black
            if showsLocalVideo {
                PhonePlayerView(controller: playback)
                if let problem = playback.problem {
                    PlaybackProblemView(problem: problem, streamerName: displayName) { playback.retry() }
                        .padding()
                }
            } else {
                OnTVPlaceholder(tvName: model.companion.connectedTVName ?? "your TV") { watchHereToo = true }
            }
        }
        .aspectRatio(16 / 9, contentMode: vSize == .compact ? .fill : .fit)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var chatArea: some View {
        if let room {
            ChatPanel(streamer: streamer, room: room)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            ShareLink(item: StreamplaceAPI(nodeURL: model.nodeURL(for: streamer)).webURL(streamer: streamer.handle)) {
                Image(systemName: "square.and.arrow.up").accessibilityLabel("Share stream")
            }
            if model.companion.connectedTVName != nil {
                if isOnTV {
                    Menu {
                        let visible = model.companion.nowPlaying?.chatOverlayVisible ?? false
                        Button(visible ? "Hide Chat on TV" : "Show Chat on TV") { model.setTVChatOverlay(!visible) }
                        if watchHereToo {
                            Button("Stop Watching Here") { watchHereToo = false }
                        } else {
                            Button("Watch Here Too") { watchHereToo = true }
                        }
                        Button("Stop TV Playback", role: .destructive) { model.stopTV() }
                    } label: {
                        Image(systemName: "appletv.fill").accessibilityLabel("TV controls")
                    }
                } else {
                    Button { model.playOnTV(streamer) } label: {
                        Image(systemName: "appletv").accessibilityLabel("Play on TV")
                    }
                }
            }
        }
    }
}

/// Streamer, title and live status under the video.
struct StreamDetails: View {
    let streamer: ProfileRef
    let room: ChatRoom?
    var compact = false

    var body: some View {
        let author = room?.state.streamer
        let record = room?.state.livestream?.record
        HStack(alignment: .top, spacing: 12) {
            AvatarView(url: author?.avatar, name: author?.name ?? streamer.handle, size: compact ? 36 : 48)
            VStack(alignment: .leading, spacing: 3) {
                if let title = record?.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank {
                    Text(title).font(compact ? .subheadline : .headline).fontWeight(.semibold)
                        .lineLimit(compact ? 2 : nil)
                }
                HStack(spacing: 6) {
                    Text(author?.name ?? "@\(streamer.handle)")
                    if let activity = record?.activityText {
                        Text("· \(activity)").foregroundStyle(Brand.accent)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                if !compact, let tags = record?.displayTags, !tags.isEmpty {
                    Text(tags.map { "#\($0)" }.joined(separator: " "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            status
        }
        .padding(.horizontal)
        .padding(.vertical, compact ? 8 : 16)
    }

    @ViewBuilder
    private var status: some View {
        if let room {
            switch room.connection {
            case .live:
                if room.state.isEnded {
                    Text("Ended").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                } else {
                    LiveBadge(viewers: room.state.viewerCount)
                }
            case .connecting, .reconnecting:
                ProgressView().controlSize(.small)
            case .stopped:
                EmptyView()
            }
        }
    }
}

/// Shown in place of the video while the paired TV plays this stream.
private struct OnTVPlaceholder: View {
    let tvName: String
    let watchHere: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "appletv.fill").font(.largeTitle)
            Text("Playing on \(tvName)").font(.headline)
            Button("Watch Here Too", action: watchHere)
                .buttonStyle(.bordered)
                .tint(.white)
        }
        .foregroundStyle(.white)
        .padding()
    }
}

/// AVPlayerViewController with Picture in Picture, which keeps playing when
/// the viewer leaves the app.
struct PhonePlayerView: UIViewControllerRepresentable {
    let controller: PlaybackController

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = controller.player
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.requiresLinearPlayback = true // live: no scrubbing
        vc.videoGravity = .resizeAspect
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== controller.player { vc.player = controller.player }
    }
}

extension String {
    var nilIfBlank: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
