# Multiview (quad-box) on Apple TV, with the phone as second screen

**Date:** 2026-12-19 · **Issue:** #48 · **Status:** awaiting Bryan's review

## Goal

Watch up to four live streams at once on the Apple TV, choose which one you
hear, change how they're arranged, and open one full screen and come back. The
iPhone/iPad app controls all of it and lets you switch between the streams'
chats.

## Decided by Bryan

- **Click to hear.** Moving the highlight never changes the sound. Clicking a
  stream switches the sound to it.
- Full screen is in the hold-Select menu, not on click.

## On the TV

### Building a multiview

- **From Browse:** hold Select on a stream → "Add to Multiview". Once the
  lineup has a stream, the Browse header shows "Watch Multiview (2)".
- **From the player:** an "Add to Multiview" button in the transport bar opens
  a picker of live streams. Choosing one starts a multiview of both.
- **From a multiview:** the empty "+" tile opens the same picker.
- The limit is four. At four, the add actions are disabled and say why. A
  stream can only be in the lineup once.

### Layouts

Every tile is 16:9. The order is the order in which streams were added.

```
 Same size        Big, strip below    Big, strip above
┌─────┬─────┐     ┌───────────┐       ┌───┬───┬───┐
│  1  │  2  │     │     1     │       │ 2 │ 3 │ 4 │
├─────┼─────┤     │           │       ├───┴───┴───┤
│  3  │  4  │     ├───┬───┬───┤       │     1     │
└─────┴─────┘     │ 2 │ 3 │ 4 │       │           │
                  └───┴───┴───┘       └───────────┘
```

- Same size: two streams sit side by side; three leave the fourth place for
  the "+" tile.
- Strip layouts: streams that aren't big share the strip, followed by "+" if
  there's room. Making another stream big swaps the two.
- The "+" tile shows only while the remote is in use. It hides after 5 seconds
  without input.
- The last layout is remembered between launches. The lineup isn't.

### Remote

| Input | In the multiview | With one tile full screen |
|---|---|---|
| Swipe / arrows | Move the highlight. Sound doesn't change. | Nothing |
| Click | Hear this stream. Click the one you're hearing to mute it. | Mute / unmute |
| Hold Select | Menu: Make Big, Full Screen, Layout, Show/Hide Chat, Remove | Menu: Show/Hide Chat, Back to Multiview |
| Play/Pause | Mute / unmute the stream you last heard | Same |
| Back | To Browse. Playback stops; "Watch Multiview" brings the lineup back. | Back to the multiview |

### Sound

- At most one stream is audible. It shows a speaker badge, which stays visible
  when the highlight is elsewhere.
- The first stream starts audible; added streams start muted.
- Opening full screen switches the sound to that stream, and it stays there on
  return.
- Removing the audible stream moves the sound to the big stream, or to the
  first one in the equal layout. If everything was muted, it stays muted.

### Full screen

The tile grows to fill the screen using the same player, so nothing reloads.
The other streams keep playing silently, so going back is instant. This costs
bandwidth, which we accept.

### Chat on the TV

Off when a multiview starts. When shown, it's a column on the right and the
tiles shrink to fit beside it. It shows the audible stream's chat, with the
streamer's name in the header. If everything is muted, it keeps the last one.

### When a stream has trouble

- Offline, ended and failed states appear inside that tile only. Existing retry
  behaviour applies per tile. An ended tile stays until it's removed.
- **Teleport:** the countdown shows on that tile, then only that tile switches.
  It keeps its place, size and sound. If the target is already in the lineup,
  the teleporting tile is removed, and its sound, size and full-screen state
  move to the target's tile.
- Removing streams until one is left hands that player to the normal
  full-screen player without reloading.

## On the phone and iPad

- The Apple TV tab's now-playing row becomes "Multiview · 3 streams" and opens
  the multiview screen.
- **Remote map:** a small picture of the TV's layout with thumbnails, names and
  a speaker badge. Tap a tile to hear it (tap again to mute). Its menu has Make
  Big, Full Screen / Back to Multiview, and Remove. Layout and TV-chat controls
  sit beside the map. It can collapse to leave more room for chat.
