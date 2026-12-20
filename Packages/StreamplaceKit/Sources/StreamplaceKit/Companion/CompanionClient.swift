import Foundation
import Network
import Observation

/// Stores the per-TV tokens the phone was issued at pairing, keyed by tvID.
public protocol CompanionTokenStore: Sendable {
    func token(forTV tvID: String) -> String?
    func save(token: String, forTV tvID: String)
    func removeToken(forTV tvID: String)
}

public struct UserDefaultsCompanionTokenStore: CompanionTokenStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "place.stream.companion.tvTokens.v2"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func token(forTV tvID: String) -> String? {
        (defaults.dictionary(forKey: key) as? [String: String])?[tvID]
    }

    public func save(token: String, forTV tvID: String) {
        var all = (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
        all[tvID] = token
        defaults.set(all, forKey: key)
    }

    public func removeToken(forTV tvID: String) {
        var all = (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
        all.removeValue(forKey: tvID)
        defaults.set(all, forKey: key)
    }
}

/// The phone/iPad side of the companion link. It browses for Apple TVs
/// running Streamplace, pairs with one, and mirrors what that TV is playing.
@MainActor
@Observable
public final class CompanionClient {
    public struct DiscoveredTV: Identifiable, Hashable, Sendable {
        public var id: String { name }
        public let name: String
        /// From the Bonjour TXT record. Used to recognise TVs we've paired with.
        public let tvID: String?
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
    /// Why discovery isn't working (e.g. Local Network access denied). Separate
    /// from `state`, so a browser hiccup never interrupts pairing or a session.
    public private(set) var browseError: String?
    public private(set) var state: State = .idle
    public private(set) var nowPlaying: CompanionMessage.NowPlaying?
    /// Whether `nowPlaying` is what the TV says. False while the link is down or
    /// still coming up, when nil means "don't know" rather than "nothing".
    public private(set) var nowPlayingIsCurrent = false

    private let deviceID: String
    private let deviceName: String
    private let tokens: CompanionTokenStore
    private let defaults: UserDefaults
    private var browser: NWBrowser?
    private var browserRestart: Task<Void, Never>?
    private var browserFailures = 0
    private var connection: CompanionConnection?
    private var target: DiscoveredTV?
    private var heartbeat: Task<Void, Never>?
    private var connectTimeout: Task<Void, Never>?
    /// Set when an established link drops (backgrounding, Wi-Fi blip, TV restart),
    /// so the client keeps trying to get back to that TV until the user intervenes.
    private var autoReconnect = false
    private var reconnectAttempts = 0
    private var reconnectTask: Task<Void, Never>?
    static let maxReconnectAttempts = 8
    /// The handshake in progress on the current connection.
    private var handshake: (tvNonce: String, clientNonce: String, tvID: String, usedToken: String?)?

    private static let lastTVKey = "place.stream.companion.lastTVID"

    public init(deviceID: String, deviceName: String, tokens: CompanionTokenStore = UserDefaultsCompanionTokenStore(), defaults: UserDefaults = .standard) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.tokens = tokens
        self.defaults = defaults
    }

    public var connectedTVName: String? {
        if case .connected(let w) = state { return w.tvName }
        return nil
    }

    /// Whether the connected TV can show several streams at once.
    public var supportsMultiview: Bool {
        if case .connected(let w) = state { return w.features?.contains(CompanionProtocol.multiviewFeature) == true }
        return false
    }

    // MARK: Discovery

    public func startBrowsing() {
        guard browser == nil else { return }
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: CompanionProtocol.bonjourType, domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let tvs: [DiscoveredTV] = results.compactMap { result in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                var tvID: String?
                if case .bonjour(let txt) = result.metadata { tvID = txt[CompanionProtocol.txtTVIDKey] }
                return DiscoveredTV(name: name, tvID: tvID, endpoint: result.endpoint)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            Task { @MainActor in self?.updateDiscovered(tvs) }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] newState in
            Task { @MainActor in
                guard let self, let browser, browser === self.browser else { return }
                self.browserStateChanged(newState)
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    public func stopBrowsing() {
        browserRestart?.cancel()
        browserRestart = nil
        browser?.cancel()
        browser = nil
    }

    private func browserStateChanged(_ newState: NWBrowser.State) {
        CompanionLog.log("client: browser \(newState)")
        switch newState {
        case .ready:
            browserFailures = 0
            browseError = nil
        case .waiting(let error):
            // Local Network access denied (or not yet granted) shows up here.
            if Self.isPolicyDenied(error) {
                browseError = "Allow Local Network access for Streamplace Remote in Settings to find your TV."
            }
        case .failed(let error):
            // Browsers die routinely (DefunctConnection after a network change or
            // suspension). Restart quietly with backoff; never touch `state`, which
            // may be mid-pairing.
            browser?.cancel()
            browser = nil
            if Self.isPolicyDenied(error) {
                browseError = "Allow Local Network access for Streamplace Remote in Settings to find your TV."
            }
            let delay = min(30.0, Double(1 << min(browserFailures, 5)))
            browserFailures += 1
            browserRestart?.cancel()
            browserRestart = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, self.browser == nil else { return }
                self.startBrowsing()
            }
        default:
            break
        }
    }

    private static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == -65570 } // kDNSServiceErr_PolicyDenied
        return false
    }

    public func isPaired(_ tv: DiscoveredTV) -> Bool {
        guard let id = tv.tvID else { return false }
        return tokens.token(forTV: id) != nil
    }

    private func updateDiscovered(_ tvs: [DiscoveredTV]) {
        discovered = tvs
        CompanionLog.log("client: discovered \(tvs.map { "\($0.name)/\($0.tvID ?? "nil")" }) state=\(state.logDescription)")
        reconnectToLastTV()
    }

    /// Reconnects to the last paired TV if it's visible and we're not busy with
    /// something the user started.
    private func reconnectToLastTV() {
        switch state {
        case .idle: break
        case .failed where autoReconnect: break
        default: return
        }
        guard let last = defaults.string(forKey: Self.lastTVKey),
              let tv = discovered.first(where: { $0.tvID == last }), isPaired(tv) else { return }
        connect(to: tv)
    }

    /// Retries a dropped link with exponential backoff (1 s … 30 s).
    private func scheduleReconnect() {
        guard autoReconnect, reconnectAttempts < Self.maxReconnectAttempts else { return }
        let delay = min(30.0, Double(1 << reconnectAttempts))
        reconnectAttempts += 1
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.reconnectToLastTV()
        }
    }

    // MARK: Connection

    public func connect(to tv: DiscoveredTV, code: String? = nil) {
        CompanionLog.log("client: connect to \(tv.name) tvID=\(tv.tvID ?? "nil") endpoint=\(tv.endpoint) withCode=\(code != nil)")
        reconnectTask?.cancel()
        tearDown()
        target = tv
        state = .connecting(tvName: tv.name)
        let conn = CompanionConnection(to: tv.endpoint)
        connection = conn
        connectTimeout = Task { [weak self, weak conn] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, !Task.isCancelled, let conn, conn === self.connection,
                  case .connecting = self.state else { return }
            self.tearDown()
            self.state = .failed("Couldn't reach \(tv.name). Make sure Streamplace is open on the TV and both devices are on the same network.")
            self.scheduleReconnect()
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

    /// Disconnects. With `forget`, also stops reconnecting to this TV automatically.
    public func disconnect(forget: Bool = true) {
        autoReconnect = false
        reconnectTask?.cancel()
        tearDown()
        if forget { defaults.removeObject(forKey: Self.lastTVKey) }
        state = .idle
    }

    /// Removes this phone's pairing with the TV it's connected to (or last targeted).
    public func unpair() {
        if case .connected(let w) = state { tokens.removeToken(forTV: w.tvID) }
        else if let id = target?.tvID { tokens.removeToken(forTV: id) }
        disconnect(forget: true)
    }

    public func send(_ message: CompanionMessage) {
        connection?.send(message)
    }

    private func tearDown() {
        heartbeat?.cancel()
        heartbeat = nil
        connectTimeout?.cancel()
        connectTimeout = nil
        connection?.cancel()
        connection = nil
        handshake = nil
        nowPlaying = nil
        nowPlayingIsCurrent = false
    }

    private func fail(_ message: String) {
        CompanionLog.log("client: fail \(message)")
        tearDown()
        state = .failed(message)
    }

    private func handle(_ event: CompanionConnection.Event, tv: DiscoveredTV, code: String?) {
        if case .message(let m) = event { CompanionLog.log("client: recv \(m.kind) in state \(state.logDescription)") }
        else { CompanionLog.log("client: event \(event.logDescription) in state \(state.logDescription)") }
        switch event {
        case .ready:
            break // wait for the TV's challenge
        case .message(let msg):
            handle(msg, tv: tv, code: code)
        case .closed(let error):
            let wasConnected: Bool = { if case .connected = state { return true } else { return false } }()
            let wasConnecting: Bool = { if case .connecting = state { return true } else { return false } }()
            tearDown()
            if wasConnected || wasConnecting {
                state = .failed(error.map { "Lost connection to \(tv.name): \($0.localizedDescription)" } ?? "\(tv.name) disconnected.")
                if wasConnected { autoReconnect = true; reconnectAttempts = 0 }
                scheduleReconnect()
            }
        }
    }

    private func handle(_ msg: CompanionMessage, tv: DiscoveredTV, code: String?) {
        switch msg {
        case .challenge(let challenge):
            guard handshake == nil else { return }
            guard challenge.protocolVersion == CompanionProtocol.version else {
                return fail(CompanionMessage.RejectReason.unsupportedVersion.message)
            }
            // If Bonjour told us the TV's ID, the TV must claim that same ID.
            if let advertised = tv.tvID, advertised != challenge.tvID {
                return fail("\(tv.name) didn't identify itself correctly. Try again.")
            }
            let clientNonce = CompanionProtocol.makeNonce()
            let token = code == nil ? tokens.token(forTV: challenge.tvID) : nil
            if code == nil && token == nil {
                tearDown()
                state = .needsCode(tvName: tv.name, message: nil)
                return
            }
            let proof = token.map {
                CompanionProtocol.clientProof(token: $0, tvNonce: challenge.nonce, deviceID: deviceID, clientNonce: clientNonce)
            }
            handshake = (challenge.nonce, clientNonce, challenge.tvID, token)
            connection?.send(.hello(.init(deviceID: deviceID, deviceName: deviceName, clientNonce: clientNonce, pairingCode: code, proof: proof)))

        case .welcome(let welcome):
            guard let hs = handshake, welcome.tvID == hs.tvID else {
                return fail("\(tv.name) sent an unexpected response. Try again.")
            }
            if let used = hs.usedToken {
                let expected = CompanionProtocol.serverProof(token: used, tvNonce: hs.tvNonce, clientNonce: hs.clientNonce)
                guard let proof = welcome.serverProof, CompanionProtocol.proofsMatch(proof, expected) else {
                    return fail("Couldn't verify \(tv.name). If you reset the TV app, pair again.")
                }
            } else {
                guard let newToken = welcome.newToken else {
                    return fail("\(tv.name) didn't complete pairing. Try again.")
                }
                tokens.save(token: newToken, forTV: welcome.tvID)
            }
            connectTimeout?.cancel()
            defaults.set(welcome.tvID, forKey: Self.lastTVKey)
            state = .connected(welcome)
            reconnectAttempts = 0
            startHeartbeat()

        case .rejected(let reason):
            // Never drop a stored token on an unauthenticated rejection: anything
            // on the network can send one. A successful code pairing replaces
            // the token; only `unpair()` deletes it.
            tearDown()
            autoReconnect = false // needs the user now
            switch reason {
            case .pairingRequired, .notPaired:
                state = .needsCode(tvName: tv.name, message: nil)
            case .incorrectCode, .pairingClosed, .lockedOut:
                state = .needsCode(tvName: tv.name, message: reason.message)
            case .unsupportedVersion:
                state = .failed(reason.message)
            }

        case .nowPlaying(let np):
            guard case .connected = state else { return }
            nowPlaying = np
            nowPlayingIsCurrent = true

        case .pong, .hello, .play, .stop, .setChatOverlay, .multiview, .ping:
            break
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
}
