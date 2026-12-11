import Foundation

/// Wire protocol between the Apple TV app (server) and the iPhone/iPad
/// companion (client). Each length-prefixed TCP frame carries one JSON-encoded
/// `CompanionMessage`.
///
/// Flow:
/// 1. TV advertises `_spcompanion._tcp` over Bonjour.
/// 2. Phone connects and sends `.hello`. A first-time phone includes the
///    4-digit code shown on the TV; a previously paired phone includes the
///    token the TV issued it.
/// 3. TV answers `.welcome` (with a token to remember) or `.rejected`.
/// 4. TV pushes `.nowPlaying` whenever playback changes; phone may send
///    `.play`, `.stop`, `.setChatOverlay` remote commands.
///
/// Chat itself is not relayed: the phone opens its own connection to the
/// Streamplace node named in `.nowPlaying`, so chat keeps flowing even if
/// the TV link drops.
public enum CompanionMessage: Codable, Equatable, Sendable {
    // phone → TV
    case hello(Hello)
    case play(streamer: ProfileRef)
    case stop
    case setChatOverlay(visible: Bool)
    case ping

    // TV → phone
    case welcome(Welcome)
    case rejected(reason: String)
    case nowPlaying(NowPlaying?)
    case pong

    public struct Hello: Codable, Equatable, Sendable {
        public let protocolVersion: Int
        public let deviceID: String
        public let deviceName: String
        public let pairingCode: String?
        public let token: String?

        public init(deviceID: String, deviceName: String, pairingCode: String?, token: String?) {
            self.protocolVersion = CompanionProtocol.version
            self.deviceID = deviceID
            self.deviceName = deviceName
            self.pairingCode = pairingCode
            self.token = token
        }
    }

    public struct Welcome: Codable, Equatable, Sendable {
        public let tvID: String
        public let tvName: String
        public let token: String
        public let nodeURL: URL

        public init(tvID: String, tvName: String, token: String, nodeURL: URL) {
            self.tvID = tvID
            self.tvName = tvName
            self.token = token
            self.nodeURL = nodeURL
        }
    }

    public struct NowPlaying: Codable, Equatable, Sendable {
        public let streamer: ProfileRef
        public let title: String
        public let nodeURL: URL
        public let chatOverlayVisible: Bool

        public init(streamer: ProfileRef, title: String, nodeURL: URL, chatOverlayVisible: Bool) {
            self.streamer = streamer
            self.title = title
            self.nodeURL = nodeURL
            self.chatOverlayVisible = chatOverlayVisible
        }
    }

    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    public static func decode(_ data: Data) throws -> CompanionMessage {
        try JSONDecoder().decode(CompanionMessage.self, from: data)
    }
}

public enum CompanionProtocol {
    public static let version = 1
    public static let bonjourType = "_spcompanion._tcp"
    public static let pairingCodeLength = 4

    /// Generates a numeric pairing code suitable for showing on a TV.
    public static func makePairingCode() -> String {
        (0..<pairingCodeLength).map { _ in String(Int.random(in: 0...9)) }.joined()
    }

    /// Generates an opaque token for a paired device.
    public static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
