import AVFoundation
import StreamplaceKit
import SwiftUI
@preconcurrency import WebRTC

/// Low-latency live playback over WebRTC, as the upstream app does by default.
///
/// Signalling is one request: build a receive-only offer (one video, one
/// audio transceiver), wait for ICE gathering (the node doesn't take trickled
/// candidates), POST it to `place.stream.playback.whep`, apply the answer.
/// While the streamer is offline it retries every 5 seconds, like upstream.
@MainActor
@Observable
final class WebRTCPlayback {
    private(set) var problem: PlaybackController.Problem?
    private(set) var isPlaying = false
    /// Set after repeated non-offline failures; the screen falls back to HLS.
    private(set) var gaveUp = false

    /// Frames are drawn here; add it to the view hierarchy once.
    let videoView: RTCMTLVideoView = {
        let v = RTCMTLVideoView(frame: .zero)
        v.videoContentMode = .scaleAspectFit
        v.backgroundColor = .black
        return v
    }()

    private static let factory: RTCPeerConnectionFactory = {
        // Playback only: a playback session, so starting a stream never asks
        // for the microphone and audio follows the ringer like other video.
        let audio = RTCAudioSessionConfiguration.webRTC()
        audio.category = AVAudioSession.Category.playback.rawValue
        audio.mode = AVAudioSession.Mode.moviePlayback.rawValue
        audio.categoryOptions = []
        RTCAudioSessionConfiguration.setWebRTC(audio)
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    /// One peer connection attempt. Each run of the loop owns its own, so a
    /// cancelled run can only ever close what it created.
    private final class Session {
        let peer: RTCPeerConnection
        let observer: PeerObserver
        init(peer: RTCPeerConnection, observer: PeerObserver) {
            self.peer = peer
            self.observer = observer
        }
    }

    private var current: Session?
    private var videoTrack: RTCVideoTrack?
    private var task: Task<Void, Never>?

    func start(api: StreamplaceAPI, streamer: String) {
        stop()
        gaveUp = false
        problem = nil
        task = Task { [weak self] in await self?.run(api: api, streamer: streamer) }
    }

    func stop() {
        task?.cancel()
        task = nil
        if let current { close(current) }
        isPlaying = false
    }

    /// Lets WebRTC be tried again after `gaveUp` sent the screen to HLS.
    func resetGiveUp() {
        gaveUp = false
    }

    func markEnded() {
        stop()
        problem = .ended
    }

    // MARK: Connection loop

    private func run(api: StreamplaceAPI, streamer: String) async {
        var failures = 0
        while !Task.isCancelled {
            var session: Session?
            do {
                let s = try makeSession()
                session = s
                try await connect(s, api: api, streamer: streamer)
                failures = 0
                problem = nil
                isPlaying = true
                // Stay here until the connection fails for good or the task is cancelled.
                await s.observer.waitForDisconnect()
                isPlaying = false
            } catch {
                // A cancelled run (restart, leaving the screen) must not touch
                // shared state: the new run owns it now.
                if Task.isCancelled {
                    if let session { close(session) }
                    return
                }
                switch error {
                case StreamplaceError.notLive:
                    problem = .offline
                default:
                    failures += 1
                    if failures >= 2 {
                        // Let the caller switch to HLS rather than retrying forever.
                        gaveUp = true
                        problem = .failed(error.localizedDescription)
                        if let session { close(session) }
                        return
                    }
                }
            }
            if let session { close(session) }
            if Task.isCancelled { return }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private func makeSession() throws -> Session {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.iceServers = [RTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"])]
        let observer = PeerObserver()
        guard let peer = Self.factory.peerConnection(with: config,
                                                     constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil),
                                                     delegate: observer) else {
            throw StreamplaceError.invalidResponse
        }
        let session = Session(peer: peer, observer: observer)
        observer.onTrack = { [weak self, weak session] track in
            guard let self, let session, self.current === session else { return }
            self.attach(track)
        }
        current = session
        return session
    }

    private func connect(_ session: Session, api: StreamplaceAPI, streamer: String) async throws {
        let peer = session.peer
        let recvOnly = RTCRtpTransceiverInit()
        recvOnly.direction = .recvOnly
        peer.addTransceiver(of: .video, init: recvOnly)
        peer.addTransceiver(of: .audio, init: recvOnly)

        let offer = try await peer.offer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        try await peer.setLocalDescription(offer)
        await session.observer.waitForGathering(timeout: .seconds(1))
        try Task.checkCancellation()

        guard let local = peer.localDescription?.sdp else { throw StreamplaceError.invalidResponse }
        let munged = SDP.forcingOpusStereo(SDP.removingCodec("AV1", from: local))
        let answer = try await api.whepAnswer(offer: munged, streamer: streamer)
        try Task.checkCancellation()
        try await peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))

        // Attach the video track from the transceiver (didAdd may not fire for recvonly).
        if current === session {
            for t in peer.transceivers where t.mediaType == .video {
                if let track = t.receiver.track as? RTCVideoTrack { attach(track) }
            }
        }
        try await session.observer.waitForConnected(timeout: .seconds(10))
        try Task.checkCancellation()
    }

    private func attach(_ track: RTCMediaStreamTrack) {
        guard let video = track as? RTCVideoTrack, video !== videoTrack else { return }
        videoTrack?.remove(videoView)
        videoTrack = video
        video.add(videoView)
    }

    /// Closes one session. Only detaches the shared video view if that
    /// session is still the current one.
    private func close(_ session: Session) {
        session.observer.cancelAll()
        session.peer.close()
        if current === session {
            videoTrack?.remove(videoView)
            videoTrack = nil
            current = nil
        }
    }
}

/// Receives RTCPeerConnection callbacks (on WebRTC's signalling thread) and
/// turns the ones we wait on into async waits on the main actor.
private final class PeerObserver: NSObject, RTCPeerConnectionDelegate, @unchecked Sendable {
    @MainActor var onTrack: ((RTCMediaStreamTrack) -> Void)?
    @MainActor private var gathered = false
    @MainActor private var connected = false
    @MainActor private var disconnected = false
    @MainActor private var gatherWaiters: [CheckedContinuation<Void, Never>] = []
    @MainActor private var connectWaiters: [CheckedContinuation<Void, Error>] = []
    @MainActor private var disconnectWaiters: [CheckedContinuation<Void, Never>] = []
    /// `.disconnected` often recovers by itself; only give up if it lasts.
    @MainActor private var graceTimer: Task<Void, Never>?

