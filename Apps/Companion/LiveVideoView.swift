import AVKit
import VideoToolbox
@preconcurrency import WebRTC

/// Shows WebRTC video through an `AVSampleBufferDisplayLayer`.
///
/// WebRTC's own `RTCMTLVideoView` draws with Metal, which iOS can't move into
/// a Picture in Picture window. It can do that with a sample buffer layer.
final class LiveVideoView: UIView {
    override static var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    private(set) lazy var renderer = SampleBufferRenderer(displayLayer.sampleBufferRenderer)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// Turns decoded WebRTC frames into sample buffers and shows each one at once.
/// WebRTC has already paced them, so there's no timebase to follow.
final class SampleBufferRenderer: NSObject, RTCVideoRenderer, @unchecked Sendable {
    // Frames arrive on WebRTC's decoding thread; `isPaused` is set from the main
    // thread. The lock guards everything below.
    private let lock = NSLock()
    private let output: AVSampleBufferVideoRenderer
    // Separate pools: a sideways frame's copy and its rotated result differ in size.
    private var copies = NV12Pool()
    private var rotated = NV12Pool()
    private var rotationSession: VTPixelRotationSession?
    private var format: CMVideoFormatDescription?
    private var paused = false

    init(_ output: AVSampleBufferVideoRenderer) {
        self.output = output
    }

    /// While paused, the last frame stays on screen.
    var isPaused: Bool {
        get { lock.withLock { paused } }
        set { lock.withLock { paused = newValue } }
    }

    /// Removes the frame on screen.
    func clear() {
        lock.withLock { output.flush(removingDisplayedImage: true) }
    }

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        lock.withLock {
            guard !paused, let image = pixelBuffer(for: frame), let sample = sampleBuffer(for: image) else { return }
            // iOS takes the decoder away in the background (e.g. with the screen
            // locked); the renderer then refuses frames until it's flushed.
            if output.status == .failed || output.requiresFlushToResumeDecoding { output.flush() }
            output.enqueue(sample)
        }
    }

    // MARK: Frame → pixel buffer

    private func pixelBuffer(for frame: RTCVideoFrame) -> CVPixelBuffer? {
        let upright: CVPixelBuffer?
        if let native = frame.buffer as? RTCCVPixelBuffer, !native.requiresCropping() {
            upright = native.pixelBuffer // hardware decoder: no copy
        } else {
            upright = copyToNV12(frame.buffer.toI420())
        }
        guard let upright, frame.rotation != ._0 else { return upright }
        return rotate(upright, by: frame.rotation)
    }

    private func copyToNV12(_ source: any RTCI420BufferProtocol) -> CVPixelBuffer? {
        let width = Int(source.width), height = Int(source.height)
        guard let target = copies.makeBuffer(width: width, height: height),
              CVPixelBufferLockBaseAddress(target, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(target, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(target, 0)?.assumingMemoryBound(to: UInt8.self),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(target, 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(target, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(target, 1)
        for row in 0..<height {
            memcpy(luma + row * lumaStride, source.dataY + row * Int(source.strideY), width)
        }
        let chromaWidth = Int(source.chromaWidth)
        for row in 0..<Int(source.chromaHeight) {
            let out = chroma + row * chromaStride
            let u = source.dataU + row * Int(source.strideU)
            let v = source.dataV + row * Int(source.strideV)
            for x in 0..<chromaWidth {
                out[2 * x] = u[x]
                out[2 * x + 1] = v[x]
            }
        }
        return target
    }

    private func rotate(_ source: CVPixelBuffer, by rotation: RTCVideoRotation) -> CVPixelBuffer? {
        if rotationSession == nil {
            VTPixelRotationSessionCreate(kCFAllocatorDefault, &rotationSession)
        }
        guard let rotationSession else { return nil }
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        let angle = switch rotation {
        case ._90: kVTRotation_CW90
        case ._180: kVTRotation_180
        case ._270: kVTRotation_CCW90
        default: kVTRotation_0
        }
        VTSessionSetProperty(rotationSession, key: kVTPixelRotationPropertyKey_Rotation, value: angle)
        let sideways = rotation == ._90 || rotation == ._270
        guard let target = rotated.makeBuffer(width: sideways ? height : width, height: sideways ? width : height),
              VTPixelRotationSessionRotateImage(rotationSession, source, target) == noErr else { return nil }
        return target
    }

    // MARK: Pixel buffer → sample buffer

    private func sampleBuffer(for image: CVPixelBuffer) -> CMSampleBuffer? {
        if format.map({ !CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: image) }) ?? true {
            format = nil
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
                                                         formatDescriptionOut: &format)
        }
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
                                                 formatDescription: format, sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        guard let sample else { return nil }
        if let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(all) > 0 {
            let attachments = unsafeBitCast(CFArrayGetValueAtIndex(all, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(attachments,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

/// Reuses IOSurface-backed NV12 buffers, which the display layer requires.
private struct NV12Pool {
    private var pool: CVPixelBufferPool?
    private var size = (width: 0, height: 0)

    mutating func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if pool == nil || size != (width, height) {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            ]
            pool = nil
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
            size = (width, height)
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }
}

/// Picture in Picture for a `LiveVideoView`. It starts by itself when the
/// viewer leaves the app during playback, and ends when they come back.
@MainActor
final class LivePictureInPicture: NSObject {
    /// Whether video is playing now; only then does leaving the app start PiP.
    var isPlaying: () -> Bool = { false }
    /// The viewer pressed play or pause in the PiP window.
    var onSetPlaying: (Bool) -> Void = { _ in }
    /// The viewer closed the PiP window without returning to the app.
    var onClose: () -> Void = {}

    private var controller: AVPictureInPictureController?
    private var isRestoring = false
    private var isStarting = false
    private var stopOnceStarted = false

    init(view: LiveVideoView) {
        super.init()
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: view.displayLayer,
                                                               playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.requiresLinearPlayback = true // live: no skipping
        self.controller = controller
    }

    /// Call whenever `isPlaying` changes.
    func playbackStateChanged() {
        controller?.invalidatePlaybackState()
    }

    func stop() {
        if isStarting {
            // iOS ignores a stop during the opening animation.
            stopOnceStarted = true
        } else if let controller, controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        }
    }
}

extension LivePictureInPicture: @preconcurrency AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        onSetPlaying(playing)
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) // live
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        !isPlaying()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

extension LivePictureInPicture: @preconcurrency AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isRestoring = false
        isStarting = true
        stopOnceStarted = false
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isStarting = false
        if stopOnceStarted { controller.stopPictureInPicture() }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: any Error) {
        isStarting = false
        print("PiP failed to start: \(error.localizedDescription)")
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        // The stream's screen is still there, so there's nothing to rebuild.
        isRestoring = true
        completionHandler(true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        if !isRestoring, UIApplication.shared.applicationState == .background { onClose() }
        isRestoring = false
    }
}
