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
        case multiview(MultiviewCommand)
    }

    public private(set) var pairingCode: String = CompanionProtocol.makePairingCode()
    /// Codes are accepted only while the TV is showing its pairing screen.
    public private(set) var isPairingOpen = false
    public private(set) var connectedDevices: [ConnectedDevice] = []
    public private(set) var isAdvertising = false
    public private(set) var lastError: String?
    /// Set when too many wrong codes closed the pairing window, so the TV can say why.
    public private(set) var pairingClosedForAbuse = false
    /// Set when a code pairing succeeds, so the pairing screen can dismiss itself.
    public private(set) var lastPairedDevice: ConnectedDevice?

    public var onCommand: ((Command) -> Void)?

    public let tvID: String
    /// The name phones see. Renaming re-registers the Bonjour service in place;
    /// pairings are keyed by `tvID`, so they survive a rename.
    public private(set) var tvName: String
    private let store: PairedDeviceStore
    private var nodeURL: URL
    private var listener: NWListener?
    /// Restarts after the listener fails. tvOS reclaims sockets while the app
    /// is suspended, so on resume the listener reports a defunct connection.
    private var listenerRestarts = 0
    private var listenerRestartTask: Task<Void, Never>?
    static let maxListenerRestarts = 6
    /// Connections that have been challenged but not yet authenticated,
    /// along with the nonce each was challenged with.
    private var pending: [ObjectIdentifier: (conn: CompanionConnection, nonce: String, opened: ContinuousClock.Instant, hostGroup: String)] = [:]
    private var authed: [String: CompanionConnection] = [:]
    private var nowPlaying: CompanionMessage.NowPlaying?
    /// Wrong guesses against the code currently on screen, from any peer.
    private(set) var failuresOnCurrentCode = 0
    /// Per-host failure counts and lockouts, so one noisy peer can't lock
    /// everyone else out of pairing.
    private var hostFailures: [String: (count: Int, lockedUntil: Date?)] = [:]

    /// Misses across all peers during the current pairing window.
    private(set) var failuresThisSession = 0

    /// Misses allowed per host before that host is locked out, and misses
    /// allowed against any one code before it rotates.
    static let maxFailedAttempts = 5
    static let lockoutSeconds: TimeInterval = 60
    /// Total misses (all peers) that close the pairing window. With a 6-digit
    /// code this caps an attacker at 20-in-a-million per window the user opens.
    static let maxFailuresPerSession = 20

    /// Unauthenticated connections must send a hello within this time.
    static let handshakeTimeout: Duration = .seconds(5)
    /// Caps on connections that haven't authenticated yet.
    static let maxPendingPerHost = 4
    static let maxPending = 32

    /// Whether `host` is currently locked out of code pairing.
    public func isLockedOut(host: String, now: Date = Date()) -> Bool {
        guard let until = hostFailures[host]?.lockedUntil else { return false }
        return now < until
    }

    public init(tvID: String, tvName: String, nodeURL: URL, store: PairedDeviceStore = UserDefaultsPairedDeviceStore()) {
        self.tvID = tvID
        self.tvName = Self.sanitizedName(tvName) ?? "Apple TV"
        self.nodeURL = nodeURL
        self.store = store
    }

    /// Bonjour service names are limited to 63 bytes of UTF-8.
    public nonisolated static let maxNameBytes = 63

    /// Cleans a user-entered name: trims whitespace, collapses newlines, and
    /// truncates to the Bonjour limit on a character boundary. Nil if empty.
    public nonisolated static func sanitizedName(_ raw: String) -> String? {
        var name = raw.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while name.utf8.count > maxNameBytes { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// Changes the advertised name. Returns false if the name is empty.
    @discardableResult
    public func rename(_ raw: String) -> Bool {
        guard let name = Self.sanitizedName(raw) else { return false }
        guard name != tvName else { return true }
        tvName = name
        CompanionLog.log("server: renamed to \(name)")
        listener?.service = makeService()
        return true
    }

    private func makeService() -> NWListener.Service {
        let txt = NWTXTRecord([CompanionProtocol.txtTVIDKey: tvID])
        return NWListener.Service(name: tvName, type: CompanionProtocol.bonjourType, domain: nil, txtRecord: txt)
    }

    /// The port the listener bound to, once advertising.
    public var listenerPort: NWEndpoint.Port? { listener?.port }

    public func start() {
        guard listener == nil else { return }
        do {
            let listener = try NWListener(using: CompanionConnection.parameters())
            listener.service = makeService()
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
        listenerRestartTask?.cancel()
        listenerRestartTask = nil
        listenerRestarts = 0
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
        failuresOnCurrentCode = 0
        failuresThisSession = 0
        hostFailures.removeAll()
        pairingClosedForAbuse = false
        lastPairedDevice = nil
        isPairingOpen = true
    }

    /// Call when the pairing screen goes away.
    public func closePairing() {
        isPairingOpen = false
        hostFailures.removeAll()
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
            listenerRestarts = 0
        case .failed(let error):
            isAdvertising = false
            listener?.cancel()
            listener = nil
            // Usually the socket went defunct while the app was suspended: start a
            // fresh listener (with backoff) and only surface the error if that keeps failing.
            guard listenerRestarts < Self.maxListenerRestarts else {
                lastError = "The companion listener stopped: \(error.localizedDescription)"
                return
            }
            let delay = listenerRestarts == 0 ? 0.5 : min(30.0, Double(1 << listenerRestarts))
            listenerRestarts += 1
            listenerRestartTask?.cancel()
            listenerRestartTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, self.listener == nil else { return }
                self.start()
            }
        case .cancelled:
            isAdvertising = false
        default:
            break
        }
    }

    private func accept(_ nw: NWConnection) {
        let conn = CompanionConnection(connection: nw, queue: .main)
        let group = Self.hostGroup(conn.remoteHost)
        // When over a cap, evict the oldest unauthenticated connection rather than
        // refusing the new one: a flood then only churns its own slots, and a real
        // phone (which authenticates within milliseconds) still gets through.
        if pending.values.filter({ $0.hostGroup == group }).count >= Self.maxPendingPerHost {
            evictOldestPending { $0.hostGroup == group }
        }
        if pending.count >= Self.maxPending {
            evictOldestPending { _ in true }
        }
        pending[ObjectIdentifier(conn)] = (conn, CompanionProtocol.makeNonce(), .now, group)
        CompanionLog.log("server: accept \(conn.remoteHost) pending=\(pending.count)")
        // Drop peers that connect and never authenticate.
        Task { @MainActor [weak self, weak conn] in
            try? await Task.sleep(for: Self.handshakeTimeout)
            guard let self, let conn, self.pending[ObjectIdentifier(conn)] != nil else { return }
            self.pending.removeValue(forKey: ObjectIdentifier(conn))
            conn.cancel()
        }
        conn.start { [weak self, weak conn] event in
            Task { @MainActor in
                guard let self, let conn else { return }
                self.handle(event, from: conn)
            }
        }
    }

    private func evictOldestPending(where match: ((conn: CompanionConnection, nonce: String, opened: ContinuousClock.Instant, hostGroup: String)) -> Bool) {
        guard let (key, oldest) = pending.filter({ match($0.value) }).min(by: { $0.value.opened < $1.value.opened }) else { return }
        pending.removeValue(forKey: key)
        oldest.conn.cancel()
    }

    /// Groups peers for the per-host cap: an IPv4 address, or an IPv6 /64
    /// (one device can hold many addresses in its prefix).
    nonisolated static func hostGroup(_ host: String) -> String {
        let bare = host.split(separator: "%").first.map(String.init) ?? host
        guard bare.contains(":"), let v6 = IPv6Address(bare) else { return bare }
        return v6.rawValue.prefix(8).map { String(format: "%02x", $0) }.joined() + "::/64"
    }

    private func handle(_ event: CompanionConnection.Event, from conn: CompanionConnection) {
        if case .message(let m) = event { CompanionLog.log("server: recv \(m.kind) from \(conn.remoteHost)") }
        else { CompanionLog.log("server: event \(event.logDescription) from \(conn.remoteHost)") }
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
        case .multiview(let command):
            guard isAuthed else { return conn.sendThenClose(.rejected(reason: .notPaired)) }
            onCommand?(.multiview(command))
        case .challenge, .welcome, .rejected, .nowPlaying, .pong:
            break // only the TV sends these
        }
    }

    private func authenticate(_ hello: CompanionMessage.Hello, conn: CompanionConnection) {
        CompanionLog.log("server: hello from \(conn.remoteHost) device=\(hello.deviceName) v\(hello.protocolVersion) code=\(hello.pairingCode != nil) proof=\(hello.proof != nil) pending=\(pending[ObjectIdentifier(conn)] != nil) pairingOpen=\(isPairingOpen)")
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
        let host = conn.remoteHost
        if isLockedOut(host: host) {
            return conn.sendThenClose(.rejected(reason: .lockedOut))
        }
        guard isPairingOpen else {
            return conn.sendThenClose(.rejected(reason: .pairingClosed))
        }
        guard CompanionProtocol.proofsMatch(code, pairingCode) else {
            recordFailure(host: host)
            return conn.sendThenClose(.rejected(reason: .incorrectCode))
        }
        hostFailures.removeValue(forKey: host)
        failuresOnCurrentCode = 0
        let token = CompanionProtocol.makeToken()
        store.save(token: token, for: hello.deviceID, name: hello.deviceName)
        lastPairedDevice = ConnectedDevice(id: hello.deviceID, name: hello.deviceName)
        isPairingOpen = false
        pairingCode = CompanionProtocol.makePairingCode()
        admit(hello, conn: conn, welcome: .init(tvID: tvID, tvName: tvName, nodeURL: nodeURL, newToken: token, serverProof: nil))
    }

    func resetHostFailuresForTesting() {
        hostFailures.removeAll()
    }

    private func recordFailure(host: String) {
        var entry = hostFailures[host] ?? (0, nil)
        entry.count += 1
        if entry.count >= Self.maxFailedAttempts {
            entry = (0, Date().addingTimeInterval(Self.lockoutSeconds))
        }
        hostFailures[host] = entry
        failuresThisSession += 1
        if failuresThisSession >= Self.maxFailuresPerSession {
            isPairingOpen = false
            pairingClosedForAbuse = true
            hostFailures.removeAll()
        }
        // Cap the total guesses any single code can absorb, across all peers.
        failuresOnCurrentCode += 1
        if failuresOnCurrentCode >= Self.maxFailedAttempts {
            failuresOnCurrentCode = 0
            pairingCode = CompanionProtocol.makePairingCode()
        }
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
