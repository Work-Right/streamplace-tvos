import AVKit
import StreamplaceKit
import SwiftUI

/// One stream: video, who's streaming, and chat.
///
/// - iPhone portrait: video on top, chat below.
/// - iPhone landscape: video only, full screen (chat while the on-TV box is collapsed).
/// - iPad (regular width): video and details on the left, chat on the right.
///
/// When the paired TV is already playing this stream, the phone shows chat
/// only (second-screen mode) unless the viewer asks to watch here too. The
/// "Playing on…" box can be collapsed to a slim bar so chat fills the screen.
struct StreamScreen: View {
    let streamer: ProfileRef
    /// Where a teleport sent this screen, replacing `streamer`.
    @State private var teleportedTo: ProfileRef?
    /// The node the source stream came from: the teleport target lives there too,
    /// even before the TV (if it's the source of that node) reports its new channel.
    @State private var teleportNode: URL?
    /// Set when a teleport fired while the TV played the source and this phone was
    /// chat-only: stay chat-only until the TV switches too, rather than start video.
    @State private var awaitingTVTeleport = false
    /// Whether the TV was showing this stream when last heard from, before any
    /// teleport it may have followed ahead of us.
    @State private var wasOnTV = false
    private var current: ProfileRef { teleportedTo ?? streamer }
    private var nodeURL: URL { teleportNode ?? model.nodeURL(for: current) }
    @Environment(CompanionModel.self) private var model
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var room: ChatRoom?
    @State private var draft = ChatDraft()
    @State private var playback = PlaybackController()
    @State private var webrtc = WebRTCPlayback()
    /// WebRTC (about a second behind live) vs HLS (several seconds).
    @AppStorage("place.stream.lowLatency") private var lowLatency = true
    /// Set when the viewer wants local video even though the TV is playing this stream.
    @State private var watchHereToo = false
    /// Whether the viewer collapsed the "Playing on…" box. Remembered, so someone who
    /// uses the phone for chat gets full-screen chat for every stream on the TV.
    @AppStorage("place.stream.onTVCollapsed") private var onTVCollapsed = false

