import Foundation
import Testing
@testable import StreamplaceKit

private func frame(_ json: String) throws -> ChatEvent? {
    try ChatEvent.decode(Data(json.utf8))
}

private let teleportFrame = """
{"$type":"place.stream.live.teleport","uri":"at://did:plc:src/place.stream.live.teleport/3abc","cid":"bafyv1",
 "streamer":"did:plc:target","startsAt":"2026-12-12T20:00:30.000Z","durationSeconds":600,
 "livestream":{"uri":"at://did:plc:src/place.stream.livestream/3xyz","cid":"bafyls"}}
"""

private struct MissingFrame: Error {}

private func teleportEvent() throws -> ChatEvent {
    guard let e = try frame(teleportFrame) else { throw MissingFrame() }
    return e
}

@Suite("Teleport")
struct TeleportTests {
    @Test func decodesTeleportRecord() throws {
        let event = try frame(teleportFrame)
        guard case .teleport(let t)? = event else {
            Issue.record("expected a teleport, got \(String(describing: event))")
            return
        }
        #expect(t.target == "did:plc:target")
        #expect(t.uri == "at://did:plc:src/place.stream.live.teleport/3abc")
        #expect(t.cid == "bafyv1")
        let expected = try #require(ISO8601.parse("2026-12-12T20:00:30Z"))
        #expect(t.startsAt == expected)
    }

