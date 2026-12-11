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

/// Collects messages from a raw client connection for assertions.
actor Inbox {
    var messages: [CompanionMessage] = []
    var ready = false
    func append(_ m: CompanionMessage) { messages.append(m) }
    func markReady() { ready = true }

    func waitFor(_ timeout: Duration = .seconds(5), where predicate: @Sendable (CompanionMessage) -> Bool) async throws -> CompanionMessage {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let m = messages.first(where: predicate) { return m }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CancellationError()
    }

    func waitReady() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        if !ready { throw CancellationError() }
    }
}

@Suite("Companion protocol")
struct CompanionTests {
    @Test func messagesRoundTrip() throws {
        let msgs: [CompanionMessage] = [
            .hello(.init(deviceID: "d", deviceName: "iPhone", pairingCode: "1234", token: nil)),
            .play(streamer: ProfileRef(did: "did:plc:x", handle: "a.test")),
            .stop,
            .setChatOverlay(visible: true),
            .welcome(.init(tvID: "tv", tvName: "Living Room", token: "t", nodeURL: URL(string: "https://stream.place")!)),
            .rejected(reason: "nope"),
            .nowPlaying(.init(streamer: ProfileRef(did: "did:plc:x", handle: "a.test"), title: "hi", nodeURL: URL(string: "https://stream.place")!, chatOverlayVisible: false)),
            .nowPlaying(nil),
            .ping, .pong,
        ]
        for m in msgs {
            let decoded = try CompanionMessage.decode(m.encoded())
            #expect(decoded == m)
        }
    }

    @Test func pairingCodeShape() {
        let code = CompanionProtocol.makePairingCode()
        #expect(code.count == 4)
        #expect(code.allSatisfy { $0.isNumber })
        #expect(CompanionProtocol.makeToken().count >= 30)
    }

    @MainActor
    @Test func pairThenReconnectWithToken() async throws {
        let store = MemoryPairedDeviceStore()
        let server = CompanionServer(tvID: "tv1", tvName: "Test TV \(UUID().uuidString.prefix(6))", nodeURL: URL(string: "https://stream.place")!, store: store)
        var commands: [CompanionServer.Command] = []
        server.onCommand = { commands.append($0) }
        server.start()
        defer { server.stop() }

        let port = try await waitForPort(server)

        // 1. Wrong code is rejected.
        let (c0, inbox0) = try await connect(port: port)
        c0.send(.hello(.init(deviceID: "phone", deviceName: "Phone", pairingCode: "XXXX", token: nil)))
        let r0 = try await inbox0.waitFor { if case .rejected = $0 { true } else { false } }
        #expect(r0 == .rejected(reason: "Incorrect code"))
        c0.cancel()

        // 2. Correct code → welcome + nowPlaying(nil), code rotates.
        let code = server.pairingCode
        let (c1, inbox1) = try await connect(port: port)
        c1.send(.hello(.init(deviceID: "phone", deviceName: "Phone", pairingCode: code, token: nil)))
        let w = try await inbox1.waitFor { if case .welcome = $0 { true } else { false } }
        guard case .welcome(let welcome) = w else { Issue.record("no welcome"); return }
        #expect(welcome.tvID == "tv1")
        _ = try await inbox1.waitFor { $0 == .nowPlaying(nil) }
        #expect(server.connectedDevices.map(\.id) == ["phone"])

        // Commands are forwarded.
        c1.send(.setChatOverlay(visible: true))
        c1.send(.play(streamer: ProfileRef(did: "did:plc:abc", handle: "abc.test")))
        try await waitUntil { commands.count == 2 }
        #expect(commands == [.setChatOverlay(true), .play(ProfileRef(did: "did:plc:abc", handle: "abc.test"))])

        // Now-playing broadcasts reach the phone.
        let np = CompanionMessage.NowPlaying(streamer: ProfileRef(did: "did:plc:abc", handle: "abc.test"), title: "Live", nodeURL: URL(string: "https://stream.place")!, chatOverlayVisible: true)
        server.publish(np)
        _ = try await inbox1.waitFor { $0 == .nowPlaying(np) }
        c1.cancel()

        // 3. Reconnect with the token, no code needed; gets current nowPlaying.
        let (c2, inbox2) = try await connect(port: port)
        c2.send(.hello(.init(deviceID: "phone", deviceName: "Phone", pairingCode: nil, token: welcome.token)))
        _ = try await inbox2.waitFor { if case .welcome = $0 { true } else { false } }
        _ = try await inbox2.waitFor { $0 == .nowPlaying(np) }
        c2.cancel()

        // 4. Unpaired commands are refused.
        let (c3, inbox3) = try await connect(port: port)
        c3.send(.stop)
        _ = try await inbox3.waitFor { $0 == .rejected(reason: "Not paired") }
        c3.cancel()
        #expect(!commands.contains(.stop))
    }

    // MARK: helpers

    @MainActor
    private func waitForPort(_ server: CompanionServer) async throws -> NWEndpoint.Port {
        try await waitUntil { server.isAdvertising && server.listenerPort != nil }
        return server.listenerPort!
    }

    @MainActor
    private func waitUntil(_ timeout: Duration = .seconds(5), _ cond: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !cond() {
            if ContinuousClock.now > deadline { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func connect(port: NWEndpoint.Port) async throws -> (CompanionConnection, Inbox) {
        let inbox = Inbox()
        let conn = CompanionConnection(to: .hostPort(host: "127.0.0.1", port: port))
        conn.start { event in
            Task {
                switch event {
                case .ready: await inbox.markReady()
                case .message(let m): await inbox.append(m)
                case .closed: break
                }
            }
        }
        try await inbox.waitReady()
        return (conn, inbox)
    }
}
