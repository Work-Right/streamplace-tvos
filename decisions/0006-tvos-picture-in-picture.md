# 0006 — Picture in Picture on Apple TV: the standard player, and real subtitle tracks

**Status:** Accepted

**Date:** 2026-12-19

## Context

Viewers want a stream in the corner while they watch a show in another app. They
can't hear the stream then, so captions matter. The behaviour is in the
[design](../superpowers/specs/2026-12-19-tvos-pip-captions-design.md).

We tested on a 4K 3rd gen (tvOS 26.6) and a 4K 2nd gen (tvOS 27.2.1):

- tvOS won't show frames we draw. With a sample-buffer source, PiP never becomes
  possible. Layers added over the video don't appear either.
- HLS subtitles do appear, but too small to read from a sofa.
- Giving the open window another `AVPlayer` pauses the show in the other app.
  Changing the item in the same player, with the audio session mixing, doesn't.
- When the window closes, the show pauses unless we deactivate our audio session
  with `.notifyOthersOnDeactivation`.
- Once the window closes over another app, tvOS suspends us. Nothing on the phone
  can wake the app or start PiP again.

## Decision

- **The standard `AVPlayerViewController` starts PiP.** `PictureInPicture` keeps it
  alive once its screen is gone. `TVAppModel` has a mode for it and decides what
  every event means.
- **Captions are the stream's own subtitle track**, turned on and enlarged to 250%
  while the window is open, and put back afterwards.
- **One `AVPlayer` for the life of a window.** Switching stream hands the
  `PlaybackController` to the new session.
- **The companion link stays up in PiP**, so the phone is the remote.
  `NowPlaying.overAnotherApp` tells it that Stop will end the link, and it asks first.

## Consequences

- Captions need the server to send them
  ([streamplace#1333](https://github.com/streamplace/streamplace/pull/1333)) until the
  TV can make its own (issue #55).
- A multiview can't go into PiP: it's several players.
- The simulator doesn't support PiP, so changes here need an Apple TV.
- Coming back to full screen from another app shows a brief black flash.
