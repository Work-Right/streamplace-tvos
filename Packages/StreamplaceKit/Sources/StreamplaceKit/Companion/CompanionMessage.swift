import CryptoKit
import Foundation

/// Wire protocol between the Apple TV app (server) and the iPhone/iPad
/// companion (client). Each length-prefixed TCP frame carries one
/// JSON-encoded `CompanionMessage`.
///
/// Flow:
/// 1. The TV advertises `_spcompanion._tcp` over Bonjour, with its stable
///    `tvID` in the TXT record.
/// 2. On connect, the TV sends `.challenge` with a fresh nonce.
/// 3. The phone answers `.hello`, either with:
///    - the 6-digit code shown on the TV's pairing screen (first time), or
///    - `proof = HMAC(token, client|tvNonce|deviceID|clientNonce)`, using the
///      token the TV issued at pairing. The token itself never crosses the
///      wire again after pairing.
/// 4. The TV answers `.welcome`. For a code pairing it carries a new token.
///    For a token login it carries `serverProof = HMAC(token,
///    server|clientNonce|tvNonce)`, so the phone knows it is talking to the
///    TV it paired with, not something squatting on its Bonjour name.
/// 5. The TV pushes `.nowPlaying` whenever playback changes. The phone may
///    send the `.play`, `.stop` and `.setChatOverlay` remote commands, and
///    `.multiview` ones if the TV's welcome lists that feature.
///
/// Additions stay compatible without a new `version`: peers skip message types
/// they don't know, and new fields are optional.
///
/// Threat model: the channel is plain TCP on the local network. The token
/// handed out at pairing grants only remote control of this TV, and the
/// phone never sends its atproto credentials over this link or to a node URL
/// the TV supplies. Chat is not relayed: the phone reads chat from the
/// Streamplace node itself.
public enum CompanionMessage: Codable, Equatable, Sendable {
    // phone → TV
    case hello(Hello)
    case play(streamer: ProfileRef)
    case stop
    case setChatOverlay(visible: Bool)
    /// Only for TVs whose welcome lists `CompanionProtocol.multiviewFeature`.
    case multiview(MultiviewCommand)
    case ping

    // TV → phone
    case challenge(Challenge)
    case welcome(Welcome)
    case rejected(reason: RejectReason)
    case nowPlaying(NowPlaying?)
    case pong

    public enum RejectReason: String, Codable, Equatable, Sendable {
        case pairingRequired
        case incorrectCode
        case pairingClosed
        case lockedOut
        case notPaired
        case unsupportedVersion

        public var message: String {
            switch self {
            case .pairingRequired: "Enter the code shown on your TV."
            case .incorrectCode: "That code didn't match. A new one is showing on your TV."
            case .pairingClosed: "On your TV, open Streamplace and choose “Pair iPhone or iPad” to show a code."
            case .lockedOut: "Too many wrong codes. Wait a minute, then try again."
            case .notPaired: "This device isn't paired with the TV."
            case .unsupportedVersion: "The TV and this device are running incompatible versions. Update both apps."
            }
        }
    }

    public struct Challenge: Codable, Equatable, Sendable {
        public let protocolVersion: Int
        public let tvID: String
        public let tvName: String
        public let nonce: String

        public init(tvID: String, tvName: String, nonce: String) {
            self.protocolVersion = CompanionProtocol.version
            self.tvID = tvID
            self.tvName = tvName
            self.nonce = nonce
        }
    }

    public struct Hello: Codable, Equatable, Sendable {
        public let protocolVersion: Int
        public let deviceID: String
        public let deviceName: String
        public let clientNonce: String
        public let pairingCode: String?
        public let proof: String?

        public init(deviceID: String, deviceName: String, clientNonce: String, pairingCode: String?, proof: String?) {
            self.protocolVersion = CompanionProtocol.version
            self.deviceID = deviceID
            self.deviceName = deviceName
            self.clientNonce = clientNonce
            self.pairingCode = pairingCode
            self.proof = proof
        }
    }

    public struct Welcome: Codable, Equatable, Sendable {
        public let tvID: String
        public let tvName: String
        public let nodeURL: URL
        /// Present only when this connection paired with a code.
        public let newToken: String?
        /// Present only when this connection authenticated with a token.
        public let serverProof: String?
        /// What this TV can do beyond the original commands. Nil from older builds.
        public let features: [String]?

        public init(tvID: String, tvName: String, nodeURL: URL, newToken: String?, serverProof: String?,
                    features: [String]? = CompanionProtocol.features) {
            self.tvID = tvID
            self.tvName = tvName
            self.nodeURL = nodeURL
            self.newToken = newToken
            self.serverProof = serverProof
            self.features = features
        }
    }

