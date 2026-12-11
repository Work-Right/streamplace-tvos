import Foundation
import os

/// Diagnostics for the companion link. Goes to the unified log (subsystem
/// `place.stream.companion`) and, in DEBUG builds, to stderr so
/// `xcrun devicectl device process launch --console` shows it on hardware.
enum CompanionLog {
    private static let logger = Logger(subsystem: "place.stream.companion", category: "link")

    static func log(_ message: @autoclosure () -> String) {
        let text = message()
        // Private in the unified log: messages carry LAN addresses and device names.
        logger.info("\(text, privacy: .private)")
        #if DEBUG
        // stderr is unbuffered, so lines show up live through a pipe.
        FileHandle.standardError.write(Data("[companion] \(text)\n".utf8))
        #endif
    }
}

// Secret-free descriptions for logging. `State.connected` holds the TV's
// welcome (which carries the new pairing token on first pairing), so never
// interpolate a State, Welcome or Hello directly.
extension CompanionClient.State {
    var logDescription: String {
        switch self {
        case .idle: "idle"
        case .connecting(let name): "connecting(\(name))"
        case .needsCode(let name, let message): "needsCode(\(name), message=\(message != nil))"
        case .connected(let welcome): "connected(\(welcome.tvName))"
        case .failed(let message): "failed(\(message))"
        }
    }
}

extension CompanionConnection.Event {
    var logDescription: String {
        switch self {
        case .ready: "ready"
        case .message(let m): "message(\(m.kind))"
        case .closed(let error): "closed(\(error.map { "\($0)" } ?? "nil"))"
        }
    }
}

extension CompanionMessage.Hello: CustomStringConvertible {
    public var description: String {
        "Hello(device: \(deviceName), v\(protocolVersion), code: \(pairingCode == nil ? "none" : "<redacted>"), proof: \(proof == nil ? "none" : "<redacted>"))"
    }
}

extension CompanionMessage.Welcome: CustomStringConvertible {
    public var description: String {
        "Welcome(tv: \(tvName), token: \(newToken == nil ? "none" : "<redacted>"), serverProof: \(serverProof == nil ? "none" : "<redacted>"))"
    }
}
