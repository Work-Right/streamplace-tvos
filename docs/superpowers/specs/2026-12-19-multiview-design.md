# Multiview (quad-box) on Apple TV, with the phone as second screen

**Date:** 2026-12-19 · **Issue:** #48 · **Status:** revised after independent review; awaiting Bryan's approval

## Goal

Watch up to four live streams at once on the Apple TV, choose which one you
hear, change how they're arranged, and open one full screen and come back. The
iPhone/iPad app controls all of it and lets you switch between the streams'
chats.

**Decided by Bryan:** clicking a stream switches the sound to it. Moving the
highlight never changes the sound. Full screen is in the hold-Select menu.

**Still to confirm with Bryan** (written below as recommended):

- Playing one stream on its own leaves your saved multiview alone.
- If one stream is full screen on the TV and you pick another to hear on the
  phone, full screen moves to that one.

## On the TV

### The lineup

The lineup is the set of streams in your multiview. It stays until you clear
it, change server or quit the app, even while nothing is playing. A stream can
be in it only once. The limit is four, or lower on a TV model that can't manage
four (see Main risk).

| You do this | Nothing playing | One stream playing | Multiview playing |
|---|---|---|---|
| Hold a stream in Browse → Add to Multiview | Joins the lineup; nothing starts | – | – |
| Player's "Add to Multiview" | – | The playing stream joins the lineup and the multiview opens. If the lineup was empty, a picker asks for a second stream first. | – |
| "+" tile | – | – | Picker; the choice joins |
| Phone's "Add to TV" | Joins the lineup and it starts. If the lineup was empty, the stream plays on its own. | Both the playing stream and the new one join, and the multiview opens | Joins |
| Click a stream in Browse, "Play on TV", or open a link | Plays alone; lineup kept | Replaces the stream; lineup kept | Plays alone; lineup kept |
| Back, or Stop on the phone | – | Stops; lineup kept | Stops; lineup kept |
| Change server | Lineup cleared | Stops; lineup cleared | Stops; lineup cleared |

- Browse's header shows "Watch Multiview (3)" when the lineup has two or more
  streams, or "1 stream in multiview" when it has one. Hold it to remove a
  stream or clear the lineup. The hold menu on a stream's card also offers
  Remove.
- If an add wouldn't fit, the action is disabled and says the multiview is full.
- Removing streams during a multiview until one is left switches to the normal
  player without interrupting it, and empties the lineup.

### Layouts

Every tile is 16:9.

```
 Same size        Big, strip below    Big, strip above
┌─────┬─────┐     ┌───────────┐       ┌───┬───┬───┐
│  1  │  2  │     │     1     │       │ 2 │ 3 │ 4 │
├─────┼─────┤     │           │       ├───┴───┴───┤
│  3  │  4  │     ├───┬───┬───┤       │     1     │
└─────┴─────┘     │ 2 │ 3 │ 4 │       │           │
                  └───┴───┴───┘       └───────────┘
```

- Streams start in the order you added them. "Make Big" swaps that stream with
  the big one, and the new order is kept if you change layout. Choosing Make Big
  in Same size switches to the last strip layout used.
- **Same size:** two streams sit side by side, centred, with "+" below them.
  Three streams leave the fourth place for "+".
- **Strip layouts:** "+" takes the next free place in the strip.
- Space for "+" is always reserved, so tiles never move when it appears or
  hides. It shows after any move, click or Play/Pause press, hides after 5
  seconds, and never hides while highlighted.
- The last layout is remembered between launches.

### Remote

| Input | In the multiview | With one stream full screen |
|---|---|---|
| Swipe / arrows | Move the highlight. Sound doesn't change. | Nothing |
| Click | Hear this stream. Click the one you're hearing to mute it. | Mute / unmute |
| Hold Select | Make Big, Full Screen, Layout, Show/Hide Chat, Try Again (if it failed), Remove | Show/Hide Chat, Back to Multiview |
| Play/Pause | Mute, or unmute the stream you last heard | Mute / unmute |
| Back | To Browse | To the multiview |

Highlight rules:

- After a remove, it goes to the stream that took that place, or else the last
  one. After full screen or a closed menu, it returns to the same stream.
