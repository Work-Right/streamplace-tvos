import Foundation
import Observation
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

    // Chat
    /// The streamer whose chat is open. It follows the TV, or a stream picked on the phone.
    private(set) var chatTarget: ProfileRef?
    private(set) var chatRoom: ChatRoom?
    private(set) var chatNodeURL: URL?
    /// When set, the phone stays on this chat even if the TV changes channel.
    var followTV = true

    // Browsing
    private(set) var streams: [LivestreamView] = []
    private(set) var avatars: [String: Author] = [:]
    private(set) var browseError: String?

    /// The companion's bundle ID doubles as its OAuth return URL scheme
    /// (registered in Info.plist from PRODUCT_BUNDLE_IDENTIFIER).
    static let appScheme = Bundle.main.bundleIdentifier ?? "place.stream.companion"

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

    // MARK: TV following

    /// Called when the TV's now-playing changes.
    func tvNowPlayingChanged() {
        guard followTV, let np = companion.nowPlaying else { return }
        openChat(np.streamer, nodeURL: np.nodeURL)
    }

    func playOnTV(_ streamer: ProfileRef) {
        followTV = true
        companion.send(.play(streamer: streamer))
    }

    func setTVChatOverlay(_ visible: Bool) {
        companion.send(.setChatOverlay(visible: visible))
    }

    func stopTV() {
        companion.send(.stop)
    }

    // MARK: Chat

    func openChat(_ streamer: ProfileRef, nodeURL: URL? = nil) {
        // A TV-supplied node gets the same validation as one the user types.
        let node = nodeURL.flatMap { try? StreamplaceAPI.normalizeNodeURL($0.absoluteString) } ?? self.nodeURL
        if chatTarget?.did == streamer.did, chatNodeURL == node, chatRoom != nil { return }
        chatRoom?.stop()
        let room = ChatRoom(streamer: streamer.did, api: StreamplaceAPI(nodeURL: node))
        room.start()
        chatRoom = room
        chatTarget = streamer
        chatNodeURL = node
    }

    func closeChat() {
        chatRoom?.stop()
        chatRoom = nil
        chatTarget = nil
        chatNodeURL = nil
    }

    /// Sends a chat message as the signed-in user, showing it immediately.
    func send(_ text: String, replyTo: ChatMessage?) async throws {
        guard let authClient, let me else { throw OAuthError.notSignedIn }
        guard let room = chatRoom, let target = chatTarget else { return }
        // A handle-only target (from a deep link) must be resolved to a DID for the record:
        // a handle in `streamer` would be accepted by the PDS but never reach this chat.
        var streamerDID = target.did.hasPrefix("did:") ? target.did : room.state.streamer?.did
        if streamerDID == nil { streamerDID = try await api.resolveHandle(target.did) }
        guard let streamerDID, streamerDID.hasPrefix("did:") else { throw StreamplaceError.invalidResponse }
        let optimistic = try await ChatComposer.send(text: text, streamerDID: streamerDID, replyTo: replyTo,
                                                     as: me, client: authClient, api: api)
        room.insertLocal(optimistic)
    }

    /// Deletes one of the signed-in user's own messages.
    func delete(_ message: ChatMessage) async throws {
        guard let authClient, message.author.did == authClient.did,
              let rkey = message.uri.split(separator: "/").last else { return }
        try await authClient.deleteRecord(collection: "place.stream.chat.message", rkey: String(rkey))
    }

    // MARK: Browsing

    func refreshStreams() async {
        do {
            streams = try await api.liveUsers(limit: 60)
            browseError = nil
            let missing = streams.map(\.author.did).filter { avatars[$0] == nil }
            if !missing.isEmpty, let profiles = try? await api.profiles(dids: missing) {
                avatars.merge(profiles) { _, new in new }
            }
        } catch is CancellationError {
        } catch {
            browseError = error.localizedDescription
        }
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

    var isSignedIn: Bool { authClient != nil }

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
