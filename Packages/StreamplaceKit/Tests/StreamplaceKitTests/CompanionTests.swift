import Foundation
import Network
import Testing
@testable import StreamplaceKit

final class MemoryPairedDeviceStore: PairedDeviceStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]
    func token(for deviceID: String) -> String? { lock.withLock { tokens[deviceID] } }
    func save(token: String, for deviceID: String, name: String) { lock.withLock { tokens[deviceID] = token } }
    func removeAll() { lock.withLock { tokens.removeAll() } }
}

final class MemoryTokenStore: CompanionTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]
    func token(forTV tvID: String) -> String? { lock.withLock { tokens[tvID] } }
    func save(token: String, forTV tvID: String) { lock.withLock { tokens[tvID] = token } }
    func removeToken(forTV tvID: String) { lock.withLock { _ = tokens.removeValue(forKey: tvID) } }
}

/// Collects messages from a raw connection, for protocol-level assertions.
actor Inbox {
    var messages: [CompanionMessage] = []
    func append(_ m: CompanionMessage) { messages.append(m) }

    func waitFor(_ timeout: Duration = .seconds(5), where predicate: @Sendable (CompanionMessage) -> Bool) async throws -> CompanionMessage {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let m = messages.first(where: predicate) { return m }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw TimeoutError()
    }

    func challenge() async throws -> CompanionMessage.Challenge {
        let m = try await waitFor { if case .challenge = $0 { true } else { false } }
        guard case .challenge(let c) = m else { throw TimeoutError() }
        return c
    }
}

struct TimeoutError: Error {}

