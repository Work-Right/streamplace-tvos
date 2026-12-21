import Foundation
import Observation
import OSLog
import StreamplaceKit
import UIKit

/// App state for the iPhone/iPad companion: the TV link, the signed-in
/// account, and the chat room for whatever is being watched.
@MainActor
@Observable
final class CompanionModel {
    let companion: CompanionClient

    /// The node used for browsing and sign-in when no TV says otherwise.
    private(set) var nodeURL: URL
    private(set) var api: StreamplaceAPI

    // Account
    private(set) var authClient: AuthenticatedClient?
    private(set) var me: Author?
    private let sessionStore = KeychainSessionStore(service: "\(CompanionModel.appScheme).session")

    // Browsing
    private(set) var streams: [LivestreamView] = []
    private(set) var avatars: [String: Author] = [:]
    private(set) var browseError: String?

    /// The companion's bundle ID doubles as its OAuth return URL scheme
    /// (registered in Info.plist from PRODUCT_BUNDLE_IDENTIFIER).
    static let appScheme = Bundle.main.bundleIdentifier ?? "com.workright.oxbow.companion"

    init() {
        let node = NodeSettings.current
        nodeURL = node
        api = StreamplaceAPI(nodeURL: node)
        companion = CompanionClient(deviceID: Self.deviceID(), deviceName: UIDevice.current.name)
        restoreSession()
    }

    func start() {
        companion.startBrowsing()
    }

    func suspend() {
        // Bonjour browsing and the TV link stop in the background; they resume on foreground.
        companion.stopBrowsing()
    }

    // MARK: TV remote

    func playOnTV(_ streamer: ProfileRef) {
        companion.send(.play(streamer: streamer))
    }

    func setTVChatOverlay(_ visible: Bool) {
        companion.send(.setChatOverlay(visible: visible))
    }

    /// Set while asking whether to stop a stream that's over another app on the TV.
    var isConfirmingStopTV = false

    func stopTV(confirmed: Bool = false) {
        // Stopping then suspends the TV app, and nothing here can wake it.
        if !confirmed, companion.nowPlaying?.overAnotherApp == true {
            isConfirmingStopTV = true
        } else {
            companion.send(.stop)
        }
    }

    func multiview(_ command: MultiviewCommand) {
        companion.send(.multiview(command))
    }

    /// The chats of the TV's multiview.
    let tvChats = MultiviewChats()

    /// Brings the multiview chats up to date with the TV. A dropped link leaves
    /// them alone; `disconnectTV` ends them.
    func syncTVChats() {
        switch companion.state {
        case .connected(let tv) where companion.nowPlayingIsCurrent:
            tvChats.update(companion.nowPlaying, tvID: tv.tvID, blocked: blockedLocally) { streamer in
                makeChatRoom(for: streamer, nodeURL: companion.nowPlaying?.nodeURL)
            }
            let dids = tvChats.sessions.map(\.streamer.did)
            if !dids.isEmpty { Task { await loadAvatars(dids) } }
        default:
            break // reconnecting, or trying again: the TV may still show the same streams
        }
    }

    /// Ends the link because the viewer asked to.
    func disconnectTV(unpair: Bool = false) {
        if unpair { companion.unpair() } else { companion.disconnect() }
        tvChats.clear()
    }

    func name(of tile: MultiviewSnapshot.Tile) -> String {
        avatars[tile.streamer.did]?.name ?? "@\(tile.streamer.handle)"
    }

    // MARK: Chat

    /// A chat room for a streamer. A TV-supplied node gets the same validation
    /// as one the user types; anything else uses the browsing node.
    func makeChatRoom(for streamer: ProfileRef, nodeURL: URL? = nil) -> ChatRoom {
        let node = nodeURL.flatMap { try? StreamplaceAPI.normalizeNodeURL($0.absoluteString) } ?? self.nodeURL
        return ChatRoom(streamer: streamer.did, api: StreamplaceAPI(nodeURL: node))
    }

    /// The node to use for a streamer: the TV's if it's playing them, else ours.
    func nodeURL(for streamer: ProfileRef) -> URL {
        if let np = companion.nowPlaying, np.shows(streamer.did),
           let url = try? StreamplaceAPI.normalizeNodeURL(np.nodeURL.absoluteString) {
            return url
        }
        return nodeURL
    }

