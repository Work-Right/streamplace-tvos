import Foundation
import Observation
import StreamplaceKit

/// One stream being watched: its player, its chat, and what to call it.
///
/// The app model starts and stops sessions. Views only draw them, so moving a
/// stream between full screen, a tile and the normal player never reloads it.
@MainActor
@Observable
final class StreamSession: Identifiable {
    let streamer: ProfileRef
    let room: ChatRoom
    let playback = PlaybackController()
    private let api: StreamplaceAPI
    /// The title from the browse list, until the stream's own record arrives.
    private let listedTitle: String?
    /// Called when the title or status changes.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var wasEnded = false
    /// Stopped while the app is in the background.
    @ObservationIgnored private(set) var isSuspended = false
    @ObservationIgnored private var last: Tracked?

    private struct Tracked: Equatable {
        let title, name: String
        let ended: Bool
        let status: MultiviewSnapshot.Status
    }

    init(streamer: ProfileRef, listedTitle: String?, api: StreamplaceAPI) {
        self.streamer = streamer
        self.listedTitle = listedTitle
        self.api = api
        room = ChatRoom(streamer: streamer.did, api: api)
    }

    /// The streamer's DID once known. A link may have named them by handle.
    var did: String { room.state.streamer?.did ?? streamer.did }

    var title: String {
        room.state.livestream?.record.title?.nilIfBlank ?? listedTitle ?? "@\(streamer.handle)"
    }

    var displayName: String { room.state.streamer?.name ?? "@\(streamer.handle)" }

    var status: MultiviewSnapshot.Status {
        switch playback.problem {
        case .offline: .offline
        case .ended: .ended
        case .failed: .failed
        case nil: playback.isPlaying ? .playing : .loading
        }
    }

    /// Starts the stream, or carries on if it was paused: a tile has no pause.
    func start() {
        guard !running else { return playback.resumeIfPaused() }
        running = true
        room.start()
        playback.load(url: api.hlsURL(streamer: streamer.did), title: title, subtitle: displayName)
        track()
    }

    func stop() {
        running = false
        onChange = nil
        playback.stop()
        room.stop()
    }

    /// Stops the video but keeps the chat, for while the app is in the background.
    func suspend() {
        guard running else { return }
        isSuspended = true
        playback.stop()
    }

    /// Starts the video again at the live edge.
    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        if room.state.isEnded { playback.markEnded() } else { playback.retry() }
    }

    /// Follows the stream's record and player, re-arming after each change.
    private func track() {
        guard running else { return }
        let now = withObservationTracking {
            Tracked(title: title, name: displayName, ended: room.state.isEnded, status: status)
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        // Every chat message lands here too; only these four matter.
        guard now != last else { return }
        last = now
        let ended = now.ended
        playback.updateMetadata(title: now.title, subtitle: now.name)
        if ended, !wasEnded {
            playback.markEnded()
        } else if !ended, wasEnded, playback.problem == .ended {
            // Live again: a new livestream record without endedAt.
            playback.retry()
        }
        wasEnded = ended
        onChange?()
    }
}
