import Foundation
import Network

/// A message-framed TCP connection over Network.framework, used by both the TV
/// (server side, accepted connections) and the companion (client side).
///
/// Framing: each message is a 4-byte big-endian length followed by that many
/// bytes of JSON. Messages larger than `maxFrame` close the connection.
public final class CompanionConnection: @unchecked Sendable {
    public enum Event: Sendable {
        case ready
        case message(CompanionMessage)
        case closed(Error?)
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var handler: (@Sendable (Event) -> Void)?
    private var didClose = false

    public var endpoint: NWEndpoint { connection.endpoint }

    /// The peer's host, used to rate-limit pairing per device.
    public var remoteHost: String {
        if case .hostPort(let host, _) = connection.endpoint { return "\(host)" }
        return "\(connection.endpoint)"
    }

    /// Wraps an already-created connection (e.g. one accepted by NWListener).
    public init(connection: NWConnection, queue: DispatchQueue = DispatchQueue(label: "place.stream.companion.conn")) {
        self.connection = connection
        self.queue = queue
    }

    /// Creates an outbound connection to a Bonjour-advertised TV.
    public convenience init(to endpoint: NWEndpoint) {
        self.init(connection: NWConnection(to: endpoint, using: CompanionConnection.parameters()))
    }

    public static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.includePeerToPeer = true
        return params
    }

    public func start(_ handler: @escaping @Sendable (Event) -> Void) {
        lock.withLock { self.handler = handler }
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.emit(.ready)
                self.receive()
            case .failed(let error):
                self.close(error)
            case .cancelled:
                self.close(nil)
            case .waiting:
                // Transient (e.g. handshake retry, network change). NWConnection
                // retries on its own; callers apply their own connect timeout.
                break
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    public func send(_ message: CompanionMessage) {
        guard let frame = Self.frame(message) else { return }
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            if let error { self?.close(error) }
        })
    }

    /// Sends a final message, then closes once it has been handed to the
    /// network (so a rejection reason actually reaches the peer).
    public func sendThenClose(_ message: CompanionMessage) {
        CompanionLog.log("conn \(remoteHost): send \(message.kind) then close")
        guard let frame = Self.frame(message) else { return cancel() }
        // Strong capture: the caller usually drops its last reference right after
        // rejecting, and the connection must still be cancelled once the frame is out.
        connection.send(content: frame, isComplete: true, completion: .contentProcessed { _ in
            self.close(nil)
        })
    }

    static func frame(_ message: CompanionMessage) -> Data? {
        guard let body = try? message.encoded() else { return nil }
        var frame = Data(capacity: body.count + 4)
        var len = UInt32(body.count).bigEndian
        withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        frame.append(body)
        return frame
    }

    public func cancel() {
        connection.cancel()
    }

    public static let maxFrame = 1 << 20

    private func receive() {
        readExactly(4) { [weak self] header in
            guard let self else { return }
            let length = header.reduce(0) { ($0 << 8) | Int($1) }
            guard length > 0, length <= Self.maxFrame else {
                self.close(CompanionError.badFrame(length))
                return
            }
            self.readExactly(length) { [weak self] body in
                guard let self else { return }
                if let msg = try? CompanionMessage.decode(body) {
                    self.emit(.message(msg))
                }
                // Unknown message types (newer peer) are skipped, not fatal.
                self.receive()
            }
        }
    }

    private func readExactly(_ count: Int, _ done: @escaping @Sendable (Data) -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error { return self.close(error) }
            if let data, data.count == count { return done(data) }
            if isComplete { return self.close(nil) }
            self.close(CompanionError.badFrame(data?.count ?? 0))
        }
    }

    private func emit(_ event: Event) {
        let h = lock.withLock { handler }
        h?(event)
    }

    private func close(_ error: Error?) {
        let shouldEmit = lock.withLock { () -> Bool in
            if didClose { return false }
            didClose = true
            return true
        }
        guard shouldEmit else { return }
        connection.cancel()
        emit(.closed(error))
        lock.withLock { handler = nil }
    }
}

public enum CompanionError: Error, LocalizedError {
    case badFrame(Int)

    public var errorDescription: String? {
        switch self {
        case .badFrame(let n): "Received a malformed message (\(n) bytes)"
        }
    }
}
