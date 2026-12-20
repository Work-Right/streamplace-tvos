import CoreGraphics
import Foundation
import Testing
@testable import StreamplaceKit

private func ref(_ n: Int) -> ProfileRef { ProfileRef(did: "did:plc:s\(n)", handle: "s\(n).test") }

/// A lineup of streams 1…count, with their tile IDs.
private func lineup(_ count: Int, limit: Int = 4, layout: MultiviewLayout = .grid) -> (MultiviewState, [TileID]) {
    var s = MultiviewState(limit: limit, layout: layout)
    var ids: [TileID] = []
    for n in 0..<count { if let id = s.add(ref(n + 1)) { ids.append(id) } }
    return (s, ids)
}

@Suite("Multiview state")
struct MultiviewStateTests {
    @Test func addsUpToTheLimit() {
        var (s, ids) = lineup(4)
        #expect(ids.count == 4)
        let fifth = s.add(ref(5))
        #expect(fifth == nil)
        #expect(s.tiles.count == 4)
        let (three, _) = lineup(4, limit: 3)
        #expect(three.tiles.count == 3)
    }

    @Test func addingAStreamTwiceKeepsOneTile() {
        var (s, ids) = lineup(2)
        let again = s.add(ref(1))
        #expect(again == ids[0])
        #expect(s.tiles.count == 2)
    }

    @Test func onlyDIDsCanJoin() {
        var s = MultiviewState()
        let id = s.add(ProfileRef(did: "alice.test", handle: "alice.test"))
        #expect(id == nil)
        #expect(s.tiles.isEmpty)
    }

    @Test func canAddCountsOnlyNewStreams() {
        let (s, _) = lineup(3)
        #expect(s.canAdd([ref(4)]))
        #expect(s.canAdd([ref(1), ref(4)]))
        #expect(!s.canAdd([ref(4), ref(5)]))
        #expect(s.canAdd([ref(4), ref(4)]))
    }

    @Test func firstStreamIsAudibleAndLaterOnesMuted() {
        let (s, ids) = lineup(3)
        #expect(s.audible == ids[0])
    }

    @Test func clickHearsThenMutes() {
        var (s, ids) = lineup(3)
        s.click(ids[1])
        #expect(s.audible == ids[1])
        s.click(ids[1])
        #expect(s.audible == nil)
        #expect(s.lastHeard == ids[1])
        s.togglePlayPause()
        #expect(s.audible == ids[1])
        s.togglePlayPause()
        #expect(s.audible == nil)
    }

    @Test func removingTheAudibleStreamMovesSoundToTheBigOne() {
        var (s, ids) = lineup(3)
        s.hear(ids[2])
        s.remove(ids[2])
        #expect(s.audible == ids[0])
        #expect(s.lastHeard == ids[0])
    }

    @Test func removingWhileMutedStaysMuted() {
        var (s, ids) = lineup(3)
        s.hear(ids[2])
        s.mute()
        s.remove(ids[2])
        #expect(s.audible == nil)
        s.togglePlayPause()
        #expect(s.audible == ids[0])
    }

    @Test func fullScreenTakesTheSoundAndKeepsIt() {
        var (s, ids) = lineup(3)
        s.enterFullScreen(ids[1])
        #expect(s.fullScreen == ids[1])
        #expect(s.audible == ids[1])
        s.exitFullScreen()
        #expect(s.fullScreen == nil)
        #expect(s.audible == ids[1])
    }

    @Test func hearingAnotherStreamMovesFullScreen() {
        var (s, ids) = lineup(3)
        s.enterFullScreen(ids[1])
        s.hear(ids[2])
        #expect(s.fullScreen == ids[2])
        #expect(s.audible == ids[2])
    }

    @Test func removingTheFullScreenStreamLeavesFullScreen() {
        var (s, ids) = lineup(3)
        s.enterFullScreen(ids[1])
        s.remove(ids[1])
        #expect(s.fullScreen == nil)
        #expect(s.audible == ids[0])
    }

    @Test func changesBehindFullScreenDontLeaveIt() {
        var (s, ids) = lineup(2)
        s.enterFullScreen(ids[1])
        s.add(ref(3))
        s.setLayout(.stripAbove)
        s.makeBig(ids[0])
        #expect(s.fullScreen == ids[1])
        #expect(s.audible == ids[1])
    }