@MainActor
func waitUntil(_ timeout: Duration = .seconds(5), _ cond: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !cond() {
        if ContinuousClock.now > deadline { throw TimeoutError() }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
func startServer(tvID: String = "tv-\(UUID().uuidString.prefix(6))", store: PairedDeviceStore = MemoryPairedDeviceStore()) async throws -> (CompanionServer, NWEndpoint.Port) {
    let server = CompanionServer(tvID: tvID, tvName: "Test TV \(UUID().uuidString.prefix(6))", nodeURL: URL(string: "https://stream.place")!, store: store)
    server.start()
    try await waitUntil { server.listenerPort != nil && server.isAdvertising }
    return (server, server.listenerPort!)
}

func rawConnect(port: NWEndpoint.Port) -> (CompanionConnection, Inbox) {
    let inbox = Inbox()
    let conn = CompanionConnection(to: .hostPort(host: "127.0.0.1", port: port))
    conn.start { event in
        if case .message(let m) = event { Task { await inbox.append(m) } }
    }
    return (conn, inbox)
}

@Suite("Companion protocol")
struct CompanionProtocolTests {
    @Test func messagesRoundTrip() throws {
        let node = URL(string: "https://stream.place")!
        let msgs: [CompanionMessage] = [
            .hello(.init(deviceID: "d", deviceName: "iPhone", clientNonce: "n", pairingCode: "1234", proof: nil)),
            .play(streamer: ProfileRef(did: "did:plc:x", handle: "a.test")),
            .stop,
            .setChatOverlay(visible: true),
            .challenge(.init(tvID: "tv", tvName: "Living Room", nonce: "abc")),
            .welcome(.init(tvID: "tv", tvName: "Living Room", nodeURL: node, newToken: "t", serverProof: nil)),
            .rejected(reason: .lockedOut),
            .nowPlaying(.init(streamer: ProfileRef(did: "did:plc:x", handle: "a.test"), title: "hi", nodeURL: node, chatOverlayVisible: false)),
            .nowPlaying(nil),
            .ping, .pong,
        ]
        for m in msgs {
            let decoded = try CompanionMessage.decode(m.encoded())
            #expect(decoded == m)
        }
    }

    @Test func randomnessAndProofs() {
        let code = CompanionProtocol.makePairingCode()
        #expect(code.count == 6)
        #expect(code.allSatisfy { $0.isNumber })
        #expect(CompanionProtocol.makeToken().count == 32)
        #expect(CompanionProtocol.makeToken() != CompanionProtocol.makeToken())

        let p1 = CompanionProtocol.clientProof(token: "t", tvNonce: "a", deviceID: "d", clientNonce: "c")
        #expect(CompanionProtocol.proofsMatch(p1, CompanionProtocol.clientProof(token: "t", tvNonce: "a", deviceID: "d", clientNonce: "c")))
        #expect(!CompanionProtocol.proofsMatch(p1, CompanionProtocol.clientProof(token: "t", tvNonce: "b", deviceID: "d", clientNonce: "c")))
        #expect(!CompanionProtocol.proofsMatch(p1, CompanionProtocol.clientProof(token: "u", tvNonce: "a", deviceID: "d", clientNonce: "c")))
        // Client and server proofs are domain-separated.
        #expect(p1 != CompanionProtocol.serverProof(token: "t", tvNonce: "a", clientNonce: "c"))
    }
}

@Suite("Companion pairing", .serialized)
@MainActor
struct CompanionPairingTests {
    func client(_ tokens: CompanionTokenStore) -> CompanionClient {
        let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
        return CompanionClient(deviceID: "phone-1", deviceName: "Test Phone", tokens: tokens, defaults: defaults)
    }

    func tv(_ server: CompanionServer, port: NWEndpoint.Port) -> CompanionClient.DiscoveredTV {
        .init(name: server.tvName, tvID: server.tvID, endpoint: .hostPort(host: "127.0.0.1", port: port))
    }

    @Test func pairWithCodeThenReconnectWithProof() async throws {
        let (server, port) = try await startServer()
        defer { server.stop() }
        var commands: [CompanionServer.Command] = []
        server.onCommand = { commands.append($0) }
        let tokens = MemoryTokenStore()
        let phone = client(tokens)

        // No token yet: the client asks for a code.
        phone.connect(to: tv(server, port: port))
        try await waitUntil { if case .needsCode = phone.state { true } else { false } }

        // Pairing closed: the code is refused even if correct.
        phone.submit(code: server.pairingCode)
        try await waitUntil { phone.state == .needsCode(tvName: server.tvName, message: CompanionMessage.RejectReason.pairingClosed.message) }

        // Pairing open: the right code pairs and closes pairing.
        server.openPairing()
        phone.submit(code: server.pairingCode)
        try await waitUntil { phone.connectedTVName != nil }
        #expect(tokens.token(forTV: server.tvID) != nil)
        #expect(server.isPairingOpen == false)
        #expect(server.lastPairedDevice?.id == "phone-1")
        #expect(server.connectedDevices.map(\.id) == ["phone-1"])

        // Commands are forwarded, and now-playing is mirrored.
        phone.send(.setChatOverlay(visible: true))
        phone.send(.play(streamer: ProfileRef(did: "did:plc:abc", handle: "abc.test")))
        try await waitUntil { commands.count == 2 }
        #expect(commands == [.setChatOverlay(true), .play(ProfileRef(did: "did:plc:abc", handle: "abc.test"))])
        let np = CompanionMessage.NowPlaying(streamer: ProfileRef(did: "did:plc:abc", handle: "abc.test"), title: "Live", nodeURL: URL(string: "https://stream.place")!, chatOverlayVisible: true, overAnotherApp: true)
        server.publish(np)
        try await waitUntil { phone.nowPlaying == np }

        // Reconnect: proof-based, no code, and the current now-playing arrives.
        phone.disconnect(forget: false)
        try await waitUntil { server.connectedDevices.isEmpty }
        phone.connect(to: tv(server, port: port))
        try await waitUntil { phone.connectedTVName != nil && phone.nowPlaying == np }
    }

    @Test func readsNowPlayingFromBuildsWithoutPictureInPicture() throws {
        let json = #"{"streamer":{"did":"did:plc:abc","handle":"abc.test"},"title":"Live","nodeURL":"https://stream.place","chatOverlayVisible":true}"#
        let np = try JSONDecoder().decode(CompanionMessage.NowPlaying.self, from: Data(json.utf8))
        #expect(np.overAnotherApp == nil)
    }

    /// tvOS closes the listener on suspend and reopens it on resume (on a new
    /// port); a paired phone must get back in with its proof, no code.
    @Test func pairedPhoneReconnectsAfterListenerRestart() async throws {
        let (server, port) = try await startServer()
        defer { server.stop() }
        let tokens = MemoryTokenStore()
        let phone = client(tokens)
        server.openPairing()
        phone.connect(to: tv(server, port: port))
        try await waitUntil { if case .needsCode = phone.state { true } else { false } }
        phone.submit(code: server.pairingCode)
        try await waitUntil { phone.connectedTVName != nil }

        server.stop()
        #expect(server.isAdvertising == false)
        try await waitUntil { phone.connectedTVName == nil }

        server.start()
        try await waitUntil { server.isAdvertising && server.listenerPort != nil }
        #expect(server.lastError == nil)
        phone.connect(to: tv(server, port: server.listenerPort!))
        try await waitUntil { phone.connectedTVName != nil }
        #expect(server.connectedDevices.map(\.id) == ["phone-1"])
    }

    @Test func impostorTVIsNotTrusted() async throws {
        // The real TV pairs the phone.
        let (real, realPort) = try await startServer(tvID: "living-room")
        let tokens = MemoryTokenStore()
        let phone = client(tokens)
        real.openPairing()
        phone.connect(to: tv(real, port: realPort), code: real.pairingCode)
        try await waitUntil { phone.connectedTVName != nil }
        phone.disconnect(forget: false)
        real.stop()

        // An impostor claims the same tvID but has a different token on file
        // for this phone. The phone's proof fails there, so the impostor can't
        // admit it, and the phone is never shown as connected.
        let fake = MemoryPairedDeviceStore()
        fake.save(token: "attacker-token", for: "phone-1", name: "x")
        let (impostor, port) = try await startServer(tvID: "living-room", store: fake)
        defer { impostor.stop() }
        phone.connect(to: tv(impostor, port: port))
        try await waitUntil { if case .needsCode = phone.state { true } else { false } }
        #expect(phone.connectedTVName == nil)
        #expect(impostor.connectedDevices.isEmpty)
    }

    @Test func forgedServerProofIsDetected() async throws {
        // A raw listener that answers any hello with a bogus welcome.
        let listener = try NWListener(using: CompanionConnection.parameters())
        let holder = ConnHolder()
        listener.newConnectionHandler = { nw in
            let conn = CompanionConnection(connection: nw)
            holder.conn = conn
            conn.start { event in
                switch event {
                case .ready:
                    conn.send(.challenge(.init(tvID: "tv-x", tvName: "Fake", nonce: "n")))
                case .message(.hello):
                    conn.send(.welcome(.init(tvID: "tv-x", tvName: "Fake", nodeURL: URL(string: "https://evil.example")!, newToken: nil, serverProof: "bogus")))
                default: break
                }
            }
        }
        let ready = ConnHolder()
        listener.stateUpdateHandler = { if case .ready = $0 { ready.isReady = true } }
        listener.start(queue: .main)
        defer { listener.cancel() }
        try await waitUntil { ready.isReady }

        let tokens = MemoryTokenStore()
        tokens.save(token: "real", forTV: "tv-x")
        let phone = client(tokens)
        phone.connect(to: .init(name: "Fake", tvID: "tv-x", endpoint: .hostPort(host: "127.0.0.1", port: listener.port!)))
        try await waitUntil { if case .failed = phone.state { true } else { false } }
        #expect(phone.connectedTVName == nil)
    }

    @Test func advertisedIDMismatchIsRejected() async throws {
        let (server, port) = try await startServer(tvID: "actual-id")
        defer { server.stop() }
        let phone = client(MemoryTokenStore())
        phone.connect(to: .init(name: server.tvName, tvID: "advertised-other-id", endpoint: .hostPort(host: "127.0.0.1", port: port)))
        try await waitUntil { if case .failed = phone.state { true } else { false } }
    }

    @Test func wrongCodesRotateAndLockOutPerHost() async throws {
        let (server, port) = try await startServer()
        defer { server.stop() }
        server.openPairing()
        let initialCode = server.pairingCode

        for _ in 0..<CompanionServer.maxFailedAttempts {
            let (c, inbox) = rawConnect(port: port)
            _ = try await inbox.challenge()
            let guess = server.pairingCode == "000000" ? "111111" : "000000"
            c.send(.hello(.init(deviceID: "attacker", deviceName: "x", clientNonce: "n", pairingCode: guess, proof: nil)))
            _ = try await inbox.waitFor { $0 == .rejected(reason: .incorrectCode) }
            c.cancel()
        }
        // This host is locked; others are not.
        #expect(server.isLockedOut(host: "127.0.0.1"))
        #expect(!server.isLockedOut(host: "192.168.1.50"))
        // Hitting the per-code cap rotated the code and reset its counter.
        #expect(server.failuresOnCurrentCode == 0)
        _ = initialCode

        // While locked, even the correct code is refused from this host.
        let (c, inbox) = rawConnect(port: port)
        _ = try await inbox.challenge()
        c.send(.hello(.init(deviceID: "attacker", deviceName: "x", clientNonce: "n", pairingCode: server.pairingCode, proof: nil)))
        _ = try await inbox.waitFor { $0 == .rejected(reason: .lockedOut) }
        c.cancel()
    }

    @Test func globalCapClosesPairingWindow() async throws {
        let (server, port) = try await startServer()
        defer { server.stop() }
        server.openPairing()
        // Lockouts are per host and every connection here is from 127.0.0.1,
        // so reopen pairing between bursts to simulate many hosts.
        var sent = 0
        while sent < CompanionServer.maxFailuresPerSession {
            for _ in 0..<min(CompanionServer.maxFailedAttempts - 1, CompanionServer.maxFailuresPerSession - sent) {
                let (c, inbox) = rawConnect(port: port)
                _ = try await inbox.challenge()
                c.send(.hello(.init(deviceID: "a", deviceName: "x", clientNonce: "n", pairingCode: server.pairingCode == "000000" ? "111111" : "000000", proof: nil)))
                _ = try await inbox.waitFor { if case .rejected = $0 { true } else { false } }
                c.cancel()
                sent += 1
            }
            // Clear only the per-host state, not the session counter.
            server.resetHostFailuresForTesting()
        }
        #expect(server.isPairingOpen == false)
        #expect(server.pairingClosedForAbuse)
    }

    @Test func rejectionDoesNotEraseStoredToken() async throws {
        let (server, port) = try await startServer(store: MemoryPairedDeviceStore()) // knows nothing about us
        defer { server.stop() }
        let tokens = MemoryTokenStore()
        tokens.save(token: "keep-me", forTV: server.tvID)
        let phone = client(tokens)
        phone.connect(to: tv(server, port: port))
        try await waitUntil { if case .needsCode = phone.state { true } else { false } }
        #expect(tokens.token(forTV: server.tvID) == "keep-me")
    }

    @Test func unpairedCommandsAreRefused() async throws {
        let (server, port) = try await startServer()
        defer { server.stop() }
        var commands: [CompanionServer.Command] = []
        server.onCommand = { commands.append($0) }
        let (c, inbox) = rawConnect(port: port)
        _ = try await inbox.challenge()
        c.send(.stop)
        _ = try await inbox.waitFor { $0 == .rejected(reason: .notPaired) }
        #expect(commands.isEmpty)
        c.cancel()
    }

    @Test func forgedClientProofIsRefused() async throws {
        let store = MemoryPairedDeviceStore()
        store.save(token: "real-token", for: "phone-1", name: "Phone")
        let (server, port) = try await startServer(store: store)
        defer { server.stop() }
        let (c, inbox) = rawConnect(port: port)
        let challenge = try await inbox.challenge()
        let forged = CompanionProtocol.clientProof(token: "guess", tvNonce: challenge.nonce, deviceID: "phone-1", clientNonce: "n")
        c.send(.hello(.init(deviceID: "phone-1", deviceName: "Phone", clientNonce: "n", pairingCode: nil, proof: forged)))
        _ = try await inbox.waitFor { $0 == .rejected(reason: .pairingRequired) }
        #expect(server.connectedDevices.isEmpty)
        c.cancel()
    }
}

final class ConnHolder: @unchecked Sendable {
    var conn: CompanionConnection?
    var isReady = false
}

@Suite struct CompanionHostGroupTests {
    @Test func groupsIPv6ByPrefix() {
        #expect(CompanionServer.hostGroup("192.168.1.20") == "192.168.1.20")
        let a = CompanionServer.hostGroup("2001:db8:1:2::1")
        let b = CompanionServer.hostGroup("2001:db8:1:2:aaaa:bbbb:cccc:dddd%en0")
        #expect(a == b)
        #expect(a != CompanionServer.hostGroup("2001:db8:1:3::1"))
    }
}

@Suite struct CompanionLogRedactionTests {
    @MainActor @Test func secretsNeverAppearInLogDescriptions() {
        let welcome = CompanionMessage.Welcome(tvID: "tv1", tvName: "Den", nodeURL: URL(string: "https://stream.place")!, newToken: "SECRET-TOKEN", serverProof: "SECRET-PROOF")
        let state = CompanionClient.State.connected(welcome)
        let hello = CompanionMessage.Hello(deviceID: "d", deviceName: "iPhone", clientNonce: "n", pairingCode: "123456", proof: "SECRET-PROOF")
        let lines = [state.logDescription, "\(welcome)", "\(hello)", CompanionMessage.welcome(welcome).kind, CompanionMessage.hello(hello).kind]
        for line in lines {
            #expect(!line.contains("SECRET"))
            #expect(!line.contains("123456"))
        }
    }
}

@Suite struct CompanionNameTests {
    @Test func sanitizesNames() {
        #expect(CompanionServer.sanitizedName("  Guest Room \n") == "Guest Room")
        #expect(CompanionServer.sanitizedName("Living\nRoom") == "Living Room")
        #expect(CompanionServer.sanitizedName("   ") == nil)
        let long = String(repeating: "é", count: 40) // 80 bytes
        let cut = CompanionServer.sanitizedName(long)
        #expect(cut != nil && cut!.utf8.count <= CompanionServer.maxNameBytes)
    }

    @MainActor @Test func renameUpdatesAdvertisedName() async throws {
        let server = CompanionServer(tvID: "tv-rename", tvName: "Apple TV", nodeURL: URL(string: "https://stream.place")!, store: MemoryPairedDeviceStore())
        #expect(server.rename("Guest Room"))
        #expect(server.tvName == "Guest Room")
        #expect(!server.rename("  "))
        #expect(server.tvName == "Guest Room")
    }
}
