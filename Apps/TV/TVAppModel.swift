import Foundation
import Observation
import StreamplaceKit
import UIKit

/// App-wide state for the TV: what's live, what's playing, and the companion link.
@MainActor
@Observable
final class TVAppModel {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var nodeURL: URL
    private(set) var api: StreamplaceAPI
    private(set) var streams: [LivestreamView] = []
    private(set) var avatars: [String: Author] = [:]
    private(set) var loadState: LoadState = .idle
    private(set) var lastRefreshed: Date?

    /// The streamer being watched, if any. Setting it presents the player.
    var playing: ProfileRef?
    var chatOverlayVisible = true
    private(set) var chatRoom: ChatRoom?

    let companion: CompanionServer
    private var refreshTask: Task<Void, Never>?

    init() {
        let node = NodeSettings.current
        nodeURL = node
        api = StreamplaceAPI(nodeURL: node)
        companion = CompanionServer(tvID: Self.stableTVID(), tvName: Self.tvName(), nodeURL: node)
        companion.onCommand = { [weak self] command in self?.handle(command) }
    }

    // MARK: Lifecycle

    func start() {
        companion.start()
        startAutoRefresh()
        #if DEBUG
        // Launch arguments for driving the simulator without a remote:
        //   -SPAutoplay <did-or-handle>   start watching immediately
        if let target = UserDefaults.standard.string(forKey: "SPAutoplay"), playing == nil {
            UserDefaults.standard.removeObject(forKey: "SPAutoplay")
            play(ProfileRef(did: target, handle: target))
        }
        #endif
    }

    func suspend() {
        refreshTask?.cancel()
        refreshTask = nil
        // Sockets don't survive suspension on tvOS; close cleanly and reopen on resume.
        companion.stop()
    }

    private func startAutoRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func refresh() async {
        if streams.isEmpty { loadState = .loading }
        do {
            let live = try await api.liveUsers(limit: 60)
            streams = live
            loadState = .loaded
            lastRefreshed = Date()
            let missing = live.map(\.author.did).filter { avatars[$0] == nil }
            if !missing.isEmpty, let profiles = try? await api.profiles(dids: missing) {
                avatars.merge(profiles) { _, new in new }
            }
        } catch is CancellationError {
            return
        } catch {
            // Keep showing the last good list; only surface the error if we have nothing.
            if streams.isEmpty { loadState = .failed(error.localizedDescription) }
        }
    }

    func setNode(_ url: URL) {
        guard url != nodeURL else { return }
        stopPlayback()
        NodeSettings.current = url
        nodeURL = url
        api = StreamplaceAPI(nodeURL: url)
        companion.updateNodeURL(url)
        streams = []
        avatars = [:]
        loadState = .idle
        startAutoRefresh()
    }

    // MARK: Playback

    func play(_ streamer: ProfileRef) {
        if playing?.did != streamer.did {
            chatRoom?.stop()
            let room = ChatRoom(streamer: streamer.did, api: api)
            room.start()
            #if DEBUG
            room.simulateTeleportIfRequested()
            #endif
            chatRoom = room
        }
        playing = streamer
        publishNowPlaying()
    }

    func stopPlayback() {
        chatRoom?.stop()
        chatRoom = nil
        playing = nil
        publishNowPlaying()
    }

    func setChatOverlay(_ visible: Bool) {
        chatOverlayVisible = visible
        publishNowPlaying()
    }

    func title(for streamer: ProfileRef) -> String {
        chatRoom?.state.livestream?.record.title?.nilIfBlank
            ?? streams.first { $0.author.did == streamer.did }?.title
            ?? "@\(streamer.handle)"
    }

    func publishNowPlaying() {
        guard let p = playing else { return companion.publish(nil) }
        companion.publish(.init(streamer: p, title: title(for: p), nodeURL: nodeURL, chatOverlayVisible: chatOverlayVisible))
    }

    private func handle(_ command: CompanionServer.Command) {
        switch command {
        case .play(let streamer): play(streamer)
        case .stop: stopPlayback()
        case .setChatOverlay(let visible): setChatOverlay(visible)
        }
    }

    // MARK: Identity

    /// A per-install ID for this TV, so phones recognise it across renames.
    private static func stableTVID() -> String {
        let key = "place.stream.tvID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    private static let tvNameKey = "place.stream.tvName"

    /// The name phones see: the one chosen in Settings, else the device name.
    /// (Without Apple's user-assigned-device-name entitlement, tvOS reports the
    /// generic "Apple TV", which is why a room name is worth setting.)
    private static func tvName() -> String {
        if let saved = UserDefaults.standard.string(forKey: tvNameKey),
           let name = CompanionServer.sanitizedName(saved) { return name }
        let name = UIDevice.current.name
        return name.isEmpty ? "Apple TV" : name
    }

    /// Whether the user picked a name (vs. the device default).
    var hasCustomTVName: Bool { UserDefaults.standard.string(forKey: Self.tvNameKey) != nil }

    /// Renames this TV for phones. Returns false for an empty name.
    @discardableResult
    func setTVName(_ raw: String) -> Bool {
        guard let name = CompanionServer.sanitizedName(raw), companion.rename(name) else { return false }
        UserDefaults.standard.set(name, forKey: Self.tvNameKey)
        publishNowPlaying()
        return true
    }

    func resetTVName() {
        UserDefaults.standard.removeObject(forKey: Self.tvNameKey)
        companion.rename(Self.tvName())
    }
}

extension String {
    var nilIfBlank: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
