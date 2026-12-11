import Foundation

/// WebRTC playback signalling (WHEP-style) against a Streamplace node.
///
/// The node's `place.stream.playback.whep` takes a complete SDP offer (ICE
/// gathered, not trickled) and returns the SDP answer. There is no session
/// resource to PATCH or DELETE: closing the peer connection ends playback.
extension StreamplaceAPI {
    public func whepURL(streamer: String, rendition: String = "source") -> URL {
        var comps = URLComponents(url: nodeURL.appending(path: "xrpc/place.stream.playback.whep"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "streamer", value: streamer), URLQueryItem(name: "rendition", value: rendition)]
        return comps.url!
    }

    /// Sends an SDP offer and returns the node's SDP answer.
    /// Throws `StreamplaceError.notLive` when the streamer isn't broadcasting.
    public func whepAnswer(offer: String, streamer: String, rendition: String = "source") async throws -> String {
        var req = URLRequest(url: whepURL(streamer: streamer, rendition: rendition))
        req.httpMethod = "POST"
        req.httpBody = Data(offer.utf8)
        req.setValue("application/sdp", forHTTPHeaderField: "Content-Type")
        req.setValue("application/sdp, application/octet-stream, application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw StreamplaceError.invalidResponse }
        if http.statusCode == 404 { throw StreamplaceError.notLive }
        try Self.check(response, data: data)
        guard let answer = String(data: data, encoding: .utf8), answer.hasPrefix("v=0") else {
            throw StreamplaceError.invalidResponse
        }
        return answer
    }
}

/// Small, line-based SDP edits matching what the upstream player does.
public enum SDP {
    /// Removes a video codec (e.g. "AV1") from every m-line, its rtpmap/fmtp/
    /// rtcp-fb lines, and any RTX payloads that point at it. The node only sends
    /// AV1 when offered, and hardware decode support varies, so upstream strips it.
    public static func removingCodec(_ name: String, from sdp: String) -> String {
        let lines = sdp.components(separatedBy: "\r\n").flatMap { $0.components(separatedBy: "\n") }.filter { !$0.isEmpty }
        // Payload types for the codec.
        var drop = Set<String>()
        for line in lines where line.hasPrefix("a=rtpmap:") {
            let parts = line.dropFirst("a=rtpmap:".count).split(separator: " ", maxSplits: 1)
            if parts.count == 2, parts[1].lowercased().hasPrefix(name.lowercased() + "/") { drop.insert(String(parts[0])) }
        }
        guard !drop.isEmpty else { return sdp }
        // RTX payloads whose apt= points at a dropped payload.
        for line in lines where line.hasPrefix("a=fmtp:") {
            let parts = line.dropFirst("a=fmtp:".count).split(separator: " ", maxSplits: 1)
            if parts.count == 2, let apt = parts[1].split(separator: ";").first(where: { $0.hasPrefix("apt=") }),
               drop.contains(String(apt.dropFirst(4))) {
                drop.insert(String(parts[0]))
            }
        }
        var out: [String] = []
        for line in lines {
            if line.hasPrefix("m=") {
                var fields = line.split(separator: " ").map(String.init)
                if fields.count > 3 {
                    let payloads = fields[3...].filter { !drop.contains($0) }
                    fields = Array(fields[..<3]) + payloads
                }
                out.append(fields.joined(separator: " "))
                continue
            }
            if let pt = payloadType(of: line), drop.contains(pt) { continue }
            out.append(line)
        }
        return out.joined(separator: "\r\n") + "\r\n"
    }

    /// Adds `stereo=1` to the Opus fmtp line(s), as upstream does, so the
    /// node sends stereo audio.
    public static func forcingOpusStereo(_ sdp: String) -> String {
        let lines = sdp.components(separatedBy: "\r\n").flatMap { $0.components(separatedBy: "\n") }.filter { !$0.isEmpty }
        var opus = Set<String>()
        for line in lines where line.hasPrefix("a=rtpmap:") {
            let parts = line.dropFirst("a=rtpmap:".count).split(separator: " ", maxSplits: 1)
            if parts.count == 2, parts[1].lowercased().hasPrefix("opus/") { opus.insert(String(parts[0])) }
        }
        let out = lines.map { line -> String in
            guard line.hasPrefix("a=fmtp:"), let pt = payloadType(of: line), opus.contains(pt),
                  !line.contains("stereo=1") else { return line }
            return line + ";stereo=1"
        }
        return out.joined(separator: "\r\n") + "\r\n"
    }

    /// The payload type of an `a=rtpmap:`, `a=fmtp:` or `a=rtcp-fb:` line.
    private static func payloadType(of line: String) -> String? {
        for prefix in ["a=rtpmap:", "a=fmtp:", "a=rtcp-fb:"] where line.hasPrefix(prefix) {
            return line.dropFirst(prefix.count).split(separator: " ", maxSplits: 1).first.map(String.init)
        }
        return nil
    }
}