    @MainActor func waitForGathering(timeout: Duration) async {
        if gathered { return }
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.finishGathering()
        }
        await withCheckedContinuation { gatherWaiters.append($0) }
        timer.cancel()
    }

    @MainActor func waitForConnected(timeout: Duration) async throws {
        if connected { return }
        if disconnected { throw StreamplaceError.invalidResponse }
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.failConnect()
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { connectWaiters.append($0) }
    }

    @MainActor func waitForDisconnect() async {
        if disconnected { return }
        await withCheckedContinuation { disconnectWaiters.append($0) }
    }

    @MainActor func cancelAll() {
        graceTimer?.cancel()
        finishGathering()
        failConnect()
        markDisconnected()
    }

    @MainActor private func finishGathering() {
        gathered = true
        gatherWaiters.forEach { $0.resume() }
        gatherWaiters = []
    }

    @MainActor private func failConnect() {
        let waiters = connectWaiters
        connectWaiters = []
        waiters.forEach { $0.resume(throwing: StreamplaceError.invalidResponse) }
    }

    @MainActor private func markConnected() {
        connected = true
        let waiters = connectWaiters
        connectWaiters = []
        waiters.forEach { $0.resume() }
    }

    @MainActor private func markDisconnected() {
        disconnected = true
        failConnect()
        disconnectWaiters.forEach { $0.resume() }
        disconnectWaiters = []
    }

    // MARK: RTCPeerConnectionDelegate

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        guard newState == .complete else { return }
        Task { @MainActor in self.finishGathering() }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Task { @MainActor in
            switch newState {
            case .connected:
                self.graceTimer?.cancel()
                self.markConnected()
            case .disconnected where self.connected:
                self.graceTimer?.cancel()
                // Holds the observer for at most the grace period; cancelAll() ends it sooner.
                self.graceTimer = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled else { return }
                    self.markDisconnected()
                }
            case .failed, .closed, .disconnected:
                self.graceTimer?.cancel()
                self.markDisconnected()
            default: break
            }
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        guard let track = rtpReceiver.track else { return }
        Task { @MainActor in self.onTrack?(track) }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}

/// Hosts the WebRTC video view in SwiftUI.
struct WebRTCVideoView: UIViewRepresentable {
    let playback: WebRTCPlayback

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        let video = playback.videoView
        if video.superview !== container {
            video.removeFromSuperview()
            video.frame = container.bounds
            video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(video)
        }
    }
}