    @Test func makeBigSwapsAndKeepsTheOrder() {
        var (s, ids) = lineup(4, layout: .stripAbove)
        s.makeBig(ids[2])
        #expect(s.tiles.map(\.id) == [ids[2], ids[1], ids[0], ids[3]])
        #expect(s.big == ids[2])
        s.setLayout(.grid)
        #expect(s.tiles.map(\.id) == [ids[2], ids[1], ids[0], ids[3]])
    }

    @Test func makeBigInGridUsesTheLastStripLayout() {
        var (s, ids) = lineup(3)
        s.setLayout(.stripAbove)
        s.setLayout(.grid)
        s.makeBig(ids[1])
        #expect(s.layout == .stripAbove)
        var (fresh, other) = lineup(3)
        fresh.makeBig(other[1])
        #expect(fresh.layout == .stripBelow)
    }

    @Test func unknownLayoutIsIgnored() {
        var (s, _) = lineup(2)
        s.setLayout(.unknown)
        #expect(s.layout == .grid)
    }

    @Test func unknownTilesAreIgnored() {
        var (s, _) = lineup(3)
        let before = s
        s.hear(999); s.remove(999); s.makeBig(999); s.enterFullScreen(999); s.click(999)
        s.teleport(999, to: ref(9))
        #expect(s == before)
    }

    @Test func teleportKeepsTheTile() {
        var (s, ids) = lineup(3)
        s.enterFullScreen(ids[1])
        s.teleport(ids[1], to: ref(9))
        #expect(s.tiles[1].id == ids[1])
        #expect(s.tiles[1].streamer == ref(9))
        #expect(s.tiles[1].movedFrom == ref(2))
        #expect(s.audible == ids[1])
        #expect(s.fullScreen == ids[1])
    }

    @Test func teleportIntoTheLineupMerges() {
        var (s, ids) = lineup(4, layout: .stripBelow)
        s.enterFullScreen(ids[0])
        s.teleport(ids[0], to: ref(3))
        #expect(s.tiles.map(\.id) == [ids[2], ids[1], ids[3]])
        #expect(s.audible == ids[2])
        #expect(s.lastHeard == ids[2])
        #expect(s.fullScreen == ids[2])
        #expect(s.merged[ids[0]] == ids[2])
    }

    @Test func mergeOfAQuietTileLeavesTheRestAlone() {
        var (s, ids) = lineup(4)
        s.teleport(ids[3], to: ref(2))
        #expect(s.tiles.map(\.id) == Array(ids[0...2]))
        #expect(s.audible == ids[0])
    }

    @Test func teleportToItselfDoesNothing() {
        var (s, ids) = lineup(2)
        let before = s
        s.teleport(ids[0], to: ref(1))
        #expect(s == before)
    }

    @Test func clearEmptiesEverythingButKeepsTheLayoutAndNeverReusesIDs() {
        var (s, ids) = lineup(3, layout: .stripAbove)
        s.enterFullScreen(ids[0])
        s.clear()
        #expect(s.tiles.isEmpty)
        #expect(s.audible == nil)
        #expect(s.fullScreen == nil)
        #expect(s.layout == .stripAbove)
        let next = s.add(ref(1))
        #expect(next.map { !ids.contains($0) } == true)
        #expect(s.audible == next)
    }
}

@Suite("Multiview geometry")
struct MultiviewGeometryTests {
    static let tv = CGSize(width: 1920, height: 1080)
    static let layouts: [MultiviewLayout] = [.grid, .stripBelow, .stripAbove]

    @Test(arguments: layouts, [1, 2, 3, 4])
    func tilesFitWithoutOverlapping(layout: MultiviewLayout, count: Int) {
        // The TV, the TV with chat, and the phone's small map.
        for (size, chat) in [(Self.tv, 0.0), (Self.tv, 560.0), (CGSize(width: 340, height: 191), 0.0)] {
            let f = MultiviewGeometry.frames(in: size, count: count, layout: layout, limit: 4, chatWidth: chat, spacing: size.width / 120)
            #expect(f.tiles.count == count)
            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5)
            var all = f.tiles
            if let plus = f.plus { all.append(plus) }
            if let chat = f.chat { all.append(chat) }
            for (i, a) in all.enumerated() {
                #expect(bounds.contains(a))
                #expect(a.width > 0 && a.height > 0)
                for b in all[(i + 1)...] {
                    let overlap = a.insetBy(dx: 0.5, dy: 0.5).intersects(b.insetBy(dx: 0.5, dy: 0.5))
                    #expect(!overlap)
                }
            }
            for t in f.tiles { #expect(abs(t.width / t.height - 16.0 / 9) < 0.01) }
        }
    }

