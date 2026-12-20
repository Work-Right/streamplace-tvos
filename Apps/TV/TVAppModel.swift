import AVFoundation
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

    enum Mode {
        case idle
        case single(StreamSession)
        /// Playing in the small window, over Browse or another app.
        case pictureInPicture(StreamSession)
        case multiview
    }

    private(set) var mode = Mode.idle
    /// The streams in the multiview. Kept while nothing plays, until it's
    /// cleared, the server changes or the app quits.
    private(set) var lineup = MultiviewState(limit: TVModel.tileLimit, layout: TVAppModel.savedLayout())
    /// The running players, by tile. Empty unless a multiview is showing.
    private(set) var sessions: [TileID: StreamSession] = [:]
    /// Chat beside a single stream.
    private(set) var chatOverlayVisible = true
    /// Chat beside a multiview, kept apart so one never changes the other.
    private(set) var multiviewChatVisible = false
    private var suspended = false
    private var isBackground = false
    let pip = PictureInPicture()
    /// The teleport the Picture in Picture window is waiting on.
    private var pipTeleport: (teleport: Teleport, task: Task<Void, Never>)?
    /// Whose teleport left a multiview with the one stream now playing.
    private var teleportedFrom: String?

    /// Whether something plays full screen.
    var isWatching: Bool {
        switch mode {
        case .idle, .pictureInPicture: false
        case .single, .multiview: true
        }
    }
    private var isPictureInPicture: Bool { if case .pictureInPicture = mode { true } else { false } }
    var isMultiview: Bool { if case .multiview = mode { true } else { false } }
    /// The one stream playing, full screen or in Picture in Picture.
    private var single: StreamSession? {
        switch mode {
        case .single(let s), .pictureInPicture(let s): s
        case .idle, .multiview: nil
        }
    }

    let companion: CompanionServer
    private var refreshTask: Task<Void, Never>?

    init() {
        let node = NodeSettings.current
        nodeURL = node
        api = StreamplaceAPI(nodeURL: node)
        companion = CompanionServer(tvID: Self.stableTVID(), tvName: Self.tvName(), nodeURL: node)
        companion.onCommand = { [weak self] command in self?.handle(command) }
        pip.onStart = { [weak self] player in self?.pictureInPictureStarted(player) }
        pip.onRestore = { [weak self] in self?.restoreFromPictureInPicture() }
        pip.onClose = { [weak self] in self?.stopPlayback() }
    }

    // MARK: Lifecycle

    func start() {
        isBackground = false
        if !isPictureInPicture { Self.setAudio(mixing: false) }
        companion.start()
        if isPictureInPicture { publishNowPlaying() }
        startAutoRefresh()
        if suspended {
            suspended = false
            for s in sessions.values { s.resume() }
            single?.resume() // a teleport can leave one stream while in the background
        }
        #if DEBUG
        // Launch arguments for driving the simulator without a remote:
        //   -SPAutoplay <did-or-handle>   start watching immediately
        if let target = UserDefaults.standard.string(forKey: "SPAutoplay"), !isWatching {
            UserDefaults.standard.removeObject(forKey: "SPAutoplay")
            play(ProfileRef(did: target, handle: target))
            single?.room.simulateTeleportIfRequested()
        }
        startDebugMultiview()
        #endif
    }

    func suspend() {
        isBackground = true
        refreshTask?.cancel()
        refreshTask = nil
        // Picture in Picture keeps the app running, and the phone is its remote.
        if isPictureInPicture { return publishNowPlaying() }
        // Sockets don't survive suspension on tvOS; close cleanly and reopen on resume.
        companion.stop()
        // Several video layers can't play in the background; they reload live on resume.
        if isMultiview {
            suspended = true
            for s in sessions.values { s.suspend() }
        }
    }

    #if DEBUG
    /// `-SPMultiview <did,did,…>` opens a multiview, optionally with
    /// `-SPMultiviewLayout grid|stripBelow|stripAbove`, `-SPMultiviewFull <n>`,
    /// `-SPMultiviewChat YES` and `-SPFakeTeleportTile <n>` (tiles count from 1).
    private func startDebugMultiview() {
        let defaults = UserDefaults.standard
        guard !isWatching, !didStartDebugMultiview, let list = defaults.string(forKey: "SPMultiview") else { return }
        didStartDebugMultiview = true
        for did in list.split(separator: ",").map(String.init) { lineup.add(ProfileRef(did: did, handle: did)) }
        if let layout = defaults.string(forKey: "SPMultiviewLayout").flatMap(MultiviewLayout.init) { lineup.setLayout(layout) }
        multiviewChatVisible = defaults.bool(forKey: "SPMultiviewChat")
        func tile(_ key: String) -> TileID? {
            let n = defaults.integer(forKey: key)
            return lineup.tiles.indices.contains(n - 1) ? lineup.tiles[n - 1].id : nil
        }
        if let id = tile("SPMultiviewFull") { lineup.enterFullScreen(id) }
        watchMultiview()
        if let id = tile("SPFakeTeleportTile") { sessions[id]?.room.simulateTeleportIfRequested() }
    }

    private var didStartDebugMultiview = false
    #endif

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
        lineup.clear() // those streams live on the old server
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

    /// Plays one stream on its own. A saved lineup stays as it is.
    func play(_ streamer: ProfileRef, fromPhone: Bool = false) {
        if isPictureInPicture {
            // Over another app, a phone can't bring us to the front. A link
            // can, and may get here before we hear that we're active.
            if fromPhone, isBackground { return switchPictureInPicture(to: streamer) }
            leavePictureInPicture()
        }
        if let current = single, current.did == streamer.did { return }
        // If it's one of the tiles, carry on with the same player.
        let existing = sessions.values.first { $0.did == streamer.did }
        let session = existing ?? makeSession(for: streamer)
        stopSessions(except: session)
        lineup.exitFullScreen()
        session.start()
        session.playback.isMuted = false
        teleportedFrom = nil
        mode = .single(session)
        publishNowPlaying()
    }

    /// Stops everything and returns to Browse. The lineup is kept.
    func stopPlayback() {
        // Unloading the stream first closes the window without pausing the
        // show in another app; taking its player away first doesn't.
        stopSessions(except: nil)
        let wasPictureInPicture = isPictureInPicture
        lineup.exitFullScreen()
        teleportedFrom = nil
        mode = .idle
        pip.close()
        stopWaitingToTeleport()
        publishNowPlaying()
        // Nothing keeps the app running now; `start()` puts both back.
        if isBackground {
            companion.stop()
            releaseAudio()
        } else if wasPictureInPicture { Self.setAudio(mixing: false) }
    }

    func setChatOverlay(_ visible: Bool) {
        if isMultiview { multiviewChatVisible = visible } else { chatOverlayVisible = visible }
        publishNowPlaying()
    }

    func title(for streamer: ProfileRef) -> String? {
        streams.first { $0.author.did == streamer.did }?.title
    }

    private func makeSession(for streamer: ProfileRef, playback: PlaybackController? = nil) -> StreamSession {
        let session = StreamSession(streamer: streamer, listedTitle: title(for: streamer), api: api, playback: playback)
        session.onChange = { [weak self] in
            self?.publishNowPlaying()
            self?.updatePictureInPicture()
        }
        return session
    }

    private func stopSessions(except kept: StreamSession?) {
        for s in sessions.values where s !== kept { s.stop() }
        if let single, single !== kept { single.stop() }
        sessions = [:]
    }

    // MARK: Picture in Picture

    private func pictureInPictureStarted(_ player: AVPlayer) {
        guard case .single(let session) = mode, session.playback.player === player else { return pip.close() }
        mode = .pictureInPicture(session)
        session.playback.captionStyle = .pictureInPicture
        Self.setAudio(mixing: true)
        // Home was pressed before the window finished opening.
        if isBackground { companion.start() }
        publishNowPlaying()
        updatePictureInPicture()
    }

    private func restoreFromPictureInPicture() {
        guard case .pictureInPicture(let session) = mode else { return }
        becomeFullScreen(session)
    }

    /// Closes the window and carries on full screen, without reloading.
    private func leavePictureInPicture() {
        guard case .pictureInPicture(let session) = mode else { return }
        pip.close()
        becomeFullScreen(session)
    }

    private func becomeFullScreen(_ session: StreamSession) {
        stopWaitingToTeleport()
        session.playback.captionStyle = .standard
        Self.setAudio(mixing: false)
        mode = .single(session)
        publishNowPlaying()
    }

    /// Shows another stream in the open window. It has to be the same AVPlayer:
    /// giving the window a new one pauses the show in the other app.
    private func switchPictureInPicture(to streamer: ProfileRef) {
        guard case .pictureInPicture(let old) = mode, old.did != streamer.did else { return }
        stopWaitingToTeleport()
        let next = makeSession(for: streamer, playback: old.playback)
        old.stop(keepingPlayback: true)
        teleportedFrom = nil
        mode = .pictureInPicture(next)
        next.start()
        publishNowPlaying()
    }

    /// Does what the full-screen player's overlays would: follows a teleport,
    /// and doesn't leave an ended stream in the corner.
    private func updatePictureInPicture() {
        guard case .pictureInPicture(let session) = mode else { return }
        // A streamer often ends right after sending everyone on: follow them first.
        if session.status == .ended, session.teleport == nil { return stopPlayback() }
        guard session.teleport != pipTeleport?.teleport else { return }
        stopWaitingToTeleport()
        guard let teleport = session.teleport else { return }
        pipTeleport = (teleport, Task { [weak self, api] in
            let target = await teleport.destination(knownHandle: { nil }, lookup: { try await api.profiles(dids: [$0])[$0]?.handle })
            if let target { self?.switchPictureInPicture(to: target) }
        })
    }

    private func stopWaitingToTeleport() {
        pipTeleport?.task.cancel()
        pipTeleport = nil
    }

    /// Tells the other app we're done with the sound, so its show carries on.
    /// The window just closed, so without the background task tvOS could
    /// suspend us partway through.
    private func releaseAudio() {
        let task = UIApplication.shared.beginBackgroundTask()
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            print("Couldn't release audio: \(error.localizedDescription)")
        }
        UIApplication.shared.endBackgroundTask(task)
    }

    /// Mixing lets a stream in Picture in Picture load, switch and stop without
    /// pausing the show in another app. tvOS still keeps it silent beside one.
    static func setAudio(mixing: Bool) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: mixing ? .mixWithOthers : [])
        } catch {
            print("Couldn't set up audio: \(error.localizedDescription)")
        }
    }

    // MARK: Multiview

    /// Adds a stream to the lineup from Browse, without starting anything.
    func addToLineup(_ streamer: ProfileRef) {
        lineup.add(streamer)
        publishNowPlaying() // phones show whether there's room
    }

    func removeFromLineup(_ id: TileID) {
        lineup.remove(id)
        publishNowPlaying()
    }

    func clearLineup() {
        lineup.clear()
        publishNowPlaying()
    }

    func watchMultiview() {
        guard lineup.tiles.count > 1 else { return }
        // A multiview that was left muted shouldn't come back silent.
        if lineup.audible == nil, let id = lineup.lastHeard ?? lineup.big { lineup.hear(id) }
        showLineup()
    }

    /// Whether the stream playing on its own, plus `other`, fits in the lineup.
    func canJoinLineup(with other: ProfileRef? = nil) -> Bool {
        guard let playing = playingRef else { return false }
        return lineup.canAdd([playing] + (other.map { [$0] } ?? []))
    }

    /// Whether the lineup could take the playing stream and one more.
    private var hasRoomForAnother: Bool {
        guard let playing = playingRef else { return true }
        return lineup.tiles.count + (lineup.tile(streamer: playing.did) == nil ? 1 : 0) < lineup.limit
    }

    /// Whether the lineup would have something to show beside the playing stream.
    var lineupHasOthers: Bool {
        guard let playing = playingRef else { return false }
        return lineup.tiles.contains { $0.streamer.did != playing.did }
    }

    /// Moves the stream playing on its own into the multiview, with `other` if
    /// given. You keep hearing it.
    func addPlayingToMultiview(with other: ProfileRef? = nil) {
        guard let playing = playingRef, canJoinLineup(with: other), let id = lineup.add(playing) else { return }
        if let other { lineup.add(other) }
        guard lineup.tiles.count > 1 else { return lineup.clear() }
        lineup.hear(id)
        showLineup()
    }

    /// The stream playing on its own, identified by DID. Nil until a stream
    /// opened by handle (from a link) has resolved.
    private var playingRef: ProfileRef? {
        guard let single, single.did.hasPrefix("did:") else { return nil }
        return ProfileRef(did: single.did, handle: single.room.state.streamer?.handle ?? single.streamer.handle)
    }

    /// Applies a command from the remote or a phone.
    func apply(_ command: MultiviewCommand) {
        if case .add(let streamer) = command { return add(streamer) }
        guard isMultiview else { return }
        switch command {
        case .add: break
        case .remove(let id): lineup.remove(id)
        case .hear(let id): lineup.hear(id)
        case .mute: lineup.mute()
        case .makeBig(let id): lineup.makeBig(id)
        case .setLayout(let layout): lineup.setLayout(layout)
        case .fullScreen(let id): lineup.enterFullScreen(id)
        case .exitFullScreen: lineup.exitFullScreen()
        case .setChat(let visible): multiviewChatVisible = visible
        }
        saveLayout()
        showLineup()
    }

    /// The remote's click on a tile: hear it, or mute it.
    func click(_ id: TileID) {
        lineup.click(id)
        showLineup()
    }

    func togglePlayPause() {
        lineup.togglePlayPause()
        showLineup()
    }

    /// A tile's streamer sent everyone to another stream.
    func teleport(_ id: TileID, to target: ProfileRef) {
        guard isMultiview else { return }
        teleportedFrom = lineup.tile(id)?.streamer.did
        lineup.teleport(id, to: target)
        showLineup()
    }

    /// "Add to TV": the stream ends up showing, beside whatever was playing or saved.
    private func add(_ streamer: ProfileRef) {
        guard streamer.did.hasPrefix("did:") else { return }
        switch mode {
        case .multiview:
            lineup.add(streamer)
            showLineup()
        case .pictureInPicture where isBackground:
            addToLineup(streamer) // nowhere to show it over another app
        case .single, .pictureInPicture:
            guard streamer.did != playingRef?.did else { return }
            addPlayingToMultiview(with: streamer)
        case .idle:
            if lineup.tiles.isEmpty { return play(streamer) }
            // With no room, still open it: the phone asked for something to play,
            // and from there it can see what to take out.
            lineup.add(streamer)
            if lineup.tiles.count > 1 { watchMultiview() } else { play(streamer) }
        }
    }

    /// Makes the players match the lineup: starts new tiles, stops ones that
    /// left, and lets only the audible one be heard.
    private func showLineup() {
        leavePictureInPicture()
        guard lineup.tiles.count > 1 else {
            // One stream left: it becomes the normal player, uninterrupted.
            let last = lineup.tiles.first
            let session = last.flatMap { sessions[$0.id] }
            lineup.clear()
            stopSessions(except: session)
            if let session {
                session.playback.isMuted = false // the normal player has no unmute button
                mode = .single(session)
            } else {
                mode = .idle
            }
            return publishNowPlaying()
        }
        var pool = Array(sessions.values)
        if let single { pool.append(single) }
        var next: [TileID: StreamSession] = [:]
        for tile in lineup.tiles {
            next[tile.id] = pool.first { $0.did == tile.streamer.did } ?? makeSession(for: tile.streamer)
        }
        for old in pool where !next.values.contains(where: { $0 === old }) { old.stop() }
        sessions = next
        for (id, session) in next {
            session.playback.isMuted = id != lineup.audible
            session.start()
            if suspended { session.suspend() } // a teleport in the background: load on return
        }
        teleportedFrom = nil
        mode = .multiview
        publishNowPlaying()
    }

    private static let layoutKey = "place.stream.multiviewLayout"

    private static func savedLayout() -> MultiviewLayout {
        UserDefaults.standard.string(forKey: layoutKey).flatMap(MultiviewLayout.init) ?? .grid
    }

    private func saveLayout() { UserDefaults.standard.set(lineup.layout.rawValue, forKey: Self.layoutKey) }

    // MARK: Companion

    func publishNowPlaying() {
        switch mode {
        case .idle:
            companion.publish(nil)
        case .single(let session), .pictureInPicture(let session):
            companion.publish(.init(streamer: session.streamer, title: session.title, nodeURL: nodeURL,
                                    chatOverlayVisible: chatOverlayVisible, multiviewFull: !hasRoomForAnother, movedFrom: teleportedFrom,
                                    overAnotherApp: isPictureInPicture && isBackground))
        case .multiview:
            let snapshot = MultiviewSnapshot(state: lineup, chatVisible: multiviewChatVisible) { tile in
                let session = sessions[tile.id]
                return (session?.title ?? "@\(tile.streamer.handle)", session?.status ?? .loading)
            }
            guard let current = snapshot.current else { return companion.publish(nil) }
            companion.publish(.init(streamer: current.streamer, title: current.title, nodeURL: nodeURL,
                                    chatOverlayVisible: multiviewChatVisible, multiview: snapshot))
        }
    }

    private func handle(_ command: CompanionServer.Command) {
        switch command {
        case .play(let streamer): play(streamer, fromPhone: true)
        case .stop: stopPlayback()
        case .setChatOverlay(let visible): setChatOverlay(visible)
        case .multiview(let command): apply(command)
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

/// What this Apple TV's hardware can manage.
enum TVModel {
    static var identifier: String {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "simulator"
        #else
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #endif
    }

    /// How many streams to play at once. Streamplace sends one full-size
    /// quality per stream, so this is four 1080p60 decodes at worst. Measured
    /// with `-SPMultiviewBench`; see docs/DEVELOPMENT.md.
    static var tileLimit: Int { tileLimit(for: identifier) }

    static func tileLimit(for identifier: String) -> Int {
        // Apple TV HD and the first 4K haven't been measured, and are the slowest.
        identifier.hasPrefix("AppleTV5,") || identifier.hasPrefix("AppleTV6,") ? 2 : MultiviewState.maxTiles
    }
}