    @Test func rejectsUntrustedTeleportFields() throws {
        let notDID = try frame(#"{"$type":"place.stream.live.teleport","streamer":"https://evil.example","startsAt":"2026-12-12T20:00:30Z"}"#)
        #expect(notDID == nil)
        let badDate = try frame(#"{"$type":"place.stream.live.teleport","streamer":"did:plc:t","startsAt":"soon"}"#)
        #expect(badDate == nil)
    }

    @Test func cancellationClearsTheCountdown() throws {
        var state = ChatState()
        state.apply(try teleportEvent())
        #expect(state.activeTeleport?.target == "did:plc:target")

        let cancel = try frame("""
        {"$type":"place.stream.livestream#teleportCanceled","teleportUri":"at://did:plc:src/place.stream.live.teleport/3abc","cid":"bafyv1","reason":"denied"}
        """)
        #expect(cancel == .teleportCanceled(uri: "at://did:plc:src/place.stream.live.teleport/3abc", cid: "bafyv1"))
        state.apply(.teleportCanceled(uri: "at://did:plc:src/place.stream.live.teleport/3abc", cid: "bafyv1"))
        #expect(state.activeTeleport == nil)

        // The same version replayed later (e.g. a buffered snapshot) stays canceled.
        state.apply(try teleportEvent())
        #expect(state.activeTeleport == nil)
    }

    @Test func cancellationOfAnotherTeleportIsIgnored() throws {
        var state = ChatState()
        state.apply(try teleportEvent())
        state.apply(.teleportCanceled(uri: "at://did:plc:src/place.stream.live.teleport/other", cid: "x"))
        #expect(state.activeTeleport != nil)
        // A different version of the same record doesn't cancel this one either.
        state.apply(.teleportCanceled(uri: "at://did:plc:src/place.stream.live.teleport/3abc", cid: "bafyOLD"))
        #expect(state.activeTeleport != nil)
        // Without a CID, every version is canceled.
        state.apply(.teleportCanceled(uri: "at://did:plc:src/place.stream.live.teleport/3abc", cid: nil))
        #expect(state.activeTeleport == nil)
        state.apply(try teleportEvent())
        #expect(state.activeTeleport == nil)
    }

    @Test func droppedConnectionForgetsTheTeleport() throws {
        var state = ChatState()
        state.apply(try teleportEvent())
        state.connectionLost()
        #expect(state.activeTeleport == nil)
        // The snapshot on reconnect restores it.
        state.apply(try teleportEvent())
        #expect(state.activeTeleport != nil)
    }

    @Test func arrivalBecomesOneSystemMessage() throws {
        let json = """
        {"$type":"place.stream.livestream#teleportArrival","teleportUri":"at://did:plc:src/place.stream.live.teleport/3abc",
         "source":{"did":"did:plc:src","handle":"source.test"},"viewerCount":12,"startsAt":"2026-12-12T20:00:30Z",
         "chatProfile":{"color":{"red":1,"green":2,"blue":3}}}
        """
        var state = ChatState()
        let decoded = try frame(json)
        let event = try #require(decoded)
        state.apply(event)
        state.apply(event) // the live event and the connect replay carry the same arrival
        #expect(state.messages.count == 1)
        let msg = try #require(state.messages.first)
        #expect(msg.isSystem)
        #expect(msg.record.text == "12 viewers teleported from @source.test's stream! Say hi!")
    }

    @Test func arrivalWording() {
        let one = TeleportArrival(teleportUri: "at://x", source: Author(did: "did:plc:s", handle: "s.test"), viewerCount: 1, startsAt: "")
        #expect(one.announcement == "1 viewer teleported from @s.test's stream! Say hi!")
        let none = TeleportArrival(teleportUri: "at://x", source: Author(did: "did:plc:s", handle: "s.test"), viewerCount: 0, startsAt: "")
        #expect(none.announcement == "Someone teleported from @s.test's stream! Say hi!")
    }

    @Test func countdown() {
        let start = Date(timeIntervalSince1970: 1000)
        let t = Teleport(uri: nil, cid: nil, target: "did:plc:t", startsAt: start)
        #expect(t.countdownText(at: start.addingTimeInterval(-75)) == "1:15")
        #expect(t.countdownText(at: start.addingTimeInterval(-0.4)) == "0:01")
        #expect(t.secondsRemaining(at: start.addingTimeInterval(5)) == 0)
    }

    @Test func resumeURL() {
        let api = StreamplaceAPI(nodeURL: URL(string: "https://stream.place")!)
        let url = api.websocketURL(streamer: "did:plc:abc",
                                   resumeTeleport: StrongRef(uri: "at://did:plc:abc/place.stream.live.teleport/3k", cid: "bafy"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "teleportUri" }?.value == "at://did:plc:abc/place.stream.live.teleport/3k")
        #expect(items.first { $0.name == "teleportCid" }?.value == "bafy")
        #expect(api.websocketURL(streamer: "did:plc:abc").query == nil)
    }
}

@Suite("Teleport edge cases")
struct TeleportEdgeTests {
    @Test func canceledVersionBlocksFrameWithoutCID() {
        var state = ChatState()
        state.apply(.teleportCanceled(uri: "at://s/place.stream.live.teleport/1", cid: "v1"))
        state.apply(.teleport(Teleport(uri: "at://s/place.stream.live.teleport/1", cid: nil, target: "did:plc:t", startsAt: Date())))
        #expect(state.activeTeleport == nil)
    }

    @Test func unparseableArrivalTimeLandsNow() {
        let arrival = TeleportArrival(teleportUri: "at://x", source: Author(did: "did:plc:s", handle: "s.test"),
                                      viewerCount: 2, startsAt: "soon")
        let now = Date()
        let msg = arrival.systemMessage(receivedAt: now)
        #expect(abs(msg.sortDate.timeIntervalSince(now)) < 1)
    }
}

@Suite("Teleport destination")
struct TeleportDestinationTests {
    private struct Offline: Error {}

    private actor Lookup {
        private(set) var calls = 0
        private let failures: Int
        init(failures: Int = 0) { self.failures = failures }
        func handle(_ did: String) throws -> String? {
            calls += 1
            if calls <= failures { throw Offline() }
            return "looked.up"
        }
    }

    private func teleport(in seconds: Double = 0) -> Teleport {
        Teleport(uri: nil, cid: nil, target: "did:plc:target", startsAt: Date().addingTimeInterval(seconds))
    }

    @Test func waitsForTheCountdown() async {
        let start = ContinuousClock.now
        let to = await teleport(in: 0.4).destination(knownHandle: { "known" }, lookup: { _ in nil })
        #expect(start.duration(to: .now) >= .milliseconds(350))
        #expect(to == ProfileRef(did: "did:plc:target", handle: "known"))
    }

    @Test func aKnownHandleNeedsNoLookup() async {
        let lookup = Lookup()
        _ = await teleport().destination(knownHandle: { "known" }, lookup: { try await lookup.handle($0) })
        let calls = await lookup.calls
        #expect(calls == 0)
    }

    @Test func retriesAFailedLookup() async {
        let lookup = Lookup(failures: 1)
        let to = await teleport().destination(knownHandle: { nil }, lookup: { try await lookup.handle($0) })
        #expect(to?.handle == "looked.up")
    }

    @Test func goesByDIDWhenTheLookupHangs() async {
        let to = await teleport().destination(knownHandle: { nil }, lookup: { _ in throw Offline() }, timeout: .milliseconds(100))
        #expect(to == ProfileRef(did: "did:plc:target", handle: "did:plc:target"))
    }

    @Test func aCancelledTeleportGoesNowhere() async {
        let t = teleport(in: 30)
        let task = Task { await t.destination(knownHandle: { "known" }, lookup: { _ in nil }) }
        task.cancel()
        let to = await task.value
        #expect(to == nil)
    }
}