    @Test(arguments: layouts)
    func plusAppearsOnlyWhenThereIsRoom(layout: MultiviewLayout) {
        for count in 1...4 {
            let f = MultiviewGeometry.frames(in: Self.tv, count: count, layout: layout, limit: 4, spacing: 16)
            #expect((f.plus != nil) == (count < 4))
        }
        let full = MultiviewGeometry.frames(in: Self.tv, count: 3, layout: layout, limit: 3, spacing: 16)
        #expect(full.plus == nil)
    }

    @Test func stripSidesAndSizes() {
        let below = MultiviewGeometry.frames(in: Self.tv, count: 4, layout: .stripBelow, limit: 4, spacing: 16)
        let above = MultiviewGeometry.frames(in: Self.tv, count: 4, layout: .stripAbove, limit: 4, spacing: 16)
        #expect(below.tiles[0].maxY < below.tiles[1].minY)
        #expect(above.tiles[0].minY > above.tiles[1].maxY)
        #expect(below.tiles[0].width > below.tiles[1].width * 2.5)
    }

    @Test func gridTilesAreEqual() {
        let f = MultiviewGeometry.frames(in: Self.tv, count: 4, layout: .grid, limit: 4, spacing: 16)
        #expect(Set(f.tiles.map { Int($0.width.rounded()) }).count == 1)
    }

    @Test func fullScreenLeavesRoomForChat() {
        let plain = MultiviewGeometry.fullScreen(in: Self.tv)
        #expect(plain == CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let chat = MultiviewGeometry.fullScreen(in: Self.tv, chatWidth: 560, spacing: 16)
        #expect(chat.maxX <= 1920 - 560)
        #expect(abs(chat.width / chat.height - 16.0 / 9) < 0.01)
    }
}

@Suite("Multiview messages")
struct MultiviewMessageTests {
    private let node = URL(string: "https://stream.place")!

    private func snapshot(_ state: MultiviewState) -> MultiviewSnapshot {
        MultiviewSnapshot(state: state, chatVisible: true) { (title: "Title \($0.id)", status: .playing) }
    }

    /// Encodes a message, lets `edit` change its JSON, and decodes the result.
    private func reDecode(_ message: CompanionMessage, edit: (inout String) -> Void) throws -> CompanionMessage {
        var json = String(decoding: try message.encoded(), as: UTF8.self)
        edit(&json)
        return try CompanionMessage.decode(Data(json.utf8))
    }

    @Test func roundTrip() throws {
        var (s, ids) = lineup(4)
        s.teleport(ids[3], to: ref(9))
        s.teleport(ids[2], to: ref(1))
        s.enterFullScreen(ids[1])
        let commands: [MultiviewCommand] = [
            .add(streamer: ref(1)), .remove(tile: 1), .hear(tile: 2), .mute, .makeBig(tile: 3),
            .setLayout(.stripAbove), .fullScreen(tile: 1), .exitFullScreen, .setChat(visible: true),
        ]
        var messages = commands.map { CompanionMessage.multiview($0) }
        messages.append(.nowPlaying(.init(streamer: ref(2), title: "t", nodeURL: node, chatOverlayVisible: false, multiview: snapshot(s))))
        for m in messages {
            let back = try CompanionMessage.decode(m.encoded())
            #expect(back == m)
        }
    }

    @Test func messagesFromOlderBuildsStillDecode() throws {
        let np = #"{"nowPlaying":{"_0":{"streamer":{"did":"did:plc:x","handle":"x"},"title":"t","nodeURL":"https://stream.place","chatOverlayVisible":true}}}"#
        let welcome = #"{"welcome":{"_0":{"tvID":"tv","tvName":"TV","nodeURL":"https://stream.place","newToken":"t"}}}"#
        guard case .nowPlaying(let playing?) = try CompanionMessage.decode(Data(np.utf8)),
              case .welcome(let w) = try CompanionMessage.decode(Data(welcome.utf8)) else {
            Issue.record("wrong message kinds"); return
        }
        #expect(playing.multiview == nil)
        #expect(w.features == nil)
    }