- A remove or add from the phone doesn't move the highlight unless the
  highlighted stream is the one that went away.
- Back must always do what the table says, even if the system has lost track of
  the highlight. This gets its own test.

### Sound

- At most one stream is audible. It has a speaker badge that's always visible.
- The first stream starts audible; added ones start muted.
- While a stream is full screen, only it can be audible. Entering full screen
  switches the sound to it, and the sound stays there on return.
- If the audible stream is removed, the sound moves to the big stream, or to the
  first one in Same size. If everything is muted, it stays muted, and that same
  stream becomes the one Play/Pause would unmute.
- Clicking an offline or ended stream selects it for sound like any other. It's
  silent until it comes back.

### Full screen

- The stream grows to fill the screen in the same player, so nothing reloads.
- The others keep playing silently, so returning is instant. This costs
  bandwidth, which we accept.
- Phone changes while full screen: layout, Make Big and adds apply behind it
  and show on return. Picking another stream to hear moves full screen to that
  stream. Removing the full-screen stream returns to the multiview.

### Chat on the TV

- Multiview has its own chat setting, off at first, so it never changes the
  setting for single streams.
- When shown, chat is a column on the right. The tiles, or the full-screen
  stream, shrink to fit beside it.
- It shows the audible stream's chat, with the streamer's name in the header.
  If everything is muted, it stays on the last one heard.

### When a stream has trouble

- Offline, ended and failed messages are small versions that fit a tile and
  can't take the highlight. Automatic retries work per tile as they do today.
  An ended tile stays until you remove it.
- **Teleport:** a small countdown shows on that tile, then only that tile
  switches, keeping its place, size and sound.
- If the target is already in the lineup, the teleporting tile goes away. Its
  sound, big and full-screen status move to the target's tile.

### Leaving the app

When the TV app goes to the background, all multiview players stop. On return
they reload live, with the same lineup, layout, sound and full-screen state.

## On the phone and iPad

- The Apple TV tab's now-playing row becomes "Multiview · 3 streams" and opens
  the multiview screen. Stop Playback stays.
- **Remote map:** a small picture of the TV's layout with thumbnails, names and
  a speaker badge. Tap a tile to hear it, or tap the audible one to mute. Its
  menu has Make Big, Full Screen / Back to Multiview, and Remove. Layout and
  TV-chat controls sit beside the map, which can collapse to leave more room
  for chat.
- **Chat switcher:** a row of streamers above the chat, with unread counts. It
  starts on the audible stream. After that only you change it, so switching the
  TV's sound never moves you mid-message.
- Each stream keeps its own draft, reply and unread count. Unread means
  messages newer than the last one you saw; history replayed after a reconnect
  doesn't count.
- **Stream removed:** its draft is dropped, and if you were in its chat, you
  move to the audible stream's.
- **Stream teleported:** you follow it to the new chat. Your draft text is kept
  and the reply is cleared. If you've blocked the new streamer, you move to
  another stream's chat instead, and theirs opens only if you pick it.
- **Phone loses the TV:** chats and drafts stay usable under a "Reconnecting to
  TV" note, and the map is disabled. Drafts are dropped only once the TV
  confirms a stream is gone.
- iPad landscape shows the map and the chat side by side.
- **Add to TV** is on the Live tab's hold menu and the stream page's TV menu,
  next to "Play on TV".
- The "On TV" badge and the phone's chat-only mode apply to every stream in the
  multiview, not only the audible one.

## How it's built

### StreamplaceKit (no UI, unit-tested)

- `MultiviewState`: the lineup and limit, layout, and the big, audible,
  last-heard and full-screen tiles. A pure value type that applies commands and
  enforces the rules above.
- Each tile has an ID that stays the same through a teleport.
- `MultiviewGeometry`: a pure function from size, tile count, layout, "+" and
  chat column to frames. The TV and the phone's map both use it.

### TV app

- `StreamSession`: one streamer's `PlaybackController` and `ChatRoom`, plus the
  title, ended and now-playing handling that's in `PlayerScreen` today.
- `TVAppModel` owns the sessions and is the only place they start, reload or
  stop. Views appearing or disappearing never do.
- One full-screen cover with a fixed identity holds both the single player and
  the multiview. Today's cover is keyed by streamer and rebuilds on a switch.
