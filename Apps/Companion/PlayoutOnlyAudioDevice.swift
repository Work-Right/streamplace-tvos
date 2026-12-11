import AVFoundation
import AudioToolbox
@preconcurrency import WebRTC

/// A WebRTC audio device that only plays.
///
/// WebRTC's built-in audio device opens a voice-processing unit with the
/// microphone enabled as soon as a remote audio track starts, even on a
/// receive-only connection. On a device that's a microphone access, and an app
/// without `NSMicrophoneUsageDescription` is killed by the system. A viewer
/// never needs the mic, so this drives a RemoteIO unit with output only and
/// pulls decoded PCM from WebRTC in the render callback.
final class PlayoutOnlyAudioDevice: NSObject, RTCAudioDevice, @unchecked Sendable {
    // State is touched from WebRTC's worker thread and the main thread; the
    // render thread only reads `playoutBlock`, set before the unit starts.
    private let lock = NSLock()
    private var delegate: RTCAudioDeviceDelegate?
    private var unit: AudioUnit?
    private var playoutBlock: RTCAudioDeviceGetPlayoutDataBlock?
    private var initialized = false
    private var playoutInitialized = false
    private var playing = false
    private var interruptionObserver: NSObjectProtocol?

    private static let channels: UInt32 = 2

    // MARK: Format

    var deviceOutputSampleRate: Double {
        let rate = AVAudioSession.sharedInstance().sampleRate
        return rate > 0 ? rate : 48_000
    }
    var outputIOBufferDuration: TimeInterval { AVAudioSession.sharedInstance().ioBufferDuration }
    var outputNumberOfChannels: Int { Int(Self.channels) }
    var outputLatency: TimeInterval { AVAudioSession.sharedInstance().outputLatency }

    // Recording is never used; report a plausible format so the ADM is happy.
    var deviceInputSampleRate: Double { deviceOutputSampleRate }
    var inputIOBufferDuration: TimeInterval { outputIOBufferDuration }
    var inputNumberOfChannels: Int { 1 }
    var inputLatency: TimeInterval { 0 }

    // MARK: Lifecycle

    var isInitialized: Bool { lock.withLock { initialized } }

    func initialize(with delegate: RTCAudioDeviceDelegate) -> Bool {
        lock.withLock {
            self.delegate = delegate
            initialized = true
        }
        return true
    }

    func terminateDevice() -> Bool {
        _ = stopPlayout()
        lock.withLock {
            disposeUnit()
            delegate = nil
            initialized = false
            playoutInitialized = false
        }
        return true
    }

    // MARK: Playout

    var isPlayoutInitialized: Bool { lock.withLock { playoutInitialized } }
    var isPlaying: Bool { lock.withLock { playing } }

    func initializePlayout() -> Bool {
        lock.withLock {
            guard initialized else { return false }
            if playoutInitialized { return true }
            playoutInitialized = makeUnit()
            return playoutInitialized
        }
    }

    func startPlayout() -> Bool {
        lock.withLock {
            guard playoutInitialized, let unit, let delegate else { return false }
            if playing { return true }
            // The app's session is already .playback/.moviePlayback (set at launch).
            try? AVAudioSession.sharedInstance().setActive(true)
            playoutBlock = delegate.getPlayoutData
            guard AudioOutputUnitStart(unit) == noErr else { playoutBlock = nil; return false }
            playing = true
            observeInterruptions()
            return true
        }
    }

    func stopPlayout() -> Bool {
        lock.withLock {
            guard playing else { return true }
            if let unit { AudioOutputUnitStop(unit) }
            playing = false
            playoutBlock = nil
            if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
            interruptionObserver = nil
            return true
        }
    }

    // MARK: Recording (never: there's no microphone in a viewer)

    var isRecordingInitialized: Bool { false }
    var isRecording: Bool { false }
    func initializeRecording() -> Bool { false }
    func startRecording() -> Bool { false }
    func stopRecording() -> Bool { true }

    // MARK: Audio unit

    /// Output-only RemoteIO with interleaved 16-bit stereo, which is what WebRTC renders.
    private func makeUnit() -> Bool {
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                             componentSubType: kAudioUnitSubType_RemoteIO,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &desc) else { return false }
        var newUnit: AudioUnit?
        guard AudioComponentInstanceNew(component, &newUnit) == noErr, let newUnit else { return false }

        // Input (bus 1) stays disabled, which is RemoteIO's default; set it explicitly anyway.
        var off: UInt32 = 0
        var on: UInt32 = 1
        let size = UInt32(MemoryLayout<UInt32>.size)
        var ok = AudioUnitSetProperty(newUnit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &off, size) == noErr
        ok = ok && AudioUnitSetProperty(newUnit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &on, size) == noErr

        let bytesPerFrame = UInt32(MemoryLayout<Int16>.size) * Self.channels
        var format = AudioStreamBasicDescription(mSampleRate: deviceOutputSampleRate,
                                                 mFormatID: kAudioFormatLinearPCM,
                                                 mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                                 mBytesPerPacket: bytesPerFrame, mFramesPerPacket: 1,
                                                 mBytesPerFrame: bytesPerFrame, mChannelsPerFrame: Self.channels,
                                                 mBitsPerChannel: 16, mReserved: 0)
        ok = ok && AudioUnitSetProperty(newUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                        &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)) == noErr

        var callback = AURenderCallbackStruct(inputProc: Self.render,
                                              inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        ok = ok && AudioUnitSetProperty(newUnit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                        &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr
        ok = ok && AudioUnitInitialize(newUnit) == noErr
        guard ok else {
            AudioComponentInstanceDispose(newUnit)
            return false
        }
        unit = newUnit
        return true
    }

    private func disposeUnit() {
        guard let unit else { return }
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        self.unit = nil
    }

    /// Render thread: ask WebRTC for the next `frameCount` frames, or play silence.
    private static let render: AURenderCallback = { refCon, flags, timestamp, bus, frames, ioData in
        guard let ioData else { return noErr }
        let device = Unmanaged<PlayoutOnlyAudioDevice>.fromOpaque(refCon).takeUnretainedValue()
        if let block = device.playoutBlock {
            return block(flags, timestamp, Int(bus), frames, ioData)
        }
        for buffer in UnsafeMutableAudioBufferListPointer(ioData) {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        flags.pointee.insert(.unitRenderAction_OutputIsSilence)
        return noErr
    }

    // MARK: Interruptions (calls, Siri, other apps)

    private func observeInterruptions() {
        guard interruptionObserver == nil else { return }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: nil
        ) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            self.lock.withLock {
                guard self.playing, let unit = self.unit else { return }
                switch type {
                case .began:
                    AudioOutputUnitStop(unit)
                case .ended:
                    try? AVAudioSession.sharedInstance().setActive(true)
                    AudioOutputUnitStart(unit)
                @unknown default:
                    break
                }
            }
        }
    }
}
