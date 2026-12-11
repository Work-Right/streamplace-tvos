import Foundation
import Network
import Observation

/// Persists which companion devices have been paired with this TV.
public protocol PairedDeviceStore: Sendable {
    func token(for deviceID: String) -> String?
    func save(token: String, for deviceID: String, name: String)
    func removeAll()
}

/// UserDefaults-backed store. A token only grants remote control of this TV
/// on the local network, so it doesn't need the Keychain.
public struct UserDefaultsPairedDeviceStore: PairedDeviceStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "place.stream.companion.paired"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func token(for deviceID: String) -> String? {
        (defaults.dictionary(forKey: key) as? [String: [String: String]])?[deviceID]?["token"]
    }

    public func save(token: String, for deviceID: String, name: String) {
        var all = (defaults.dictionary(forKey: key) as? [String: [String: String]]) ?? [:]
        all[deviceID] = ["token": token, "name": name]
        defaults.set(all, forKey: key)
    }

    public func removeAll() {
        defaults.removeObject(forKey: key)
    }
}

/// The TV side of the companion link. It advertises over Bonjour,
/// authenticates phones by pairing code or token proof, broadcasts what's
/// playing, and surfaces remote commands.
@MainActor
@Observable
public final class CompanionServer {
    public struct ConnectedDevice: Identifiable, Hashable, Sendable {
        public let id: String
        public let name: String
    }

    public enum Command: Sendable, Equatable {
        case play(ProfileRef)
        case stop
        case setChatOverlay(Bool)
    }

    public private(set) var pairingCode: String = CompanionProtocol.makePairingCode()
    /// Codes are accepted only while the TV is showing its pairing screen.
    public private(set) var isPairingOpen = false
    public private(set) var connectedDevices: [ConnectedDevice] = []
    public private(set) var isAdvertising = false
    public private(set) var lastError: String?
    /// While this is set and in the future, code-based pairing is refused.
    public private(set) var pairingLockedUntil: Date?
    /// Set when a code pairing succeeds, so the pairing screen can dismiss itself.
    public private(set) var lastPairedDevice: ConnectedDevice?

    public var onCommand: ((Command) -> Void)?

    public let tvID: String
    public let tvName: String
    private let store: PairedDeviceStore
    private var nodeURL: URL
    private var listener: NWListener?
    /// Connections that have been challenged but not yet authenticated,
    /// along with the nonce each was challenged with.
    private var pending: [ObjectIdentifier: (conn: CompanionConnection, nonce: String)] = [:]
    private var authed: [String: CompanionConnection] = [:]
    private var nowPlaying: CompanionMessage.NowPlaying?
    private var failedPairingAttempts = 0

    static let maxFailedAttempts = 5
    static let lockoutSeconds: TimeInterval = 60

    public init(tvID: String, tvName: String, nodeURL: URL, store: PairedDeviceStore = UserDefaultsPairedDeviceStore()) {
        self.tvID = tvID
        self.tvName = tvName
        self.nodeURL = nodeURL
        self.store = store
    }

    /// The port the listener bound to, once advertising.
    public var listenerPort: NWEndpoint.Port? { listener?.port }