    var body: some View {
        GeometryReader { geo in
            if vSize == .compact, !chatOnly {
                // iPhone landscape: the video is the whole screen.
                videoArea.ignoresSafeArea()
            } else if hSize == .regular, geo.size.width > geo.size.height {
                // iPad landscape (or a wide window): chat in a column beside the video.
                VStack(spacing: 0) {
                    if chatOnly { onTVBar }
                    HStack(spacing: 0) {
                        if !chatOnly {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 0) {
                                    videoArea
                                    StreamDetails(streamer: current, room: room, isLive: isLive)
                                    offlineStrips
                                }
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            Divider()
                        }
                        // One chat view in both layouts, so collapsing keeps the scroll position.
                        chatArea.frame(width: chatOnly ? nil : min(400, geo.size.width * 0.36))
                    }
                }
            } else {
                VStack(spacing: 0) {
                    if chatOnly {
                        onTVBar
                    } else {
                        videoArea
                        StreamDetails(streamer: current, room: room, isLive: isLive, compact: hSize == .compact)
                        offlineStrips
                        Divider()
                    }
                    chatArea
                }
            }
        }
        .brandBackground()
        .navigationTitle(room?.state.streamer?.name ?? "@\(current.handle)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(vSize == .compact && !chatOnly ? .hidden : .automatic, for: .navigationBar)
        // iPhone: the stream page uses the full height; Back returns to the tabs.
        .toolbar(hSize == .compact || vSize == .compact ? .hidden : .automatic, for: .tabBar)
        .toolbar { toolbar }
        .task(id: current.did) { await run() }
        // The streamer is sending everyone elsewhere: count down, then follow.
        // A teleport to someone this viewer blocked is ignored: they stay put.
        .teleportWatcher(room?.state.activeTeleport.flatMap { model.blockedLocally.contains($0.target) ? nil : $0 },
                         currentDID: room?.state.streamer?.did ?? current.did,
                         api: StreamplaceAPI(nodeURL: nodeURL)) { target in
            if isOnTV, !watchHereToo { awaitingTVTeleport = true }
            teleportNode = room?.api.nodeURL ?? nodeURL
            teleportedTo = target
            // The message being answered is in the chat we're leaving.
            draft.leaveChat()
        }
        .onChange(of: model.companion.nowPlaying) { _, playing in
            if playing?.shows(current.did) == true { awaitingTVTeleport = false }
            noteTVStream()
        }
        .onChange(of: current.did, initial: true) { _, _ in noteTVStream() }
        // If this stream joins or leaves a multiview on the TV, the words come along.
        .onAppear { if isOnTV, draft.text.isEmpty, draft.sending == nil { draft = model.tvChats.draft(for: current.did) } }
        .onChange(of: draft) { _, new in if isOnTV { model.tvChats.remember(new, for: current.did) } }
        // If the TV never follows (it was switched away, or disconnected), stop waiting.
        .task(id: awaitingTVTeleport) {
            guard awaitingTVTeleport else { return }
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { awaitingTVTeleport = false }
        }
        .onChange(of: showsLocalVideo) { _, show in
            if show { startPlayback() } else { stopPlayback() }
        }
        // Turning Low Latency (back) on gives WebRTC a fresh try after it gave up.
        .onChange(of: lowLatency) { _, on in
            if on { webrtc.resetGiveUp() }
        }
        .onChange(of: usesWebRTC) { _, _ in
            if showsLocalVideo, problem != .ended { startPlayback() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            webrtc.returnedToApp()
        }
        .onChange(of: webrtc.closedByViewer) { _, closed in
            if !closed, showsLocalVideo, problem != .ended { startPlayback() }
        }
        .onChange(of: room?.state.isEnded) { old, ended in
            if ended == true {
                playback.markEnded()
                webrtc.markEnded()
            } else if old == true, problem == .ended {
                // Live again: a new livestream record without endedAt.
                startPlayback()
            }
        }
        .onChange(of: room?.state.livestream?.record.title) { _, _ in
            playback.updateMetadata(title: title, subtitle: displayName)
        }
    }

    private func noteTVStream() {
        if model.companion.nowPlaying?.shows(current.did) == true {
            wasOnTV = true
        } else if !teleportTargetOnTV {
            wasOnTV = false
        }
    }

    // MARK: Lifecycle

    /// Opens the chat socket and starts video for as long as the screen is shown.
    private func run() async {
        let did = current.did
        let room = model.makeChatRoom(for: current, nodeURL: nodeURL)
        self.room = room
        room.start()
        #if DEBUG
        room.simulateTeleportIfRequested()
        #endif
        if showsLocalVideo { startPlayback() }
        // Keep the task alive until the view goes away (or a teleport changes the streamer).
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        room.stop()
        // After a teleport the next run has already started the new stream on
        // the same players: only stop them if this screen is still on ours.
        if current.did == did { stopPlayback() }
    }

    private func startPlayback() {
        // The viewer closed Picture in Picture; this runs again when they return.
        if webrtc.closedByViewer { return }
        if !usesWebRTC, webrtc.isPaused {
            // Falling back to HLS while paused in PiP: the window can't move to
            // the other player, and playing would be a surprise. Wait for them.
            webrtc.holdUntilReturn()
            return
        }
        let api = StreamplaceAPI(nodeURL: nodeURL)
        if usesWebRTC {
            playback.stop()
            webrtc.start(api: api, streamer: current.did)
        } else {
            webrtc.stop()
            playback.load(url: api.hlsURL(streamer: current.did), title: title, subtitle: displayName)
        }
    }

    private func stopPlayback() {
        playback.stop()
        webrtc.stop()
    }

    /// WebRTC unless the viewer turned it off, the stream uses B-frames (WebRTC
    /// can't carry them, so upstream forces HLS too), or WebRTC kept failing.
    private var usesWebRTC: Bool {
        lowLatency && room?.state.segmentHasBFrames != true && !webrtc.gaveUp
    }

    private var problem: PlaybackController.Problem? { usesWebRTC ? webrtc.problem : playback.problem }
    private var isPlaying: Bool { usesWebRTC ? webrtc.isPlaying : playback.isPlaying }

    // MARK: Pieces

    private var isOnTV: Bool {
        guard let tv = model.companion.nowPlaying else { return false }
        // The TV may follow a teleport a moment before this screen does. But if it
        // wasn't showing this stream, having the target on too means nothing yet.
        return tv.shows(current.did) || (wasOnTV && teleportTargetOnTV)
    }
    private var teleportTargetOnTV: Bool {
        room?.state.activeTeleport.map { model.companion.nowPlaying?.shows($0.target) == true } ?? false
    }
    private var showsLocalVideo: Bool { !(isOnTV || awaitingTVTeleport) || watchHereToo }
    /// The TV has the video and the viewer collapsed its box: chat fills the screen.
    private var chatOnly: Bool { !showsLocalVideo && onTVCollapsed }
    private var isOffline: Bool { showsLocalVideo && (problem == .offline || problem == .ended) }

    /// Live if the node lists them or our player is playing; offline if the
    /// player says so; otherwise unknown.
    private var isLive: Bool? {
        if isOffline || room?.state.isEnded == true { return false }
        if model.streams.contains(where: { $0.author.did == current.did }) { return true }
        if isOnTV { return true }
        if showsLocalVideo, problem == nil, isPlaying { return true }
        return nil
    }

    private var title: String {
        room?.state.livestream?.record.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
            ?? model.streams.first { $0.author.did == current.did }?.title
            ?? "@\(current.handle)"
    }

    private var displayName: String { room?.state.streamer?.name ?? "@\(current.handle)" }

    @ViewBuilder
    private var videoArea: some View {
        ZStack {
            Color.black
            if showsLocalVideo {
                if usesWebRTC {
                    WebRTCVideoView(playback: webrtc)
                    if !webrtc.isPlaying, problem == nil { ProgressView().tint(.white) }
                } else {
                    PhonePlayerView(player: playback.player)
                }
                if let problem {
                    PlaybackProblemView(problem: problem, streamerName: displayName) { startPlayback() }
                        .padding()
                }
            } else {
                OnTVPlaceholder(tvName: tvName) { watchHereToo = true } collapse: { setCollapsed(true) }
            }
        }
        .aspectRatio(16 / 9, contentMode: vSize == .compact ? .fill : .fit)
        .frame(maxWidth: .infinity)
    }

    private var tvName: String { model.companion.connectedTVName ?? "your TV" }

    private var onTVBar: some View {
        OnTVBar(tvName: tvName, viewers: room?.state.viewerCount, isEnded: room?.state.isEnded == true) { setCollapsed(false) }
    }

    private func setCollapsed(_ collapsed: Bool) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { onTVCollapsed = collapsed }
    }

