import AVKit
import StreamplaceKit
import SwiftUI

/// Full-screen live playback with an optional chat panel.
struct PlayerScreen: View {
    let streamer: ProfileRef
    @Environment(TVAppModel.self) private var model
    @State private var playback = PlaybackController()

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LivePlayerView(controller: playback, chatVisible: model.chatOverlayVisible) {
                model.setChatOverlay(!model.chatOverlayVisible)
            }
            .ignoresSafeArea()

            if model.chatOverlayVisible, let room = model.chatRoom {
                ChatOverlay(room: room, pairedDevices: model.companion.connectedDevices.count)
                    .frame(width: 560)
                    .padding(.top, 60)
                    .padding(.trailing, 60)
                    .padding(.bottom, 220) // stay clear of the transport bar
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .allowsHitTesting(false) // chat is read-only on TV; focus stays on the player
            }

            if let problem = playback.problem {
                PlaybackProblemView(problem: problem, streamerName: displayName) {
                    playback.retry()
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.chatOverlayVisible)
        .background(.black)
        .onAppear {
            playback.load(url: model.api.hlsURL(streamer: streamer.did), title: model.title(for: streamer), subtitle: displayName)
        }
        .onChange(of: streamer) { _, new in
            playback.load(url: model.api.hlsURL(streamer: new.did), title: model.title(for: new), subtitle: "@\(new.handle)")
        }
        .onChange(of: model.chatRoom?.state.livestream?.record.title) { _, _ in
            playback.updateMetadata(title: model.title(for: streamer), subtitle: displayName)
            model.publishNowPlaying()
        }
        .onChange(of: model.chatRoom?.state.isEnded, initial: true) { old, ended in
            if ended == true {
                playback.markEnded()
            } else if old == true, playback.problem == .ended {
                // The streamer went live again (new livestream record without endedAt).
                playback.retry()
            }
        }
        .onDisappear { playback.stop() }
    }

    private var displayName: String {
        model.chatRoom?.state.streamer?.name ?? "@\(streamer.handle)"
    }
}

// MARK: - Playback

/// Owns the AVPlayer, watches for failures, and retries while the stream is offline.
@MainActor
@Observable
final class PlaybackController {
    enum Problem: Equatable {
        case offline
        case ended
        case failed(String)
    }

    let player = AVPlayer()
    private(set) var problem: Problem?
    private var url: URL?
    private var title = ""
    private var subtitle = ""
    private var statusObservation: NSKeyValueObservation?
    private var failObserver: NSObjectProtocol?
    private var stallObserver: NSObjectProtocol?
    private var retryTask: Task<Void, Never>?

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        player.preventsDisplaySleepDuringVideoPlayback = true
    }

    func load(url: URL, title: String, subtitle: String) {
        self.url = url
        self.title = title
        self.subtitle = subtitle
        problem = nil
        startItem()
    }

    func retry() {
        problem = nil
        startItem()
    }

    func stop() {
        retryTask?.cancel()
        statusObservation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    func markEnded() {
        problem = .ended
        retryTask?.cancel()
        player.pause()
    }

    func updateMetadata(title: String, subtitle: String) {
        self.title = title
        self.subtitle = subtitle
        player.currentItem?.externalMetadata = metadata()
    }

    private func startItem() {
        guard let url else { return }
        retryTask?.cancel()
        let item = AVPlayerItem(url: url)
        // Live edge: keep a few seconds of buffer rather than chasing zero latency.
        item.preferredForwardBufferDuration = 4
        item.externalMetadata = metadata()
        observe(item)
        player.replaceCurrentItem(with: item)
        player.play()
    }

    private func metadata() -> [AVMetadataItem] {
        func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let m = AVMutableMetadataItem()
            m.identifier = id
            m.value = value as NSString
            m.extendedLanguageTag = "und"
            return m.copy() as! AVMetadataItem
        }
        return [item(.commonIdentifierTitle, title), item(.iTunesMetadataTrackSubTitle, subtitle)]
    }

    private func observe(_ item: AVPlayerItem) {
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let error = item.error
            Task { @MainActor in
                guard let self, item === self.player.currentItem else { return }
                if status == .failed { self.handleFailure(error) }
            }
        }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        failObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated { self?.handleFailure(error) }
        }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        stallObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // A stall on a live stream usually means the broadcaster dropped.
                // Give AVPlayer a moment, then restart at the live edge.
                self?.scheduleRetry(after: 8, showOffline: false)
            }
        }
    }

    private func handleFailure(_ error: Error?) {
        guard problem != .ended else { return }
        let ns = error as NSError?
        // A 404 from getLivePlaylist means "not live"; keep retrying quietly.
        let isNotLive = ns.map { e in
            e.domain == NSURLErrorDomain && e.code == NSURLErrorFileDoesNotExist
                || (e.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == -12938 // HTTP 404 from CoreMedia
                || e.code == -12938
        } ?? false
        if isNotLive {
            problem = .offline
            scheduleRetry(after: 10, showOffline: true)
        } else {
            problem = .failed(error?.localizedDescription ?? "Playback stopped unexpectedly.")
            scheduleRetry(after: 15, showOffline: false)
        }
    }

    private func scheduleRetry(after seconds: Double, showOffline: Bool) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, self.problem != .ended else { return }
            if self.problem != nil || self.player.timeControlStatus != .playing {
                self.startItem()
                if !showOffline { self.problem = nil }
            }
        }
    }
}

/// AVPlayerViewController for native tvOS transport controls, the info
/// panel, and Siri Remote gestures. Adds a "Chat" toggle to the transport bar.
struct LivePlayerView: UIViewControllerRepresentable {
    let controller: PlaybackController
    let chatVisible: Bool
    let toggleChat: () -> Void

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = controller.player
        vc.requiresLinearPlayback = false
        vc.transportBarCustomMenuItems = [chatAction()]
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== controller.player { vc.player = controller.player }
        vc.transportBarCustomMenuItems = [chatAction()]
    }

    private func chatAction() -> UIAction {
        UIAction(title: chatVisible ? "Hide Chat" : "Show Chat",
                 image: UIImage(systemName: chatVisible ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")) { _ in
            toggleChat()
        }
    }
}

struct PlaybackProblemView: View {
    let problem: PlaybackController.Problem
    let streamerName: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            switch problem {
            case .offline:
                ProgressView()
                Text("\(streamerName) is offline").font(.title3).fontWeight(.semibold)
                Text("We'll start playing as soon as they're back.").foregroundStyle(.secondary)
            case .ended:
                Image(systemName: "flag.checkered").font(.system(size: 64))
                Text("The stream has ended").font(.title3).fontWeight(.semibold)
                Text("Press Back to find another stream.").foregroundStyle(.secondary)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle").font(.system(size: 64))
                Text("Playback problem").font(.title3).fontWeight(.semibold)
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try Again", action: retry)
            }
        }
        .padding(60)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 32))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