    @Test func unknownLayoutAndStatusDontSinkTheMessage() throws {
        let message = CompanionMessage.nowPlaying(.init(streamer: ref(1), title: "t", nodeURL: node, chatOverlayVisible: false,
                                                        multiview: snapshot(lineup(2).0)))
        let back = try reDecode(message) {
            $0 = $0.replacingOccurrences(of: "\"grid\"", with: "\"hexagons\"").replacingOccurrences(of: "\"playing\"", with: "\"levitating\"")
        }
        guard case .nowPlaying(let np?) = back else { Issue.record("wrong kind"); return }
        #expect(np.multiview?.layout == .unknown)
        #expect(np.multiview?.tiles.map(\.status) == [.unknown, .unknown])
    }

    @Test func malformedSnapshotIsDroppedButTheRestSurvives() throws {
        let message = CompanionMessage.nowPlaying(.init(streamer: ref(1), title: "t", nodeURL: node, chatOverlayVisible: false,
                                                        multiview: snapshot(lineup(2).0)))
        let back = try reDecode(message) { $0 = $0.replacingOccurrences(of: "\"limit\":4", with: "\"limit\":\"lots\"") }
        guard case .nowPlaying(let np?) = back else { Issue.record("wrong kind"); return }
        #expect(np.multiview == nil)
        #expect(np.streamer == ref(1))
    }

    @Test func snapshotsFromTheNetworkAreCleaned() {
        func tile(_ id: Int, _ streamer: ProfileRef, title: String = "t") -> MultiviewSnapshot.Tile {
            .init(id: id, streamer: streamer, title: title, status: .playing)
        }
        let dirty = MultiviewSnapshot(
            tiles: [tile(1, ref(1), title: String(repeating: "x", count: 5000)), tile(1, ref(2)), tile(2, ref(1)),
                    tile(3, ProfileRef(did: "javascript:x", handle: "x")), tile(4, ref(4)), tile(5, ref(5)), tile(6, ref(6)), tile(7, ref(7))],
            layout: .grid, limit: 5000, chatVisible: false, audible: 99, lastHeard: 4, fullScreen: 2)
        let clean = dirty.sanitized()
        #expect(clean.tiles.map(\.id) == [1, 4, 5, 6])
        #expect(clean.tiles[0].title.count == MultiviewSnapshot.maxTitle)
        #expect(clean.limit == 4)
        #expect(clean.audible == nil)
        #expect(clean.lastHeard == 4)
        #expect(clean.fullScreen == nil)
    }

    @Test func mergedTilesLeadToTheirDestination() {
        func snap(_ merged: [TileID: TileID]) -> MultiviewSnapshot {
            MultiviewSnapshot(tiles: [.init(id: 3, streamer: ref(3), title: "", status: .playing)], layout: .grid, limit: 4,
                              chatVisible: false, audible: 3, lastHeard: 3, fullScreen: nil, merged: merged)
        }
        #expect(snap([1: 2, 2: 3]).destination(of: 1) == 3)
        #expect(snap([:]).destination(of: 1) == nil)
        #expect(snap([1: 2, 2: 1]).destination(of: 1) == nil)
    }
}

@Suite("Multiview over the companion link")
@MainActor
struct MultiviewLinkTests {
    @Test func commandsNeedPairing() async throws {
        let (server, port) = try await startServer()
        defer { server.stop() }
        var received: [CompanionServer.Command] = []
        server.onCommand = { received.append($0) }
        let (conn, inbox) = rawConnect(port: port)
        defer { conn.cancel() }
        _ = try await inbox.challenge()
        conn.send(.multiview(.mute))
        _ = try await inbox.waitFor { $0 == .rejected(reason: .notPaired) }
        #expect(received.isEmpty)
    }

    @Test func pairedPhoneCommandsArriveAndWelcomeListsTheFeature() async throws {
        let (server, port) = try await startServer()
        defer { server.stop() }
        var received: [CompanionServer.Command] = []
        server.onCommand = { received.append($0) }
        server.openPairing()
        let (conn, inbox) = rawConnect(port: port)
        defer { conn.cancel() }
        _ = try await inbox.challenge()
        conn.send(.hello(.init(deviceID: "d1", deviceName: "Phone", clientNonce: "n", pairingCode: server.pairingCode, proof: nil)))
        let welcome = try await inbox.waitFor { if case .welcome = $0 { true } else { false } }
        guard case .welcome(let w) = welcome else { Issue.record("no welcome"); return }
        #expect(w.features == [CompanionProtocol.multiviewFeature])
        conn.send(.multiview(.hear(tile: 2)))
        try await waitUntil { !received.isEmpty }
        #expect(received == [.multiview(.hear(tile: 2))])
    }
}