    @ViewBuilder
    private var offlineStrips: some View {
        if isOffline {
            PastStreamsStrip(did: room?.state.streamer?.did ?? current.did)
            RecommendationsStrip(did: current.did)
        }
    }

    @ViewBuilder
    private var chatArea: some View {
        if let room {
            ChatPanel(streamer: current, room: room, draft: $draft)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            ShareLink(item: StreamplaceAPI(nodeURL: nodeURL).webURL(streamer: current.handle)) {
                Image(systemName: "square.and.arrow.up").accessibilityLabel("Share stream")
            }
            Menu {
                Toggle(isOn: $lowLatency) {
                    Label("Low Latency", systemImage: "bolt")
                    Text(lowLatency ? "WebRTC, about a second behind" : "HLS, several seconds behind")
                }
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel("Playback options")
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
                    Menu {
                        Button("Play on TV", systemImage: "appletv") { model.playOnTV(current) }
                        AddToTVButton(streamer: current)
                    } label: {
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
    /// nil while we don't know yet.
    let isLive: Bool?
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
                        Text("· \(activity)").foregroundStyle(Brand.link)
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
            VStack(alignment: .trailing, spacing: 8) {
                status
                FollowButton(did: room?.state.streamer?.did ?? streamer.did)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, compact ? 8 : 16)
    }

    @ViewBuilder
    private var status: some View {
        switch isLive {
        case true?:
            LiveBadge(viewers: room?.state.viewerCount)
        case false?:
            Text(room?.state.isEnded == true ? "Ended" : "Offline")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.quaternary, in: Capsule())
        case nil:
            ProgressView().controlSize(.small)
        }
    }
}

/// Shown in place of the video while the paired TV plays this stream.
private struct OnTVPlaceholder: View {
    let tvName: String
    let watchHere: () -> Void
    let collapse: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "appletv.fill").font(.largeTitle)
            Text("Playing on \(tvName)").font(.headline)
            HStack(spacing: 12) {
                Button("Watch Here Too", action: watchHere)
                Button("Chat Only", action: collapse)
                    .accessibilityHint("Hides this box so chat fills the screen")
            }
            .buttonStyle(.bordered)
            .tint(.white)
        }
        .foregroundStyle(.white)
        .padding()
    }
}

