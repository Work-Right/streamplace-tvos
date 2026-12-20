import Foundation
import Observation

/// Live chat and stream metadata for one streamer, fed by the node's
/// WebSocket. It reconnects with backoff, and the server replays recent
/// history on every connect, which the reducer de-duplicates.
@MainActor
@Observable
public final class ChatRoom {
    public enum Connection: Equatable, Sendable {
        case connecting
        case live
        case reconnecting(attempt: Int)
        case stopped
    }

    public private(set) var state = ChatState()
    public private(set) var connection: Connection = .stopped

    public let streamer: String
    public let api: StreamplaceAPI
    private let session: URLSession
    private var runTask: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?

    public init(streamer: String, api: StreamplaceAPI, session: URLSession = .shared) {
        self.streamer = streamer
        self.api = api
        self.session = session
    }

    public var messages: [ChatMessage] { state.messages }

    public func start() {
        guard runTask == nil else { return }
        connection = .connecting
        let api = self.api
        let streamer = self.streamer
        let session = self.session
        // Runs on the main actor; `receive()` suspends, so the UI isn't blocked.
        runTask = Task { [weak self] in
            var attempt = 0
            // The teleport to ask the node to restore on the next connect.
            var resume: StrongRef?
            while !Task.isCancelled {
                guard self != nil else { return } // room was released
                let task = session.webSocketTask(with: api.websocketURL(streamer: streamer, resumeTeleport: resume))
                task.maximumMessageSize = 4 << 20
                self?.socket = task
                task.resume()
                var receivedAny = false
                do {
                    while !Task.isCancelled {
                        let message = try await task.receive()
                        let data: Data
                        switch message {
                        case .string(let s): data = Data(s.utf8)
                        case .data(let d): data = d
                        @unknown default: continue
                        }
                        if !receivedAny {
                            receivedAny = true
                            attempt = 0
                            self?.setConnection(.live)
                        }
                        // Skip frames we can't parse rather than dropping the link.
                        if let event = try? ChatEvent.decode(data) {
                            self?.apply(event)
                        }
                    }
                } catch {
                    task.cancel(with: .goingAway, reason: nil)
                }
                if Task.isCancelled { break }
                // Keep an earlier hint if this attempt failed before the snapshot.
                if receivedAny { resume = nil }
                if let t = self?.state.activeTeleport, let uri = t.uri, let cid = t.cid {
                    resume = StrongRef(uri: uri, cid: cid)
                }
                self?.state.connectionLost()
                attempt += 1
                self?.setConnection(.reconnecting(attempt: attempt))
                // 1s, 2s, 4s … capped at 30s, with jitter.
                let base = min(30.0, pow(2.0, Double(min(attempt - 1, 5))))
                try? await Task.sleep(for: .seconds(base * Double.random(in: 0.8...1.2)))
            }
        }
    }

    public func stop() {
        runTask?.cancel()
        runTask = nil
        // Cancelling the socket ends any pending receive() immediately.
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        connection = .stopped
    }

    private func setConnection(_ c: Connection) {
        connection = c
        if c == .live { state.clearError() }
    }

    private func apply(_ event: ChatEvent) {
        state.apply(event)
    }

    #if DEBUG
    /// Feeds an event as if the node sent it, for driving the simulator.
    public func simulate(_ event: ChatEvent) {
        state.apply(event)
    }
    #endif

    /// Lets an optimistic send show up immediately. The server echo, which
    /// has the same URI, replaces it.
    public func insertLocal(_ message: ChatMessage) {
        // The node's copy may have arrived first, and has more in it (name colour, badges).
        guard !state.messages.contains(where: { $0.uri == message.uri }) else { return }
        state.apply(.message(message))
    }
}
