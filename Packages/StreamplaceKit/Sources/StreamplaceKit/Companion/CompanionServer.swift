import Foundation
import Network
import Observation

/// Persists which companion devices have been paired with this TV.
public protocol PairedDeviceStore: Sendable {
    func token(for deviceID: String) -> String?
    func save(token: String, for deviceID: String, name: String)
    func removeAll()
}

/// UserDefaults-backed store. Tokens are low-value (they only grant remote
/// control over the local network) so Keychain is not required.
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

/// TV-side companion server: advertises over Bonjour, authenticates phones via
/// a pairing code or stored token, broadcasts now-playing, and surfaces remote
/// commands.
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
    public private(set) var connectedDevices: [ConnectedDevice] = []
    public private(set) var isAdvertising = false
    public private(set) var lastError: String?

    public var onCommand: ((Command) -> Void)?

    public let tvID: String
    public let tvName: String
    private let store: PairedDeviceStore
    private var nodeURL: URL
    private var listener: NWListener?
    private var pending: [ObjectIdentifier: CompanionConnection] = [:]
    private var authed: [String: CompanionConnection] = [:]
    private var nowPlaying: CompanionMessage.NowPlaying?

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
            listener.service = NWListener.Service(name: tvName, type: CompanionProtocol.bonjourType)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.handleListenerState(state) }
            }
            listener.newConnectionHandler = { [weak self] nw in
                Task { @MainActor in self?.accept(nw) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            lastError = "Couldn't start companion listener: \(error.localizedDescription)"
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isAdvertising = false
        for c in pending.values { c.cancel() }
        for c in authed.values { c.cancel() }
        pending.removeAll()
        authed.removeAll()
        connectedDevices.removeAll()
    }

    public func regeneratePairingCode() {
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

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            isAdvertising = true
            lastError = nil
        case .failed(let error):
            isAdvertising = false
            lastError = "Companion listener failed: \(error.localizedDescription)"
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
        let key = ObjectIdentifier(conn)
        pending[key] = conn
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
            break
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
        let deviceID = authed.first(where: { $0.value === conn })?.key
        switch msg {
        case .hello(let hello):
            authenticate(hello, conn: conn)
        case .ping:
            conn.send(.pong)
        case .play(let streamer):
            guard deviceID != nil else { return conn.send(.rejected(reason: "Not paired")) }
            onCommand?(.play(streamer))
        case .stop:
            guard deviceID != nil else { return conn.send(.rejected(reason: "Not paired")) }
            onCommand?(.stop)
        case .setChatOverlay(let visible):
            guard deviceID != nil else { return conn.send(.rejected(reason: "Not paired")) }
            onCommand?(.setChatOverlay(visible))
        case .welcome, .rejected, .nowPlaying, .pong:
            break // server never receives these
        }
    }

    private func authenticate(_ hello: CompanionMessage.Hello, conn: CompanionConnection) {
        guard hello.protocolVersion == CompanionProtocol.version else {
            conn.send(.rejected(reason: "Unsupported protocol version \(hello.protocolVersion). Update the app."))
            return
        }
        let known = store.token(for: hello.deviceID)
        let tokenOK = known != nil && hello.token == known
        let codeOK = hello.pairingCode == pairingCode
        guard tokenOK || codeOK else {
            conn.send(.rejected(reason: hello.pairingCode == nil ? "Pairing required" : "Incorrect code"))
            return
        }
        let token = known ?? CompanionProtocol.makeToken()
        if known == nil { store.save(token: token, for: hello.deviceID, name: hello.deviceName) }
        if codeOK { regeneratePairingCode() } // single-use code

        if let previous = authed[hello.deviceID], previous !== conn { previous.cancel() }
        pending.removeValue(forKey: ObjectIdentifier(conn))
        authed[hello.deviceID] = conn
        connectedDevices.removeAll { $0.id == hello.deviceID }
        connectedDevices.append(ConnectedDevice(id: hello.deviceID, name: hello.deviceName))

        conn.send(.welcome(.init(tvID: tvID, tvName: tvName, token: token, nodeURL: nodeURL)))
        conn.send(.nowPlaying(nowPlaying))
    }
}