/// The collapsed `OnTVPlaceholder`: one row above full-screen chat. Tap to expand.
private struct OnTVBar: View {
    let tvName: String
    let viewers: Int?
    let isEnded: Bool
    let expand: () -> Void

    var body: some View {
        Button(action: expand) {
            HStack(spacing: 8) {
                Image(systemName: "appletv.fill").foregroundStyle(Brand.link)
                Text("Playing on \(tvName)").fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                if isEnded {
                    Text("Ended").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                } else {
                    LiveBadge(viewers: viewers)
                }
                Image(systemName: "chevron.down").fontWeight(.semibold).foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .padding(.horizontal)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Brand.link.opacity(0.18))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows stream details and Watch Here Too")
    }
}

/// AVPlayerViewController with Picture in Picture, which keeps playing when
/// the viewer leaves the app. Live streams can't be scrubbed; videos can.
struct PhonePlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    var live = true

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.requiresLinearPlayback = live
        vc.videoGravity = .resizeAspect
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
        vc.requiresLinearPlayback = live
    }
}

extension String {
    var nilIfBlank: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

/// Follow / Following for a streamer. Hidden for your own account and while
/// the follow state is unknown; signed-out viewers are offered sign-in.
struct FollowButton: View {
    let did: String
    @Environment(CompanionModel.self) private var model
    @State private var working = false
    @State private var showSignIn = false
    @State private var error: String?

    var body: some View {
        Group {
            // A handle (e.g. from a deep link) can't be followed until it resolves to a DID.
            if model.me?.did == did || !did.hasPrefix("did:") {
                EmptyView()
            } else if !model.isSignedIn {
                Button("Follow") { showSignIn = true }
                    .brandProminentButton()
            } else if let following = model.isFollowing(did) {
                if following {
                    Button("Following", action: toggle).buttonStyle(.bordered)
                } else {
                    Button("Follow", action: toggle).brandProminentButton()
                }
            }
        }
        .controlSize(.small)
        .disabled(working)
        .task(id: "\(did)|\(model.me?.did ?? "")") { await model.loadFollow(did) }
        .sheet(isPresented: $showSignIn) { SignInView().environment(model) }
        .alert("Couldn't update follow", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func toggle() {
        working = true
        Task {
            defer { working = false }
            do { try await model.toggleFollow(did) } catch { self.error = error.localizedDescription }
        }
    }
}

/// Other streamers the node suggests while this one is offline.
struct RecommendationsStrip: View {
    let did: String
    @Environment(CompanionModel.self) private var model
    @State private var people: [Author] = []

    var body: some View {
        Group {
            if !people.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("While you wait").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            ForEach(people, id: \.did) { person in
                                NavigationLink(value: ProfileRef(did: person.did, handle: person.handle)) {
                                    VStack(spacing: 4) {
                                        AvatarView(url: person.avatar, name: person.name, size: 52)
                                            .overlay(alignment: .bottomTrailing) {
                                                if model.streams.contains(where: { $0.author.did == person.did }) {
                                                    Circle().fill(Brand.live).frame(width: 12, height: 12)
                                                        .overlay(Circle().stroke(.background, lineWidth: 2))
                                                }
                                            }
                                        Text(person.name).font(.caption2).lineLimit(1).frame(width: 72)
                                    }
                                }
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
            guard let recs = try? await model.api.recommendations(for: did) else { return }
            let dids = recs.map(\.did).filter { $0 != did }
            guard !dids.isEmpty, let profiles = try? await model.api.profiles(dids: dids) else { return }
            people = dids.compactMap { profiles[$0] }
        }
    }
}
