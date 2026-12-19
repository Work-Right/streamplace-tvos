# 0004 — WebRTC playback on iOS with Google's WebRTC build

**Status:** Accepted

**Date:** 2026-12-10

## Context

The iOS app is growing from a companion into a full viewer (phase 1 of the
native rewrite). Upstream plays live streams over WebRTC by default, about a
second behind the broadcaster, and uses HLS (several seconds behind) only as a
fallback. AVPlayer has no WebRTC support, so matching upstream needs a WebRTC
stack.

Options considered:

- **`stasel/WebRTC`**: Google's WebRTC prebuilt as an XCFramework for Swift
  Package Manager, with the standard `RTC*` API. Version 158 at the time of
  writing.
- **`livekit/webrtc-xcframework`**: LiveKit's build of the same code with an
  `LKRTC*` prefix. It also builds for tvOS.
- **HLS only**: no new dependency, but latency is several seconds and the app
  would differ from upstream.

## Decision

- Use `stasel/WebRTC`, pinned to an exact version, in the **iOS app target
  only**. StreamplaceKit stays dependency-free.
- StreamplaceKit holds the testable parts: the WHEP request
  (`place.stream.playback.whep`) and the SDP edits upstream makes (strip AV1,
  force Opus stereo).
- Playback is WebRTC unless one of these holds, in which case it's HLS:
  - the viewer turned off "Low Latency";
  - the latest `place.stream.segment` has B-frames, which WebRTC can't carry
    (upstream forces HLS here too);
  - WebRTC failed twice for reasons other than "not live".
- Audio goes through our own output-only audio device
  (`PlayoutOnlyAudioDevice`, a RemoteIO unit with input disabled) passed to
  `RTCPeerConnectionFactory(…audioDevice:)`. WebRTC's default audio device opens
  a voice-processing unit with the microphone enabled as soon as a remote audio
  track plays, even on a receive-only connection. On hardware that is a
  microphone access, and iOS kills an app without `NSMicrophoneUsageDescription`
  (the simulator doesn't enforce this, so it only showed up on a device). A
  viewer never needs the mic, so we neither declare it nor prompt for it.

## Consequences

- The iOS app download grows by the WebRTC framework (tens of MB).
- PiP works in both modes. iOS can't put WebRTC's Metal view in a PiP window, so
  WebRTC frames are drawn through an `AVSampleBufferDisplayLayer`
  (`LiveVideoView.swift`, added 2026-12-19; before that only HLS had PiP).
- The TV app stays on HLS. If low latency on tvOS is wanted later,
  `livekit/webrtc-xcframework` is the build that supports tvOS.
- Version bumps are deliberate (`exactVersion` in `project.yml`).