    public struct NowPlaying: Codable, Equatable, Sendable {
        public let streamer: ProfileRef
        public let title: String
        public let nodeURL: URL
        public let chatOverlayVisible: Bool
        /// Set while the TV shows several streams. The fields above then describe
        /// the one you hear, so older phone builds still follow along.
        public let multiview: MultiviewSnapshot?
        /// While one stream plays: whether the TV's saved multiview has no room
        /// for it and another. Nil from older builds.
        public let multiviewFull: Bool?
        /// DID of the streamer whose teleport left this as the only stream of a
        /// multiview, so a phone in their chat can bring the viewer's words along.
        public let movedFrom: String?
        /// The stream is in Picture in Picture over another app. Stopping it
        /// then suspends the TV app, which ends this link. Nil from older builds.
        public let overAnotherApp: Bool?

        public init(streamer: ProfileRef, title: String, nodeURL: URL, chatOverlayVisible: Bool,
                    multiview: MultiviewSnapshot? = nil, multiviewFull: Bool? = nil, movedFrom: String? = nil,
                    overAnotherApp: Bool? = nil) {
            self.streamer = streamer
            self.title = title
            self.nodeURL = nodeURL
            self.chatOverlayVisible = chatOverlayVisible
            self.multiview = multiview
            self.multiviewFull = multiviewFull
            self.movedFrom = movedFrom
            self.overAnotherApp = overAnotherApp
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            streamer = try c.decode(ProfileRef.self, forKey: .streamer)
            title = try c.decode(String.self, forKey: .title)
            nodeURL = try c.decode(URL.self, forKey: .nodeURL)
            chatOverlayVisible = try c.decode(Bool.self, forKey: .chatOverlayVisible)
            // A snapshot we can't read mustn't cost us the rest of the message.
            let snapshot = (try? c.decodeIfPresent(MultiviewSnapshot.self, forKey: .multiview)) ?? nil
            multiview = snapshot?.sanitized()
            multiviewFull = (try? c.decodeIfPresent(Bool.self, forKey: .multiviewFull)) ?? nil
            movedFrom = (try? c.decodeIfPresent(String.self, forKey: .movedFrom)) ?? nil
            overAnotherApp = (try? c.decodeIfPresent(Bool.self, forKey: .overAnotherApp)) ?? nil
        }

        /// Whether the TV has room to show one more stream beside this.
        public var canAddStream: Bool { multiview.map { !$0.isFull } ?? (multiviewFull != true) }

        /// Whether the TV is showing this streamer, alone or in a multiview.
        public func shows(_ did: String) -> Bool {
            streamer.did == did || multiview?.tile(streamer: did) != nil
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
    public static let version = 2
    public static let bonjourType = "_spcompanion._tcp"
    public static let txtTVIDKey = "tvid"
    public static let pairingCodeLength = 6
    public static let multiviewFeature = "multiview"
    /// What this build's TV side supports.
    public static let features = [multiviewFeature]

    /// Generates a numeric pairing code suitable for showing on a TV.
    public static func makePairingCode() -> String {
        var rng = SystemRandomNumberGenerator()
        return (0..<pairingCodeLength).map { _ in String(Int.random(in: 0...9, using: &rng)) }.joined()
    }

    /// Generates 192 bits of randomness, base64url-encoded.
    public static func makeToken() -> String {
        randomBase64URL(byteCount: 24)
    }

    public static func makeNonce() -> String {
        randomBase64URL(byteCount: 16)
    }

    static func randomBase64URL(byteCount: Int) -> String {
        let key = SymmetricKey(size: SymmetricKeySize(bitCount: byteCount * 8))
        return key.withUnsafeBytes { Data($0) }.base64URLEncoded()
    }

    /// Proof the phone sends to show it holds the token.
    public static func clientProof(token: String, tvNonce: String, deviceID: String, clientNonce: String) -> String {
        mac(token, "client|\(tvNonce)|\(deviceID)|\(clientNonce)")
    }

    /// Proof the TV sends to show it holds the same token.
    public static func serverProof(token: String, tvNonce: String, clientNonce: String) -> String {
        mac(token, "server|\(clientNonce)|\(tvNonce)")
    }

    /// Constant-time comparison of two proofs.
    public static func proofsMatch(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    private static func mac(_ token: String, _ message: String) -> String {
        let key = SymmetricKey(data: Data(token.utf8))
        let code = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
        return Data(code).base64URLEncoded()
    }
}

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension CompanionMessage {
    /// A short, secret-free description for logs (never includes codes, tokens or proofs).
    var kind: String {
        switch self {
        case .hello: "hello"
        case .play: "play"
        case .stop: "stop"
        case .setChatOverlay(let v): "setChatOverlay(\(v))"
        case .multiview: "multiview"
        case .ping: "ping"
        case .challenge: "challenge"
        case .welcome(let w): "welcome(newToken=\(w.newToken != nil), serverProof=\(w.serverProof != nil))"
        case .rejected(let r): "rejected(\(r.rawValue))"
        case .nowPlaying: "nowPlaying"
        case .pong: "pong"
        }
    }
}