    public func start() {
        guard listener == nil else { return }
        do {
            let listener = try NWListener(using: CompanionConnection.parameters())
            let txt = NWTXTRecord([CompanionProtocol.txtTVIDKey: tvID])
            listener.service = NWListener.Service(name: tvName, type: CompanionProtocol.bonjourType, domain: nil, txtRecord: txt)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.handleListenerState(state) }
            }
            listener.newConnectionHandler = { [weak self] nw in
                Task { @MainActor in self?.accept(nw) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            lastError = "Couldn't start the companion listener: \(error.localizedDescription)"
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isAdvertising = false
        for p in pending.values { p.conn.cancel() }
        for c in authed.values { c.cancel() }
        pending.removeAll()
        authed.removeAll()
        connectedDevices.removeAll()
    }

    /// Call when the TV shows its pairing screen. Shows a fresh code.
    public func openPairing() {
        pairingCode = CompanionProtocol.makePairingCode()
        lastPairedDevice = nil
        isPairingOpen = true
    }

    /// Call when the pairing screen goes away.
    public func closePairing() {
        isPairingOpen = false
        pairingCode = CompanionProtocol.makePairingCode()
    }

    public func forgetAllDevices() {
        store.removeAll()
        for c in authed.values { c.cancel() }
        authed.removeAll()
        connectedDevices.removeAll()
    }

    public func updateNodeURL(_ url: URL) {
        nodeURL = url
    }

    public func publish(_ nowPlaying: CompanionMessage.NowPlaying?) {
        self.nowPlaying = nowPlaying
        for c in authed.values { c.send(.nowPlaying(nowPlaying)) }
    }

    // MARK: Listener / connections

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            isAdvertising = true
            lastError = nil
        case .failed(let error):
            isAdvertising = false
            lastError = "The companion listener stopped: \(error.localizedDescription)"
            listener?.cancel()
            listener = nil
        case .cancelled:
            isAdvertising = false
        default:
            break
        }
    }

    private func accept(_ nw: NWConnection) {
        let conn = CompanionConnection(connection: nw, queue: .main)
        pending[ObjectIdentifier(conn)] = (conn, CompanionProtocol.makeNonce())
        conn.start { [weak self, weak conn] event in
            Task { @MainActor in
                guard let self, let conn else { return }
                self.handle(event, from: conn)
            }
        }
    }

    private func handle(_ event: CompanionConnection.Event, from conn: CompanionConnection) {
        switch event {
        case .ready:
            if let nonce = pending[ObjectIdentifier(conn)]?.nonce {
                conn.send(.challenge(.init(tvID: tvID, tvName: tvName, nonce: nonce)))
            }
        case .closed:
            pending.removeValue(forKey: ObjectIdentifier(conn))
            if let id = authed.first(where: { $0.value === conn })?.key {
                authed.removeValue(forKey: id)
                connectedDevices.removeAll { $0.id == id }
            }
        case .message(let msg):
            handle(msg, from: conn)
        }
    }

    private func handle(_ msg: CompanionMessage, from conn: CompanionConnection) {
        let isAuthed = authed.values.contains { $0 === conn }
        switch msg {
        case .hello(let hello):
            authenticate(hello, conn: conn)
        case .ping:
            conn.send(.pong)
        case .play(let streamer):
            guard isAuthed else { return conn.sendThenClose(.rejected(reason: .notPaired)) }
            onCommand?(.play(streamer))
        case .stop:
            guard isAuthed else { return conn.sendThenClose(.rejected(reason: .notPaired)) }
            onCommand?(.stop)
        case .setChatOverlay(let visible):
            guard isAuthed else { return conn.sendThenClose(.rejected(reason: .notPaired)) }
            onCommand?(.setChatOverlay(visible))
        case .challenge, .welcome, .rejected, .nowPlaying, .pong:
            break // only the TV sends these
        }
    }

    private func authenticate(_ hello: CompanionMessage.Hello, conn: CompanionConnection) {
        guard let tvNonce = pending.removeValue(forKey: ObjectIdentifier(conn))?.nonce else {
            return // already authenticated, or a repeat hello; ignore
        }
        guard hello.protocolVersion == CompanionProtocol.version else {
            return conn.sendThenClose(.rejected(reason: .unsupportedVersion))
        }

        // Token proof: a returning device.
        if let proof = hello.proof {
            guard let token = store.token(for: hello.deviceID) else {
                return conn.sendThenClose(.rejected(reason: .pairingRequired))
            }
            let expected = CompanionProtocol.clientProof(token: token, tvNonce: tvNonce, deviceID: hello.deviceID, clientNonce: hello.clientNonce)
            guard CompanionProtocol.proofsMatch(proof, expected) else {
                return conn.sendThenClose(.rejected(reason: .pairingRequired))
            }
            let serverProof = CompanionProtocol.serverProof(token: token, tvNonce: tvNonce, clientNonce: hello.clientNonce)
            admit(hello, conn: conn, welcome: .init(tvID: tvID, tvName: tvName, nodeURL: nodeURL, newToken: nil, serverProof: serverProof))
            return
        }

        // Code pairing: a new device.
        guard let code = hello.pairingCode else {
            return conn.sendThenClose(.rejected(reason: .pairingRequired))
        }
        if let until = pairingLockedUntil, Date() < until {
            return conn.sendThenClose(.rejected(reason: .lockedOut))
        }
        guard isPairingOpen else {
            return conn.sendThenClose(.rejected(reason: .pairingClosed))
        }
        guard CompanionProtocol.proofsMatch(code, pairingCode) else {
            // Every wrong guess burns the code, so guesses can't pile up
            // against one value. Repeated failures lock pairing for a while.
            failedPairingAttempts += 1
            pairingCode = CompanionProtocol.makePairingCode()
            if failedPairingAttempts >= Self.maxFailedAttempts {
                failedPairingAttempts = 0
                pairingLockedUntil = Date().addingTimeInterval(Self.lockoutSeconds)
            }
            return conn.sendThenClose(.rejected(reason: .incorrectCode))
        }
        failedPairingAttempts = 0
        let token = CompanionProtocol.makeToken()
        store.save(token: token, for: hello.deviceID, name: hello.deviceName)
        lastPairedDevice = ConnectedDevice(id: hello.deviceID, name: hello.deviceName)
        isPairingOpen = false
        pairingCode = CompanionProtocol.makePairingCode()
        admit(hello, conn: conn, welcome: .init(tvID: tvID, tvName: tvName, nodeURL: nodeURL, newToken: token, serverProof: nil))
    }

    private func admit(_ hello: CompanionMessage.Hello, conn: CompanionConnection, welcome: CompanionMessage.Welcome) {
        if let previous = authed[hello.deviceID], previous !== conn { previous.cancel() }
        authed[hello.deviceID] = conn
        connectedDevices.removeAll { $0.id == hello.deviceID }
        connectedDevices.append(ConnectedDevice(id: hello.deviceID, name: hello.deviceName))
        conn.send(.welcome(welcome))
        conn.send(.nowPlaying(nowPlaying))
    }
}