- A single stream keeps `AVPlayerViewController`. Multiview tiles use
  `AVPlayerLayer`. Moving a playing stream between them is part of the hardware
  test, because Apple doesn't document it as seamless.
- Remote and phone input go through the same `MultiviewState` commands.
- Streams are identified by DID. Handles from links are resolved first, so the
  same stream can't be added twice.

### Phone app

- The app model owns a chat session per tile ID: chat room, draft, reply and
  last-seen message. `ChatPanel` reads from it instead of keeping its own state.
- Everything that compares against the one now-playing streamer (Live tab
  badge, stream page, server choice) checks the whole lineup.

### Phone link

The messages are added without changing the protocol version, so existing
pairings keep working.

- `welcome` gains an optional `features` list. The phone shows multiview
  controls only if the TV lists `multiview`.
- Phone → TV: add a stream, or act on a tile ID: hear, remove, make big, full
  screen. Also mute, leave full screen, set layout, show or hide chat. Commands
  say the result they want and never toggle, so two phones or an out-of-date
  map can't flip something the wrong way. The last command wins.
- The TV requires an authenticated connection, as for existing commands. It
  ignores unknown tile IDs, adds beyond the limit, and adds that aren't a DID.
- TV → phone: `nowPlaying` gains an optional `multiview` snapshot: tiles (ID,
  streamer, title, status, and who it teleported from), any merged tile IDs,
  layout, limit, chat column, and the big, audible and full-screen tiles.
- Its existing fields describe the audible stream, or the last one heard, so
  older phone builds work. They do lose a draft when the TV's sound changes.
- An unrecognised layout or status reads as "unknown", and a malformed
  `multiview` value is dropped, so neither blocks the rest of the message.
- The phone treats the snapshot as untrusted: it caps the tile count and title
  length, drops duplicates and requires DIDs.
- No credentials cross the link, and sign-in still uses the phone's own server
  setting. A new ADR extends ADR 0003's list of what a paired device can do.

## Main risk: four full-size streams

Streamplace offers a single quality per stream, so small tiles can't request a
smaller version. Of 8 live streams sampled, 4 were 1080p and 4 were 720p,
peaking between 1.7 and 10.1 Mbps.

The first build step is therefore a bare test app on real hardware.

- **Living Room TV (4K, 3rd generation):** cleared by Bryan for this test.
- **Guest Room TV (4K, 2nd generation):** only after asking Bryan. It's the
  older model, so four streams aren't promised there until it passes.

**The test:** four 1080p60 streams of 8–10 Mbps from a local server for 10
minutes, then 10 minutes of real streams. Both include switching sound, opening
and leaving full screen, chat shown, and one trip out of the app and back.

**To pass, every tile must have:**

- at most 1 stall;
- dropped frames under 1% of frame rate × playing time;
- no decoding errors, and no memory shutdown or serious heat warning;
- sound switching within half a second;
- no reload when moving between the single player and a tile.

The test first confirms that tvOS reports stalls and dropped frames for these
streams. If it doesn't, we measure from the displayed frames instead. If a model
fails with four, we test three, then two, and set that model's limit. Bryan
hears the numbers before work continues.

## Testing

- **Unit:** every `MultiviewState` rule and every row of the lineup table,
  frames for each layout with one to four tiles, message round trips, messages
  between old and new versions, unknown layouts and malformed snapshots, and
  rejection of unauthenticated commands over real sockets.
- **Simulator:** each layout, full screen and back, highlight and Back rules,
  offline and ended tiles, teleports including into a stream already showing,
  server change, and the phone map and chat switcher on iPhone and iPad,
  including a dropped link. New debug launch arguments start a multiview and
  choose which tile gets a fake teleport.
- **Hardware:** the four-stream test, then a full pass with the Siri Remote and
  iPhone.
- Existing single-stream playing, teleport, chat and remote control get a full
  recheck, because the player's ownership changes.

## Not included

- Hearing more than one stream at once, and per-stream volume.
- Lining the streams up in time with each other.
- Multiview video on the phone or iPad itself.
- Keeping the lineup after the app quits, and dragging tiles to reorder.
- Siri and Control Center playback controls for a multiview.