@Suite("Multiview chats on the phone")
@MainActor
struct MultiviewChatsTests {
    private static let api = StreamplaceAPI(nodeURL: URL(string: "http://127.0.0.1:9")!)

    private func playing(_ state: MultiviewState) -> CompanionMessage.NowPlaying {
        let snap = MultiviewSnapshot(state: state, chatVisible: false) { _ in ("t", .playing) }
        return .init(streamer: snap.current!.streamer, title: "t", nodeURL: Self.api.nodeURL, chatOverlayVisible: false, multiview: snap)
    }

    private func single(_ n: Int) -> CompanionMessage.NowPlaying {
        .init(streamer: ref(n), title: "t", nodeURL: Self.api.nodeURL, chatOverlayVisible: false)
    }

    private func update(_ chats: MultiviewChats, _ np: CompanionMessage.NowPlaying?, tv: String = "tv", blocked: Set<String> = []) {
        chats.update(np, tvID: tv, blocked: blocked) { ChatRoom(streamer: $0.did, api: Self.api) }
    }

    private func message(_ n: Int, from did: String = "did:plc:viewer", secondsFromNow: TimeInterval) throws -> ChatMessage {
        let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(secondsFromNow))
        let json = """
        {"uri":"at://\(did)/place.stream.chat.message/\(n)","cid":"c\(n)","author":{"did":"\(did)","handle":"v.test"},
         "record":{"text":"hi","createdAt":"\(date)","streamer":"did:plc:s1"},"indexedAt":"\(date)"}
        """
        return try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
    }

    @Test func startsOnTheAudibleStreamThenStaysPut() {
        let chats = MultiviewChats()
        var (s, ids) = lineup(3)
        s.hear(ids[1])
        update(chats, playing(s))
        #expect(chats.selectedID == ids[1])
        s.hear(ids[2])
        update(chats, playing(s))
        #expect(chats.selectedID == ids[1])
        chats.select(ids[0])
        #expect(chats.selectedID == ids[0])
    }

    @Test func chatsKeepTheirRoomAndDraftAcrossUpdates() {
        let chats = MultiviewChats()
        var (s, ids) = lineup(3)
        update(chats, playing(s))
        chats.sessions[1].draft.text = "half a thou"
        let room = chats.sessions[1].room
        s.makeBig(ids[1])
        s.hear(ids[2])
        update(chats, playing(s))
        #expect(chats.sessions.map(\.id) == s.tiles.map(\.id))
        #expect(chats.sessions[0].room === room)
        #expect(chats.sessions[0].draft.text == "half a thou")
    }

    @Test func removedStreamMovesYouToTheAudibleOne() {
        let chats = MultiviewChats()
        var (s, ids) = lineup(3)
        update(chats, playing(s))
        chats.select(ids[2])
        let room = chats.sessions[2].room
        s.hear(ids[1])
        s.remove(ids[2])
        update(chats, playing(s))
        #expect(chats.selectedID == ids[1])
        #expect(room.connection == .stopped)
        #expect(chats.sessions.count == 2)
    }

    @Test func teleportKeepsTheWordsAndDropsTheReply() throws {
        let chats = MultiviewChats()
        var (s, ids) = lineup(3)
        update(chats, playing(s))
        chats.select(ids[1])
        chats.sessions[1].draft = ChatDraft(text: "wait for me", replyTo: try message(1, secondsFromNow: 0))
        s.teleport(ids[1], to: ref(9))
        update(chats, playing(s))
        #expect(chats.selectedID == ids[1])
        #expect(chats.selected?.streamer == ref(9))
        #expect(chats.selected?.draft == ChatDraft(text: "wait for me"))
    }

    @Test func teleportIntoAnotherTileCarriesTheDraftOver() {
        let chats = MultiviewChats()
        var (s, ids) = lineup(3)
        update(chats, playing(s))
        chats.select(ids[2])
        chats.sessions[2].draft.text = "hello"
        s.teleport(ids[2], to: ref(2))
        update(chats, playing(s))
        #expect(chats.selectedID == ids[1])
        #expect(chats.selected?.draft.text == "hello")
    }

    @Test func teleportToSomeoneBlockedDoesntTakeYouThere() {
        let chats = MultiviewChats()
        var (s, ids) = lineup(3)
        update(chats, playing(s))
        chats.select(ids[1])
        s.teleport(ids[1], to: ref(9))
        update(chats, playing(s), blocked: ["did:plc:s9"])
        #expect(chats.selectedID == ids[0])
        chats.select(ids[1])
        update(chats, playing(s), blocked: ["did:plc:s9"])
        #expect(chats.selectedID == ids[1]) // picked on purpose
    }

    @Test func aRestartedTVDoesntInheritDrafts() {
        let chats = MultiviewChats()
        update(chats, playing(lineup(2).0))
        chats.sessions[0].draft.text = "old"
        var fresh = MultiviewState()
        fresh.add(ref(7))
        fresh.add(ref(8))
        update(chats, playing(fresh))
        #expect(chats.sessions.map(\.streamer) == [ref(7), ref(8)])
        #expect(chats.sessions[0].draft.text.isEmpty)
    }

    @Test func draftsSurviveGoingToOneStreamAndBack() {
        let chats = MultiviewChats()
        let (s, _) = lineup(2)
        update(chats, playing(s))
        chats.sessions[1].draft.text = "still typing"
        update(chats, single(2))
        #expect(chats.sessions.isEmpty)
        #expect(chats.draft(for: "did:plc:s2").text == "still typing")
        #expect(chats.draft(for: "did:plc:s1").text.isEmpty)
        update(chats, playing(s))
        #expect(chats.sessions[1].draft.text == "still typing")
    }

    @Test func teleportThatLeavesOneStreamCarriesTheWords() throws {
        let chats = MultiviewChats()
        let (s, _) = lineup(2)
        update(chats, playing(s))
        chats.sessions[0].draft.text = "on my way"
        let np = CompanionMessage.NowPlaying(streamer: ref(2), title: "t", nodeURL: Self.api.nodeURL,
                                             chatOverlayVisible: false, movedFrom: "did:plc:s1")
        guard case .nowPlaying(let received?) = try CompanionMessage.decode(CompanionMessage.nowPlaying(np).encoded()) else {
            Issue.record("not a now-playing message"); return
        }
        update(chats, received)
        #expect(chats.draft(for: "did:plc:s2").text == "on my way")
    }

    @Test func removingAStreamDoesntMoveItsWordsToTheLastOne() {
        let chats = MultiviewChats()
        update(chats, playing(lineup(2).0))
        chats.sessions[0].draft.text = "for stream 1 only"
        update(chats, single(2))
        #expect(chats.draft(for: "did:plc:s2").text.isEmpty)
    }

    @Test func wordsAlreadyBeingSentStayBehind() {
        let chats = MultiviewChats()
        var (s, ids) = lineup(3)
        update(chats, playing(s))
        chats.sessions[1].draft.text = "hello"
        _ = chats.sessions[1].draft.startSending()
        chats.sessions[1].draft.text = "and more"
        s.teleport(ids[1], to: ref(9))
        update(chats, playing(s))
        #expect(chats.sessions[1].draft == ChatDraft(text: "and more"))
    }

    @Test func stoppingOrSwitchingTVClears() {
        let chats = MultiviewChats()
        let (s, _) = lineup(2)
        update(chats, playing(s))
        update(chats, nil)
        #expect(chats.sessions.isEmpty)
        update(chats, playing(s))
        chats.sessions[0].draft.text = "for the other TV"
        update(chats, playing(s), tv: "bedroom")
        #expect(chats.sessions[0].draft.text.isEmpty)
    }

    @Test func unreadCountsOnlyNewMessagesFromPeopleYouSee() throws {
        let chats = MultiviewChats()
        update(chats, playing(lineup(2).0))
        let session = chats.sessions[1]
        session.room.insertLocal(try message(1, secondsFromNow: -60)) // history
        #expect(session.unread() == 0)
        session.room.insertLocal(try message(2, secondsFromNow: 5))
        session.room.insertLocal(try message(3, from: "did:plc:troll", secondsFromNow: 6))
        #expect(session.unread() == 2)
        #expect(session.unread(excluding: ["did:plc:troll"]) == 1)
        chats.select(session.id)
        #expect(session.unread() == 0)
    }
}
