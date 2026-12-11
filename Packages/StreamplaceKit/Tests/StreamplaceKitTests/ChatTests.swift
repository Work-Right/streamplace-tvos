import Foundation
import Testing
@testable import StreamplaceKit

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

func burstEvents() throws -> [ChatEvent] {
    let raw = try JSONSerialization.jsonObject(with: fixture("chat-burst")) as! [Any]
    return try raw.compactMap { try ChatEvent.decode(JSONSerialization.data(withJSONObject: $0)) }
}

func message(_ uri: String, did: String = "did:plc:u", text: String = "x", at: String) -> ChatMessage {
    ChatMessage(uri: uri, cid: "c-\(uri)", author: Author(did: did, handle: "u.test"),
                record: ChatMessageRecord(text: text, createdAt: at, streamer: "did:plc:s", facets: nil, reply: nil),
                indexedAt: at)
}

@Suite("Chat decoding and state")
struct ChatTests {
    @Test func decodesBurst() throws {
        let events = try burstEvents()
        // problems are ignored; everything else (including the segment) decodes.
        #expect(events.count == 9)
        #expect(events.contains(.segment(hasBFrames: false)))
        var state = ChatState()
        state.apply(events)

        #expect(state.streamer?.name == "Test Streamer")
        #expect(state.streamer?.pronouns == "they/them")
        #expect(state.viewerCount == 11)
        #expect(state.livestream?.record.title == "testing the tv app")
        #expect(state.livestream?.record.activityText == "A Cozy Game")
        #expect(state.livestream?.record.displayTags == ["cozy"])
        #expect(state.isEnded == false)

        // Burst arrives newest-first; state is oldest-first.
        #expect(state.messages.map(\.record.text) == ["hi!", "@viewer1.test welcome! 👋", "check out https://example.com/a-link-here ok"])
        let reply = state.messages[1]
        #expect(reply.replyTo?.record.text == "hi!")
        #expect(reply.badges?.first?.kind == "streamer")
        #expect(reply.record.facets?.first?.features == [.mention(did: "did:plc:viewer1")])
        #expect(state.messages[2].chatProfile?.color == RGB(red: 221, green: 0, blue: 255))
        #expect(state.pinned?.record.text == "be nice in chat")
    }

    @Test func nanosecondTimestampsParse() {
        #expect(ISO8601.parse("2026-12-11T01:18:30.964746351Z") != nil)
        #expect(ISO8601.parse("2026-12-10T20:18:29.307-05:00") != nil)
        #expect(ISO8601.parse("2026-12-11T01:18:00Z") != nil)
        #expect(ISO8601.parse("garbage") == nil)
    }

    @Test func replayIsDeduplicated() throws {
        var state = ChatState()
        let events = try burstEvents()
        state.apply(events)
        state.apply(events) // reconnect replays history
        #expect(state.messages.count == 3)
    }

    @Test func deletionBlockAndHide() {
        var state = ChatState()
        state.apply(.message(message("a", did: "did:plc:troll", at: "2026-01-01T00:00:01Z")))
        state.apply(.message(message("b", at: "2026-01-01T00:00:02Z")))
        state.apply(.message(message("c", at: "2026-01-01T00:00:03Z")))

        // Deleted flag removes it.
        let deleted = ChatMessage(uri: "b", cid: "c-b", author: Author(did: "did:plc:u", handle: "u.test"),
                                  record: ChatMessageRecord(text: "x", createdAt: "2026-01-01T00:00:02Z", streamer: "s", facets: nil, reply: nil),
                                  indexedAt: "2026-01-01T00:00:02Z", deleted: true)
        state.apply(.message(deleted))
        #expect(state.messages.map(\.uri) == ["a", "c"])

        // Block removes past and future messages from that DID.
        state.apply(.block(blockedDID: "did:plc:troll"))
        state.apply(.message(message("d", did: "did:plc:troll", at: "2026-01-01T00:00:04Z")))
        #expect(state.messages.map(\.uri) == ["c"])

        // Hide removes one message.
        state.apply(.hidden(messageURI: "c"))
        #expect(state.messages.isEmpty)
    }

    @Test func outOfOrderInsertAndCap() {
        var state = ChatState()
        state.apply(.message(message("late", at: "2026-01-01T00:00:10Z")))
        state.apply(.message(message("early", at: "2026-01-01T00:00:01Z")))
        #expect(state.messages.map(\.uri) == ["early", "late"])

        for i in 0..<(ChatState.maxMessages + 20) {
            state.apply(.message(message("m\(i)", at: "2026-01-02T00:\(String(format: "%02d", i / 60 % 60)):\(String(format: "%02d", i % 60))Z")))
        }
        #expect(state.messages.count == ChatState.maxMessages)
        #expect(state.messages.last?.uri == "m\(ChatState.maxMessages + 19)")
    }

