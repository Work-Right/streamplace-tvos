import AVKit
import StreamplaceKit
import SwiftUI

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

    enum CaptionStyle {
        /// Whatever the viewer chose in the player, at the system's size.
        case standard
        /// On if the stream has any, and enlarged for the small window.
        case pictureInPicture
    }

    let player = AVPlayer()
    var captionStyle = CaptionStyle.standard {
        didSet { if captionStyle != oldValue { applyCaptionStyle() } }
    }
    private(set) var problem: Problem?
    /// True while frames are actually playing (not buffering or paused).
    private(set) var isPlaying = false
    var isMuted: Bool {
        get { player.isMuted }
        set { player.isMuted = newValue }
    }
    private var url: URL?
    private var title = ""
    private var subtitle = ""
    private var statusObservation: NSKeyValueObservation?
    private var failObserver: NSObjectProtocol?
    private var stallObserver: NSObjectProtocol?
    private var retryTask: Task<Void, Never>?
    private var playingObservation: NSKeyValueObservation?
    private var captionTask: Task<Void, Never>?
    /// What the viewer had selected before Picture in Picture turned captions on.
    private var viewerCaptions: (item: AVPlayerItem, option: AVMediaSelectionOption?)?

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        player.preventsDisplaySleepDuringVideoPlayback = true
        playingObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let playing = player.timeControlStatus == .playing
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = playing
                // A retried item that plays means the stream is back: drop a stale
                // "offline"/"failed" so it doesn't sit over live video.
                if playing, let problem = self.problem, problem != .ended { self.problem = nil }
            }
        }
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

    /// Carries on at the live edge if something paused the player. Does nothing
    /// while it's playing, loading, offline or ended.
    func resumeIfPaused() {
        guard problem == nil, player.currentItem != nil, player.timeControlStatus == .paused else { return }
        startItem()
    }

    func stop() {
        retryTask?.cancel()
        retryTask = nil
        statusObservation = nil
        captionTask?.cancel()
        captionTask = nil
        viewerCaptions = nil
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        failObserver = nil
        stallObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        // A stale "offline"/"failed" from the stopped item shouldn't show over
        // whatever plays next (e.g. after switching to WebRTC).
        problem = nil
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
        if captionStyle == .pictureInPicture { applyCaptionStyle() }
        player.play()
    }

    // MARK: Captions

    private func applyCaptionStyle() {
        captionTask?.cancel()
        captionTask = nil
        guard let item = player.currentItem else { return }
        switch captionStyle {
        case .pictureInPicture:
            // The system's own size can't be read from across the room in so small a window.
            let larger = [kCMTextMarkupAttribute_RelativeFontSize as String: 250]
            item.textStyleRules = AVTextStyleRule(textMarkupAttributes: larger).map { [$0] }
            captionTask = Task { [weak self] in await self?.turnOnCaptions(in: item) }
        case .standard:
            item.textStyleRules = nil
            let before = viewerCaptions
            viewerCaptions = nil
            // Nothing was changed if the tracks hadn't loaded yet. After a
            // reload or a switch, the old choice belongs to another item.
            guard let before else { return }
            captionTask = Task {
                guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible), !Task.isCancelled else { return }
                if before.item === item {
                    item.select(before.option, in: group)
                } else {
                    item.selectMediaOptionAutomatically(in: group)
                }
            }
        }
    }

    private func turnOnCaptions(in item: AVPlayerItem) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
              !Task.isCancelled, item === player.currentItem, captionStyle == .pictureInPicture else { return }
        let current = item.currentMediaSelection.selectedMediaOption(in: group)
        viewerCaptions = (item, current)
        guard current == nil else { return }
        let tracks = group.options.map {
            CaptionTrack(language: $0.extendedLanguageTag, isForcedOnly: $0.hasMediaCharacteristic(.containsOnlyForcedSubtitles),
                         isClosedCaption: $0.mediaType == .closedCaption)
        }
        guard let best = CaptionTrack.best(of: tracks, languages: Locale.preferredLanguages) else { return }
        item.select(group.options[best], in: group)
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

struct PlaybackProblemView: View {
    let problem: PlaybackController.Problem
    let streamerName: String
    let retry: () -> Void

    #if os(tvOS)
    private static let iconSize: CGFloat = 64
    private static let padding: CGFloat = 60
    private static let endedHint = "Press Back to find another stream."
    #else
    private static let iconSize: CGFloat = 36
    private static let padding: CGFloat = 24
    private static let endedHint = "You can keep chatting."
    #endif

    var body: some View {
        VStack(spacing: Self.padding / 2.5) {
            switch problem {
            case .offline:
                ProgressView()
                Text("\(streamerName) is offline").font(.title3).fontWeight(.semibold)
                Text("We'll start playing as soon as they're back.").foregroundStyle(.secondary)
            case .ended:
                Image(systemName: "flag.checkered").font(.system(size: Self.iconSize))
                Text("The stream has ended").font(.title3).fontWeight(.semibold)
                Text(Self.endedHint).foregroundStyle(.secondary)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle").font(.system(size: Self.iconSize))
                Text("Playback problem").font(.title3).fontWeight(.semibold)
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try Again", action: retry)
            }
        }
        .padding(Self.padding)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Self.padding / 2))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
