import Foundation
import Testing
@testable import StreamplaceKit

@Suite("WebRTC signalling", .serialized)
struct WHEPTests {
    static let node = URL(string: "https://whep.test")!
    static var requests: [URLRequest] { SocialMockURLProtocol.requests("whep.test") }

    static let offer = [
        "v=0",
        "o=- 1 2 IN IP4 127.0.0.1",
        "s=-",
        "m=video 9 UDP/TLS/RTP/SAVPF 96 97 45 46 102",
        "a=rtpmap:96 VP8/90000",
        "a=rtpmap:97 rtx/90000",
        "a=fmtp:97 apt=96",
        "a=rtpmap:45 AV1/90000",
        "a=rtcp-fb:45 nack",
        "a=fmtp:45 level-idx=5;profile=0;tier=0",
        "a=rtpmap:46 rtx/90000",
        "a=fmtp:46 apt=45",
        "a=rtpmap:102 H264/90000",
        "a=fmtp:102 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f",
        "m=audio 9 UDP/TLS/RTP/SAVPF 111",
        "a=rtpmap:111 opus/48000/2",
        "a=fmtp:111 minptime=10;useinbandfec=1",
    ].joined(separator: "\r\n") + "\r\n"

    @Test func stripsAV1AndItsRTX() {
        let out = SDP.removingCodec("AV1", from: Self.offer)
        #expect(out.contains("m=video 9 UDP/TLS/RTP/SAVPF 96 97 102\r\n"))
        #expect(!out.contains("AV1"))
        #expect(!out.contains("a=rtcp-fb:45"))
        #expect(!out.contains("apt=45"))
        #expect(!out.contains("a=rtpmap:46"))
        #expect(out.contains("a=fmtp:97 apt=96"))
        #expect(out.contains("H264/90000"))
        // Nothing to strip: unchanged.
        #expect(SDP.removingCodec("VP9", from: Self.offer) == Self.offer)
    }

    @Test func forcesOpusStereoOnce() {
        let once = SDP.forcingOpusStereo(Self.offer)
        #expect(once.contains("a=fmtp:111 minptime=10;useinbandfec=1;stereo=1"))
        #expect(!once.contains("a=fmtp:102 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f;stereo=1"))
        #expect(SDP.forcingOpusStereo(once) == once)
    }

    @Test func postsTheOfferAndReturnsTheAnswer() async throws {
        let http = SocialMockURLProtocol.install(host: "whep.test") { req in
            if SocialMockURLProtocol.query(req)["streamer"] == "did:plc:offline" {
                return (400, Data(#"{"error":"StreamNotLive","message":"not live"}"#.utf8))
            }
            return (200, Data("v=0\r\no=answer\r\n".utf8))
        }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        let answer = try await api.whepAnswer(offer: "v=0\r\n", streamer: "did:plc:s")
        #expect(answer.hasPrefix("v=0"))
        let req = try #require(Self.requests.last)
        #expect(req.httpMethod == "POST")
        #expect(req.url?.path == "/xrpc/place.stream.playback.whep")
        #expect(SocialMockURLProtocol.query(req) == ["streamer": "did:plc:s", "rendition": "source"])
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/sdp")
        #expect(req.httpBody == Data("v=0\r\n".utf8))

        await #expect(throws: StreamplaceError.notLive) {
            _ = try await api.whepAnswer(offer: "v=0\r\n", streamer: "did:plc:offline")
        }
    }

    @Test func rejectsNonSDPAnswers() async throws {
        let http = SocialMockURLProtocol.install(host: "whep.test") { _ in (200, Data("<html>".utf8)) }
        let api = StreamplaceAPI(nodeURL: Self.node, session: http)
        await #expect(throws: StreamplaceError.invalidResponse) {
            _ = try await api.whepAnswer(offer: "v=0\r\n", streamer: "did:plc:s")
        }
    }

    @Test func segmentsReportBFrames() throws {
        let with = try ChatEvent.decode(Data(#"{"$type":"place.stream.segment","video":[{"codec":"h264","width":1,"height":1,"bframes":true}]}"#.utf8))
        let without = try ChatEvent.decode(Data(#"{"$type":"place.stream.segment","video":[{"codec":"h264","width":1,"height":1}]}"#.utf8))
        #expect(with == .segment(hasBFrames: true))
        #expect(without == .segment(hasBFrames: false))
        var state = ChatState()
        state.apply(with!)
        #expect(state.segmentHasBFrames)
        state.apply(.renditions(["source", "720p", "audio"]))
        #expect(state.renditions == ["source", "720p", "audio"])

        // A segment we can't read doesn't clear what we knew.
        let garbled = try ChatEvent.decode(Data(#"{"$type":"place.stream.segment","video":"nope"}"#.utf8))
        let badFlag = try ChatEvent.decode(Data(#"{"$type":"place.stream.segment","video":[{"bframes":"yes"}]}"#.utf8))
        #expect(garbled == nil)
        #expect(badFlag == nil)
        #expect(state.segmentHasBFrames)
    }
}
