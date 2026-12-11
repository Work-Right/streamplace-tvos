import Foundation
import Network
import Observation

/// Phone/iPad-side companion client: browses for Apple TVs running
/// Streamplace, pairs with one, and mirrors its now-playing state.
@MainActor
@Observable
public final class CompanionClient {
    public struct DiscoveredTV: Identifiable, Hashable, Sendable {
        public let id: String
        public let name: String
        public let endpoint: NWEndpoint
    }

    public enum State: Equatable, Sendable {
        case idle
        case connecting(tvName: String)
        case needsCode(tvName: String, message: String?)
        case connected(CompanionMessage.Welcome)
        case failed(String)
    }

    public private(set) var discovered: [DiscoveredTV] = []
    public private(set) var state: State = .idle
    public private(set) var nowPlaying: CompanionMessage.NowPlaying?

    private let deviceID: String
    private let deviceName: String
    private let defaults: UserDefaults
    private var browser: NWBrowser?
    private var connection: CompanionConnection?
    private var target: DiscoveredTV?
    private var heartbeat: Task<Void, Never>?
    private var connectTimeout: Task<Void, Never>?

    private static let tokensKey = "place.stream.companion.tvTokens"
    private static let lastTVKey = "place.stream.companion.lastTV"

    public init(deviceID: String, deviceName: String, defaults: UserDefaults = .standard) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.defaults = defaults
    }

    public var connectedTVName: String? {
        if case .connected(let w) = state { return w.tvName }
        return nil
    }

    // MARK: Discovery

    public func startBrowsing() {
        guard browser == nil else { return }
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: CompanionProtocol.bonjourType, domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let tvs: [DiscoveredTV] = results.compactMap { result in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return DiscoveredTV(id: name, name: name, endpoint: result.endpoint)
            }.sorted { $0.name < $1.name }
            Task { @MainActor in self?.updateDiscovered(tvs) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                Task { @MainActor in
                    self?.state = .failed("Couldn't search for TVs: \(error.localizedDescription). Check Local Network permission in Settings.")
                    self?.browser = nil
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    public func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }

    private func updateDiscovered(_ tvs: [DiscoveredTV]) {
        discovered = tvs
        // Auto-reconnect to the last TV we paired with.
        if case .idle = state, let last = defaults.string(forKey: Self.lastTVKey),
           let tv = tvs.first(where: { $0.name == last }), token(for: tv.name) != nil {
            connect(to: tv)
        }
    }

    // MARK: Connection

    public func connect(to tv: DiscoveredTV, code: String? = nil) {
        disconnect(forget: false)
        target = tv
        state = .connecting(tvName: tv.name)
        let conn = CompanionConnection(to: tv.endpoint)
        connection = conn
        connectTimeout?.cancel()
        connectTimeout = Task { [weak self, weak conn] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, !Task.isCancelled, let conn, conn === self.connection,
                  case .connecting = self.state else { return }
            conn.cancel()
            self.connection = nil
            self.state = .failed("Couldn't reach \(tv.name). Make sure Streamplace is open on the TV and both devices are on the same network.")
        }
        conn.start { [weak self, weak conn] event in
            Task { @MainActor in
                guard let self, let conn, conn === self.connection else { return }
                self.handle(event, tv: tv, code: code)
            }
        }
    }

    public func submit(code: String) {
        guard let tv = target else { return }
        connect(to: tv, code: code)
    }

    /// Disconnects. With `forget`, also stops auto-reconnecting to this TV.
    public func disconnect(forget: Bool = true) {
        heartbeat?.cancel()
        heartbeat = nil
        connectTimeout?.cancel()
        connection?.cancel()
        connection = nil
        nowPlaying = nil
        if forget { defaults.removeObject(forKey: Self.lastTVKey) }
        state = .idle
    }

    public func send(_ message: CompanionMessage) {
        connection?.send(message)
    }

    private func handle(_ event: CompanionConnection.Event, tv: DiscoveredTV, code: String?) {
        switch event {
        case .ready:
            connection?.send(.hello(.init(
                deviceID: deviceID,
                deviceName: deviceName,
                pairingCode: code,
                token: code == nil ? token(for: tv.name) : nil
            )))
        case .message(let msg):
            switch msg {
            case .welcome(let welcome):
                connectTimeout?.cancel()
                saveToken(welcome.token, for: tv.name)
                defaults.set(tv.name, forKey: Self.lastTVKey)
                state = .connected(welcome)
                startHeartbeat()
            case .rejected(let reason):
                connection?.cancel()
                connection = nil
                if reason == "Pairing required" {
                    state = .needsCode(tvName: tv.name, message: nil)
                } else if reason == "Incorrect code" || reason == "Not paired" {
                    removeToken(for: tv.name)
                    state = .needsCode(tvName: tv.name, message: reason == "Incorrect code" ? "That code didn't match. Try the one on your TV." : nil)
                } else {
                    state = .failed(reason)
                }
            case .nowPlaying(let np):
                nowPlaying = np
            case .pong, .hello, .play, .stop, .setChatOverlay, .ping:
                break
            }
        case .closed(let error):
            heartbeat?.cancel()
            connection = nil
            nowPlaying = nil
            switch state {
            case .needsCode, .failed:
                break
            default:
                state = .failed(error.map { "Lost connection to \(tv.name): \($0.localizedDescription)" } ?? "\(tv.name) disconnected")
            }
        }
    }

    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                self?.connection?.send(.ping)
            }
        }
    }

    // MARK: Token storage (per TV name)

    private func token(for tv: String) -> String? {
        (defaults.dictionary(forKey: Self.tokensKey) as? [String: String])?[tv]
    }

    private func saveToken(_ token: String, for tv: String) {
        var all = (defaults.dictionary(forKey: Self.tokensKey) as? [String: String]) ?? [:]
        all[tv] = token
        defaults.set(all, forKey: Self.tokensKey)
    }

    private func removeToken(for tv: String) {
        var all = (defaults.dictionary(forKey: Self.tokensKey) as? [String: String]) ?? [:]
        all.removeValue(forKey: tv)
        defaults.set(all, forKey: Self.tokensKey)
    }
}