- **Chat switcher:** a row of streamers above the chat, one per stream, with
  unread counts. It starts on the audible stream. After that it changes only
  when you tap, so changing the TV's sound never moves you mid-message.
- Each stream keeps its own draft, reply target and unread count while you
  switch.
- If the stream you're chatting in is removed, the draft is dropped and the
  switcher moves to the audible stream. If it teleports, you follow it to the
  new chat, as today.
- iPad landscape shows the map and the chat side by side.
- **Add to TV:** on the Live tab's hold menu and the stream page's TV menu,
  next to "Play on TV". "Play on TV" keeps its meaning: it replaces what's
  showing with that one stream.
- The "On TV" badge and the phone's chat-only mode apply to every stream in the
  multiview, not only the audible one.

## How it's built

### StreamplaceKit (no UI, unit-tested)

- `MultiviewState`: the lineup, layout, big, audible, last-heard and
  full-screen streams. A pure value type that applies commands and enforces the
  rules above (limit, duplicates, where sound goes).
- `MultiviewGeometry`: a pure function from size, tile count and layout to tile
  frames. The TV and the phone's map both use it, so they always match.

### TV app

- `StreamSession`: one streamer's `PlaybackController` and `ChatRoom`. The app
  model owns the sessions, so a layout change never recreates a player.
- `MultiviewScreen` draws tiles with `AVPlayerLayer`. `AVPlayerViewController`
  remains the player for a single stream.
- `TVAppModel` holds `MultiviewState` and is the only place it changes. Remote
  and phone input go through the same commands.

### Phone link

The messages are added without changing the protocol version, so existing
pairings and older builds keep working. Unknown messages are already skipped.

- `welcome` gains an optional `features` list. The phone shows multiview
  controls only if the TV lists `multiview`.
- Phone → TV: `multiview(command)`: add, remove, hear, mute, make big, set
  layout, enter or leave full screen. It needs an authenticated connection,
  like the existing commands. The TV ignores commands for streams that aren't
  in the lineup and adds beyond four.
- "Add to TV" with one stream playing starts a multiview. With nothing playing,
  it plays that stream normally.
- TV → phone: `nowPlaying` gains an optional `multiview` snapshot: tiles with
  titles and status, layout, and the big, audible and full-screen streams. Its
  existing fields describe the audible stream, or the last one heard if muted,
  so an older phone build still works.
- The trust rules in ADR 0003 don't change. No credentials cross the link, and
  sign-in still uses the phone's own server setting. A new ADR will
  record the multiview additions.

## Main risk: four full-size streams

Streamplace offers a single quality per stream. Of three sampled on
2026-12-19, two were 1080p (about 6 and 10 Mbps) and one was 720p (2 Mbps).
Small tiles can't request a smaller version.

So the first build step is a bare four-player test on real hardware: the Living
Room TV (4K, 3rd generation) and the Guest Room TV (4K, 2nd generation). Bryan
gives the OK before anything is installed or launched on either.

**Pass:** four live streams for 10 minutes with no repeated stalls and under 1%
dropped frames. If a model fails, that model gets a lower limit (three or two)
and Bryan hears the numbers before work continues.

## Testing

- **Unit:** every `MultiviewState` rule, frames for each layout with one to
  four tiles, message round trips, old/new message compatibility, and rejection
  of unauthenticated multiview commands over real sockets.
- **Simulator:** each layout, full screen and back, offline and ended tiles, a
  fake teleport, and the phone map and chat switcher on iPhone and iPad. New
  debug launch arguments start a multiview without a remote.
- **Hardware:** the four-stream test, then a full pass with the Siri Remote and
  iPhone.

## Not included

- Hearing more than one stream at once, and per-stream volume.
- Lining the streams up in time with each other.
- Multiview video on the phone or iPad itself.
- Saved lineups, and dragging tiles into a different order.