    @Test func pinAndUnpin() throws {
        var state = ChatState()
        state.apply(try burstEvents())
        #expect(state.pinned != nil)
        let unpin = try ChatEvent.decode(Data(#"{"$type":"place.stream.chat.pinnedRecord","deleted":true,"rkey":"p1"}"#.utf8))
        #expect(unpin == .unpinned)
        state.apply(unpin!)
        #expect(state.pinned == nil)
    }

    @Test func malformedFramesDontThrowForUnknownTypes() throws {
        #expect(try ChatEvent.decode(Data(#"{"$type":"place.stream.something.new","x":1}"#.utf8)) == nil)
        #expect(try ChatEvent.decode(Data(#"{"$type":"place.stream.error","code":"x","message":"boom"}"#.utf8)) == .error(code: "x", message: "boom"))
    }
}

@Suite("API")
struct APITests {
    let api = StreamplaceAPI(nodeURL: URL(string: "https://stream.place")!)

    @Test func decodesLiveUsers() throws {
        let r = try JSONDecoder().decode(LiveUsersResponse.self, from: fixture("getLiveUsers"))
        #expect(r.streams.count == 2)
        #expect(r.streams[0].title == "testing the tv app")
        #expect(r.streams[0].viewers == 10)
        #expect(r.streams[0].activityLabel == "Just Chatting")
        #expect(r.streams[1].title == "@other.test")
        #expect(r.streams[1].viewers == 0)
    }

    @Test func urls() {
        #expect(api.hlsURL(streamer: "did:plc:abc").absoluteString == "https://stream.place/xrpc/place.stream.playback.getLivePlaylist?streamer=did:plc:abc")
        #expect(api.websocketURL(streamer: "did:plc:abc").absoluteString == "wss://stream.place/api/websocket/did:plc:abc")
        #expect(api.thumbnailURL(streamer: "a.test", now: Date(timeIntervalSince1970: 1200)).absoluteString == "https://stream.place/api/playback/a.test/stream.jpg?ts=10")
        let local = StreamplaceAPI(nodeURL: URL(string: "http://192.168.1.5:38080")!)
        #expect(local.websocketURL(streamer: "x.test").absoluteString == "ws://192.168.1.5:38080/api/websocket/x.test")
    }

    @Test func normalizesNodeURLs() throws {
        #expect(try StreamplaceAPI.normalizeNodeURL(" stream.place/ ").absoluteString == "https://stream.place")
        #expect(try StreamplaceAPI.normalizeNodeURL("http://192.168.1.5:38080").absoluteString == "http://192.168.1.5:38080")
        #expect(throws: StreamplaceError.self) { try StreamplaceAPI.normalizeNodeURL("ftp://x") }
        #expect(throws: StreamplaceError.self) { try StreamplaceAPI.normalizeNodeURL("https://stream.place/some/path") }
        #expect(throws: StreamplaceError.self) { try StreamplaceAPI.normalizeNodeURL("") }
    }
}

@Suite("Facet safety")
struct FacetSafetyTests {
    @Test func validRangesMap() {
        let text = "hi 👋🏽 @a.test"
        let f = Facet(index: .init(byteStart: 12, byteEnd: 19), features: [.mention(did: "d")])
        let r = f.range(in: text)
        #expect(r.map { String(text[$0]) } == "@a.test")
    }

    @Test func hostileRangesAreRejected() {
        let text = "a👋🏽b" // the emoji + skin tone is 8 UTF-8 bytes, one Character
        // Splits inside the 4-byte wave scalar.
        #expect(Facet(index: .init(byteStart: 0, byteEnd: 3), features: []).range(in: text) == nil)
        // Splits between the wave and its skin-tone modifier (a scalar but not a Character boundary).
        #expect(Facet(index: .init(byteStart: 1, byteEnd: 5), features: []).range(in: text) == nil)
        // Out of bounds, negative, and empty/inverted.
        #expect(Facet(index: .init(byteStart: 0, byteEnd: 999), features: []).range(in: text) == nil)
        #expect(Facet(index: .init(byteStart: -1, byteEnd: 1), features: []).range(in: text) == nil)
        #expect(Facet(index: .init(byteStart: 2, byteEnd: 2), features: []).range(in: text) == nil)
        #expect(Facet(index: .init(byteStart: 3, byteEnd: 1), features: []).range(in: text) == nil)
        // Whole emoji is fine.
        #expect(Facet(index: .init(byteStart: 1, byteEnd: 9), features: []).range(in: text).map { String(text[$0]) } == "👋🏽")
    }

    @Test func linkSafety() {
        let ok = Facet.Feature.link(uri: "https://www.example.com/x")
        #expect(ok.safeLinkURL(visibleText: "example.com/x") != nil)
        #expect(ok.safeLinkURL(visibleText: "https://www.example.com/x") != nil)
        // Visible text names a different site.
        #expect(Facet.Feature.link(uri: "https://evil.example").safeLinkURL(visibleText: "mybank.com") == nil)
        // Non-web schemes are never tappable.
        #expect(Facet.Feature.link(uri: "javascript:alert(1)").safeLinkURL(visibleText: "javascript:alert(1)") == nil)
        #expect(Facet.Feature.link(uri: "tel:123").safeLinkURL(visibleText: "tel:123") == nil)
        #expect(Facet.Feature.mention(did: "d").safeLinkURL(visibleText: "x") == nil)
        // Substring tricks don't work: the shown host must match exactly.
        let evil = Facet.Feature.link(uri: "https://evil.com/")
        #expect(evil.safeLinkURL(visibleText: "bank.com/?evil.com") == nil)
        #expect(evil.safeLinkURL(visibleText: "evil.com.bank.com") == nil)
        #expect(evil.safeLinkURL(visibleText: "bank.com@evil.com") == nil)
        #expect(evil.safeLinkURL(visibleText: "click here evil.com") == nil)
        #expect(evil.safeLinkURL(visibleText: "EVIL.com/path") != nil)
    }
}
