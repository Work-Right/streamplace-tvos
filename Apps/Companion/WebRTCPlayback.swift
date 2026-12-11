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

    private var peer: RTCPeerConnection?
    private var observer: PeerObserver?
    private var videoTrack: RTCVideoTrack?
    private var task: Task<Void, Never>?
    private var failures = 0

    func start(api: StreamplaceAPI, streamer: String) {
        stop()
        gaveUp = false
        failures = 0
        problem = nil
        task = Task { [weak self] in await self?.run(api: api, streamer: streamer) }
    }

    func stop() {
        task?.cancel()
        task = nil
        teardown()
        isPlaying = false
    }

    func markEnded() {
        stop()
        problem = .ended
    }

    // MARK: Connection loop

    private func run(api: StreamplaceAPI, streamer: String) async {
        while !Task.isCancelled {
            do {
                try await connect(api: api, streamer: streamer)
                // Stay here until the connection drops or the task is cancelled.
                await waitUntilDisconnected()
                if Task.isCancelled { return }
                problem = nil
                isPlaying = false
            } catch StreamplaceError.notLive {
                problem = .offline
            } catch is CancellationError {
                return
            } catch {
                failures += 1
                if failures >= 2 {
                    // Let the caller switch to HLS rather than retrying forever.
                    gaveUp = true
                    problem = .failed(error.localizedDescription)
                    teardown()
                    return
                }
            }
            teardown()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private func connect(api: StreamplaceAPI, streamer: String) async throws {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.iceServers = [RTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"])]
        let observer = PeerObserver()
        observer.onTrack = { [weak self] track in self?.attach(track) }
        guard let peer = Self.factory.peerConnection(with: config,
                                                     constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil),
                                                     delegate: observer) else {
            throw StreamplaceError.invalidResponse
        }
        self.peer = peer
        self.observer = observer

        let recvOnly = RTCRtpTransceiverInit()
        recvOnly.direction = .recvOnly
        peer.addTransceiver(of: .video, init: recvOnly)
        peer.addTransceiver(of: .audio, init: recvOnly)

        let offer = try await peer.offer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        try await peer.setLocalDescription(offer)
        await observer.waitForGathering(timeout: .seconds(1))
        try Task.checkCancellation()

        guard let local = peer.localDescription?.sdp else { throw StreamplaceError.invalidResponse }
        let munged = SDP.forcingOpusStereo(SDP.removingCodec("AV1", from: local))
        let answer = try await api.whepAnswer(offer: munged, streamer: streamer)
        try Task.checkCancellation()
        try await peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))

        // Attach the video track from the transceiver (didAdd may not fire for recvonly).
        for t in peer.transceivers where t.mediaType == .video {
            if let track = t.receiver.track as? RTCVideoTrack { attach(track) }
        }
        try await observer.waitForConnected(timeout: .seconds(10))
        failures = 0
        problem = nil
        isPlaying = true
    }

    private func waitUntilDisconnected() async {
        guard let observer else { return }
        await observer.waitForDisconnect()
    }

    private func attach(_ track: RTCMediaStreamTrack) {
        guard let video = track as? RTCVideoTrack, video !== videoTrack else { return }
        videoTrack?.remove(videoView)
        videoTrack = video
        video.add(videoView)
    }

    private func teardown() {
        videoTrack?.remove(videoView)
        videoTrack = nil
        observer?.cancelAll()
        peer?.close()
        peer = nil
        observer = nil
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
            case .connected: self.markConnected()
            case .failed, .disconnected, .closed: self.markDisconnected()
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