    /// Sends a chat message as the signed-in user, showing it immediately.
    func send(_ message: ChatComposer.Outgoing, in room: ChatRoom, to target: ProfileRef) async throws {
        #if DEBUG
        if let fakeChat { return try await fakeChat.send(message, in: room) }
        #endif
        guard let authClient, let me else { throw OAuthError.notSignedIn }
        // A handle-only target (from a deep link) must be resolved to a DID for the record:
        // a handle in `streamer` would be accepted by the PDS but never reach this chat.
        var streamerDID = target.did.hasPrefix("did:") ? target.did : room.state.streamer?.did
        if streamerDID == nil { streamerDID = try await api.resolveHandle(target.did) }
        guard let streamerDID, streamerDID.hasPrefix("did:") else { throw StreamplaceError.invalidResponse }
        let optimistic = try await ChatComposer.send(message, streamerDID: streamerDID, as: me, client: authClient, api: api)
        room.insertLocal(optimistic)
    }

    /// Deletes one of the signed-in user's own messages.
    func delete(_ message: ChatMessage) async throws {
        guard let authClient, message.author.did == authClient.did,
              let rkey = message.uri.split(separator: "/").last else { return }
        try await authClient.deleteRecord(collection: "place.stream.chat.message", rkey: String(rkey))
    }

    // MARK: Chat profile

    /// The signed-in user's chat name colour, once loaded.
    private(set) var chatColor: RGB?

    /// Loads the chat profile; like upstream, gives a new account a random
    /// colour from the palette so their name isn't plain in chat.
    func loadChatProfile() async {
        guard let authClient else { return }
        do {
            if let record = try await api.chatProfileRecord(did: authClient.did) {
                chatColor = RGB(record: record)
            } else if let color = RGB.chatPalette.randomElement() {
                try await authClient.setChatColor(color, existing: nil)
                chatColor = color
            }
        } catch {
            Logger(subsystem: "place.stream.companion", category: "account").error("Chat profile load failed: \(error.localizedDescription)")
        }
    }

    func setChatColor(_ color: RGB) async throws {
        guard let authClient else { throw OAuthError.notSignedIn }
        // Re-read so other fields (badges, labels) set elsewhere since load are kept.
        let existing = try await api.chatProfileRecord(did: authClient.did)
        try await authClient.setChatColor(color, existing: existing)
        chatColor = color
    }

    // MARK: Safety

    /// Accounts the viewer blocked this session; their messages are hidden
    /// right away (the node only filters blocks made by the streamer).
    private(set) var blockedLocally: Set<String> = []

    func block(_ did: String) async throws {
        guard let authClient else { throw OAuthError.notSignedIn }
        try await authClient.block(did)
        blockedLocally.insert(did)
    }

    func report(_ message: ChatMessage, reason: ReportReason, details: String) async throws {
        guard let authClient else { throw OAuthError.notSignedIn }
        try await authClient.report(StrongRef(uri: message.uri, cid: message.cid), reason: reason, details: details)
    }

    func chatPermissions(streamer: String) async -> ChatPermissions {
        guard let me = authClient?.did, streamer.hasPrefix("did:") else { return ChatPermissions() }
        return (try? await api.chatPermissions(viewer: me, streamer: streamer)) ?? ChatPermissions()
    }

    // MARK: Follows

    /// The viewer's follow record per streamer DID, once looked up. A key
    /// with a nil value means "checked: not following".
    private(set) var follows: [String: StrongRef?] = [:]
    /// Follows changed from this app this session. The public index lags
    /// behind, so a fresh read must not overwrite what we know we just did.
    private var followsChangedLocally: Set<String> = []
    private var followsInFlight: Set<String> = []

    /// Looks up whether the signed-in viewer follows `did` (public endpoint).
    func loadFollow(_ did: String) async {
        guard let me = authClient?.did, me != did else { return }
        // On a network error the state stays unknown and the button stays hidden.
        // (`try?` would flatten "not following" and "failed" into the same nil.)
        guard !followsChangedLocally.contains(did), !followsInFlight.contains(did) else { return }
        do {
            let ref = try await api.followRecord(viewer: me, subject: did)
            guard authClient?.did == me, !followsChangedLocally.contains(did), !followsInFlight.contains(did) else { return }
            follows[did] = .some(ref)
        } catch {}
    }

    func isFollowing(_ did: String) -> Bool? {
        guard let entry = follows[did] else { return nil }
        return entry != nil
    }

