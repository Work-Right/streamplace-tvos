import Foundation
import Testing
@testable import StreamplaceKit

@Suite("Sending chat", .serialized)
struct ChatSendTests {
    private static let node = URL(string: "https://send.test")!
    private static let me = "did:web:send.test"

    /// A server holding records by key. `failing`: how many sends get an error;
    /// `saves`: whether those are stored anyway.
    private final class Server: @unchecked Sendable {
        let lock = NSLock()
        var keys: [String] = []
        var failing: Int
        let saves: Bool

        init(failing: Int, saves: Bool) {
            self.failing = failing
            self.saves = saves
        }

        func answer(_ req: URLRequest) -> (Int, Data) {
            lock.withLock {
                func ref(_ key: String) -> Data { Data(#"{"uri":"at://\#(ChatSendTests.me)/place.stream.chat.message/\#(key)","cid":"c","value":{}}"#.utf8) }
                switch req.url?.path {
                case "/.well-known/did.json":
                    return (200, Data(##"{"service":[{"id":"#atproto_pds","serviceEndpoint":"https://send.test"}]}"##.utf8))
                case "/xrpc/com.atproto.repo.getRecord":
                    let key = SocialMockURLProtocol.query(req)["rkey"] ?? ""
                    return keys.contains(key) ? (200, ref(key)) : (400, Data(#"{"error":"RecordNotFound"}"#.utf8))
                case "/xrpc/com.atproto.repo.createRecord":
                    let body = (try? JSONSerialization.jsonObject(with: req.httpBody ?? Data())) as? [String: Any]
                    let key = body?["rkey"] as? String ?? "server-made-\(keys.count)"
                    if keys.contains(key) { return (400, Data(#"{"error":"InvalidRequest"}"#.utf8)) }
                    if failing > 0 {
                        failing -= 1
                        if saves { keys.append(key) }
                        return (504, Data())
                    }
                    keys.append(key)
                    return (200, ref(key))
                default:
                    return (404, Data())
                }
            }
        }
    }

    private func send(_ message: ChatComposer.Outgoing, to server: Server) async throws -> ChatMessage {
        let http = SocialMockURLProtocol.install(host: "send.test") { server.answer($0) }
        let session = OAuthSession(nodeURL: Self.node, issuer: "https://issuer.test", clientID: "cid",
                                   tokenEndpoint: Self.node.appending(path: "oauth/token"), revocationEndpoint: nil,
                                   did: Self.me, handle: "me.test", accessToken: "at", refreshToken: "rt",
                                   expiresAt: Date().addingTimeInterval(3600), dpopKey: DPoPKey().rawRepresentation, dpopNonce: "n")
        let client = try AuthenticatedClient(session: session, store: MemorySessionStore(), http: http)
        return try await ChatComposer.send(message, streamerDID: "did:plc:s", as: Author(did: Self.me, handle: "me.test"),
                                           client: client, api: StreamplaceAPI(nodeURL: Self.node, session: http))
    }

    @Test func aLostReplyCountsAsSent() async throws {
        let server = Server(failing: 1, saves: true)
        let sent = try await send(.init(text: "hi"), to: server)
        #expect(server.keys.count == 1)
        #expect(sent.uri.hasSuffix(server.keys[0]))
    }

    @Test func retryingAfterAFailurePostsOnce() async throws {
        let server = Server(failing: 1, saves: false)
        var draft = ChatDraft(text: "hi")
        let firstTry = draft.startSending()
        let first = try #require(firstTry)
        await #expect(throws: (any Error).self) { _ = try await send(first, to: server) }
        // It arrives late, after we gave up on it.
        server.keys.append(first.rkey)
        draft.finishSending(succeeded: false)
        let againTry = draft.startSending()
        let again = try #require(againTry)
        _ = try await send(again, to: server)
        #expect(server.keys == [first.rkey])
    }

    @Test func textLeavesTheBoxOnSendAndOnlyAFailureBringsItBack() throws {
        var draft = ChatDraft(text: "hello")
        let firstTry = draft.startSending()
        let first = try #require(firstTry)
        #expect(draft.text.isEmpty)
        draft.text = "next"
        let tooSoon = draft.startSending()
        #expect(tooSoon == nil) // one at a time
        draft.finishSending(succeeded: false)
        #expect(draft.text == "hello next")
        // Different words are a different message.
        let secondTry = draft.startSending()
        let second = try #require(secondTry)
        #expect(second.rkey != first.rkey)
        draft.finishSending(succeeded: true)
        #expect(draft.text.isEmpty && draft.sending == nil)
    }

    @Test func theSameWordsTwiceOnPurposeAreTwoMessages() throws {
        var draft = ChatDraft(text: "lol")
        let firstTry = draft.startSending()
        let first = try #require(firstTry)
        draft.finishSending(succeeded: true)
        draft.text = "lol"
        let second = draft.startSending()
        #expect(second != nil && second?.rkey != first.rkey)
    }

    @Test func recordKeysAreValidTIDsInOrder() {
        let a = ChatComposer.makeTID(Date(timeIntervalSince1970: 1_700_000_000))
        let b = ChatComposer.makeTID(Date(timeIntervalSince1970: 1_700_000_001))
        #expect(a.wholeMatch(of: /[234567abcdefghij][234567abcdefghijklmnopqrstuvwxyz]{12}/) != nil)
        #expect(a < b)
    }

    @Test(arguments: [
        ("hi", "hi\n", "hi"), ("hi there", "hi\n there", "hi there"), ("a\nb", "a\nb\n", "a\nb"),
        ("im", "I'm\n", "I'm"), ("teh", "the\n", "the"), ("", "\n", ""),
    ] as [(String, String, String)])
    func theSendKeyIsNotANewLine(old: String, new: String, sent: String) {
        #expect(ChatDraft.returnPressed(from: old, to: new) == sent)
    }

    @Test(arguments: [("hi", "hit"), ("hi\n", "hi"), ("", "a pasted\nnote\n"), ("so: ", "so: one\ntwo\n"), ("", "back\nagain")] as [(String, String)])
    func otherEditsAreLeftAlone(old: String, new: String) {
        #expect(ChatDraft.returnPressed(from: old, to: new) == nil)
    }
}
