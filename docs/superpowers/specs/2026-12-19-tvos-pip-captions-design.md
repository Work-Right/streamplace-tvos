# Cross-app Picture in Picture on Apple TV, with captions

Date: 2026-12-19. Status: approved.
Issues: #54 (part 1), #55 (part 2). Each part gets its own plan and PR.

## Goal

Watch a show in another Apple TV app with a Streamplace stream in the corner,
and follow the stream by its captions.

## What we measured

A throwaway app on both of Bryan's Apple TVs, playing Apple's sample HLS stream.

| | 4K 3rd gen (tvOS 26.6) | 4K 2nd gen (tvOS 27.2.1) |
|---|---|---|
| PiP over another app | works | works |
| Sound with both playing | not asked | only the other app |
| HLS subtitles in the PiP window | yes | yes, too small by default |
| Subtitles at 2.5× | comfortable to read | not tried |
| `SpeechTranscriber` | available, 30 locales | unavailable |
| Speed | about 40× real time, also in the background during PiP | n/a |

Also found:

- tvOS PiP can't show frames we draw. With a sample-buffer source,
  `isPictureInPicturePossible` stays false; swapping one in mid-PiP crashes.
- Layers added on top of the player layer don't appear in PiP.
- Giving an open PiP window a different `AVPlayer`, or taking its player away,
  works but pauses the other app's show. Changing the item in the same player,
  with the audio session set to `.mixWithOthers`, doesn't, and the stream still
  can't be heard over the show.

So captions in PiP have to be a real HLS subtitle track.

Streamplace's server captions are [PR 1333](https://github.com/streamplace/streamplace/pull/1333),
still a draft. It adds HLS `SUBTITLES` renditions, which is what this design
needs. Whether nodes caption streams by default is still being discussed there.

## Part 1: Picture in Picture

### Behaviour

- **Start:** the standard player's PiP button. The app returns to Browse.
- **Back to full screen:** shows the same stream without reloading.
- **Close the window:** stops the stream.
- **Play another stream with the app open:** closes PiP and plays it full screen.
- **Play another stream from the phone with the app in the background:** the PiP
  window switches to it, because the app can't bring itself to the front.
- **Phone remote:** stays connected while PiP is up. Stop closes PiP. "Add to TV"
  from the background only adds to the saved lineup.
- **Teleport:** PiP follows it when the countdown ends, as full screen does.
- **Stream ends:** PiP closes. **Stream drops:** PiP stays and retries, as now.
- **Multiview:** has no PiP. Starting a multiview closes PiP.

### Captions in PiP

- When PiP starts, captions turn on if the stream has a subtitle track: the
  selected one, else the best match for the TV's languages, else the first.
- They're drawn at 2.5× the normal size (`kCMTextMarkupAttribute_RelativeFontSize`).
- Returning to full screen restores the previous selection and size.
- Every reload creates a new player item, so both are applied again to each item.
- Streams without a subtitle track just play.

### Code

- **`PlaybackController`** (`Apps/Shared/Playback.swift`): a `captionStyle` of
  `.standard` or `.pictureInPicture`, applied to the current item and every later one.
- **`PictureInPicture`** (new, `Apps/TV`): keeps the `AVPlayerViewController`
  alive while PiP is up, and is its delegate. It reports started, restore,
  closed and failed. It knows nothing about streams.
- **`TVAppModel`**: a new `Mode.pictureInPicture(StreamSession)`.
  - `isWatching` is false in it, so Browse shows.
  - `suspend()` leaves the companion server and chat socket running in it.
  - If PiP closes in the background, the normal suspend runs then.
- **Sound:** while PiP is up the audio session mixes with others, and a switch
  reuses the same `AVPlayer`, so the show in the other app isn't paused.
- **`PlayerScreen`**: hands its view controller to `PictureInPicture`. Today
  `dismantleUIViewController` takes the player away, which would end PiP.
- **Teleport**: the countdown lives in a view, which isn't on screen in PiP. Its
  waiting and handle lookup move into a type that the view and the model share.

### Failures

- PiP fails to start: stay full screen and keep playing.
- The system closes PiP (another app takes it, say): same as closing the window.
- The phone link drops in the background: the server's existing restart handles it.

### Testing

- Unit tests for caption choice and for teleport timing, including cancellation.
- The simulator reports PiP as unsupported, so the rest is a checklist on both
  Apple TVs: start, restore, close, switch from the phone while another app plays,
  teleport, stream end, an hour of PiP with the phone still connected.
- On the checklist too: the show never pauses when the stream switches, reloads or stops.

## Part 2: captions made on the TV

### Behaviour

- On TVs where `SpeechTranscriber.isAvailable`, a stream with no subtitle track
  gets one named "English (auto)", or the TV's language if it's supported.
- It's in the normal subtitles menu and off in full screen until chosen. In PiP
  it turns on like any other track.
- Server captions win. TVs that can't transcribe show nothing new.
- Audio is only transcribed while the track is selected, and never leaves the TV.
- The first use downloads Apple's speech model (about 9 seconds in our test).

### Approach

1. Load the stream's playlist through an `AVAssetResourceLoaderDelegate`, and add
   a `SUBTITLES` rendition to it.
2. Read the stream's separate AAC audio rendition, decode it, and pass it to
   `SpeechTranscriber`.
3. Serve the result as live WebVTT segments that line up with the audio segments.

The audio reader reuses the player's playback session (`sid`), so one TV isn't
counted as two viewers. Playlist editing, cue building and WebVTT output are pure
code in `StreamplaceKit` with unit tests. Speech and loading stay in `Apps/TV`.

### Prove it first

None of this injection has been tested. Before building the feature, a spike on
the 3rd gen Apple TV with a live stream must show:

- captions within 1 second of the speech for at least 95% of phrases;
- at most 10 seconds of extra delay behind live;
- no added stalls in 30 minutes, including 10 in PiP under another app.

If it misses these, we stop, keep part 1, and rely on server captions.

## Not included

- PiP for a multiview, or two streams at once in and out of PiP.
- Captions on the iPhone app.
- Translation.
- Captions made by the phone for TVs that can't transcribe.