    func toggleFollow(_ did: String) async throws {
        guard let authClient else { throw OAuthError.notSignedIn }
        guard !followsInFlight.contains(did) else { return }
        followsInFlight.insert(did)
        defer { followsInFlight.remove(did) }
        if let existing = follows[did] ?? nil {
            follows[did] = .some(nil)
            do { try await authClient.unfollow(existing) } catch { follows[did] = .some(existing); throw error }
        } else {
            let ref = try await authClient.follow(did)
            follows[did] = .some(ref)
        }
        followsChangedLocally.insert(did)
    }

    // MARK: Browsing

    func refreshStreams() async {
        do {
            streams = try await api.liveUsers(limit: 60)
            browseError = nil
            await loadAvatars(streams.map(\.author.did))
        } catch is CancellationError {
        } catch {
            browseError = error.localizedDescription
        }
    }

    /// Fetches Bluesky profiles (avatars, names) for any DIDs not yet cached.
    func loadAvatars(_ dids: [String]) async {
        let missing = Array(Set(dids.filter { avatars[$0] == nil }))
        guard !missing.isEmpty, let profiles = try? await api.profiles(dids: missing) else { return }
        avatars.merge(profiles) { _, new in new }
    }

    /// Uses the TV's node once connected, so browsing matches what the TV can play.
    /// Read-only: sign-in stays pinned to `signInNodeURL`, which only Settings can change,
    /// so a paired TV can never steer the user's OAuth login to a node it controls.
    func adoptTVNode(_ raw: URL) {
        // Untrusted input from the TV: http(s) origin only, no path/query.
        guard let url = try? StreamplaceAPI.normalizeNodeURL(raw.absoluteString), url != nodeURL else { return }
        nodeURL = url
        api = StreamplaceAPI(nodeURL: url)
        streams = []
        avatars = [:]
    }

    func setNode(_ url: URL) {
        NodeSettings.current = url
        signInNodeURL = url
        adoptTVNode(url)
    }

    // MARK: Account

    var isSignedIn: Bool {
        #if DEBUG
        if fakeChat != nil { return true }
        #endif
        return authClient != nil
    }

    #if DEBUG
    /// `-SPFakeChat <results>`: pretend to be signed in, and never post anything.
    /// Sends take 2 seconds and go as listed, e.g. `fail,ok`; after that they work.
    final class FakeChat {
        private var results: [Substring]
        private var count = 0

        init?() {
            guard let list = UserDefaults.standard.string(forKey: "SPFakeChat") else { return nil }
            results = list.split(separator: ",")
        }

        @MainActor
        func send(_ message: ChatComposer.Outgoing, in room: ChatRoom) async throws {
            try await Task.sleep(for: .seconds(2))
            if !results.isEmpty, results.removeFirst() == "fail" { throw URLError(.timedOut) }
            count += 1
            let record = try await ChatComposer.makeRecord(text: message.text, streamerDID: room.streamer, replyTo: message.replyTo) { _ in nil }
            room.insertLocal(ChatMessage(uri: "at://did:key:fake/place.stream.chat.message/\(count)", cid: "fake\(count)",
                                         author: Author(did: "did:key:fake", handle: "you.test"), record: record,
                                         indexedAt: record.createdAt, replyTo: message.replyTo))
        }
    }

    private let fakeChat = FakeChat()
    #endif

    /// The node the user chose in Settings. Never taken from the TV.
    private(set) var signInNodeURL: URL = NodeSettings.current

    func oauthClient() -> OAuthClient {
        OAuthClient(nodeURL: signInNodeURL, appScheme: Self.appScheme)
    }

    func completeSignIn(_ session: OAuthSession) async throws {
        try sessionStore.save(session)
        authClient = try AuthenticatedClient(session: session, store: sessionStore)
        await loadMe(did: session.did, fallbackHandle: session.handle)
    }

    func signOut() async {
        await authClient?.signOut()
        sessionStore.clear()
        authClient = nil
        me = nil
        follows = [:]
        followsChangedLocally = []
        blockedLocally = []
        chatColor = nil
    }

    private func restoreSession() {
        guard let session = sessionStore.load(), let client = try? AuthenticatedClient(session: session, store: sessionStore) else { return }
        authClient = client
        me = Author(did: session.did, handle: session.handle ?? session.did)
        Task { await loadMe(did: session.did, fallbackHandle: session.handle) }
    }

    private func loadMe(did: String, fallbackHandle: String?) async {
        if let profile = try? await api.profiles(dids: [did])[did] {
            me = profile
        } else {
            me = Author(did: did, handle: fallbackHandle ?? did)
        }
        await loadChatProfile()
    }

    // MARK: Identity

    private static func deviceID() -> String {
        let key = "place.stream.companion.deviceID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }
}
