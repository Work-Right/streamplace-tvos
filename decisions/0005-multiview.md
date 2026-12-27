# 0005 — Multiview: one lineup on the TV, controlled over the companion link

**Status:** Accepted

**Date:** 2026-12-19

Extends [0003](0003-companion-protocol.md).

## Context

Viewers want to watch up to four streams at once on the TV, choose which one
they hear, make one bigger or full screen, and do the rest from the phone,
including switching between the streams' chats. Full behaviour is in the
[design](../superpowers/specs/2026-12-19-multiview-design.md).

Three things constrain it. Streamplace serves one quality per stream, so a
small tile costs as much to decode as a big one. `AVPlayerViewController` is
built for one video, not four. And phones and TVs update at different times, so
either end of the companion link may be older than the other.

## Decision

- **The TV owns the state.** `MultiviewState` (in StreamplaceKit) is a plain
  value holding the tiles, layout, sound and full screen, with every rule as a
  tested method. The remote and the phone both go through
  `TVAppModel.apply(_:)`. The phone sends commands and draws whatever snapshot
  comes back; it never predicts.
- **Players belong to the app model, not to views.** A `StreamSession` holds a
  stream's player and chat. Moving between a tile, full screen and the normal
  player reuses it, so nothing reloads.
- **Tiles are plain `AVPlayerLayer`s.** The system player is used only for a
  stream on its own.
- **Tiles have their own IDs.** A teleport changes a tile's streamer, so
  commands name the tile, not the streamer.
- **The protocol version stays 2.** Commands travel in a new `multiview`
  message, and the state in an optional `multiview` field of `nowPlaying`. The
  TV says it understands them with `multiview` in `welcome.features`; a phone
  hides its controls without it. An older phone still sees one stream, the one
  being heard. Unknown layouts and malformed snapshots are dropped without
  closing the link.
- **The phone keeps a chat connection per tile**, so switching is instant and
  unread counts work. They survive a dropped link to the TV.
- **Tile limits are per TV model** (`TVModel.tileLimit`), set from measurements
  with the `-SPMultiviewBench` debug screen.

## Consequences

- A paired phone can do more than 0003 lists: also add, remove and arrange
  streams, and change which is heard. It still can't reach credentials, and
  these commands are ignored before the link is authenticated.
- The phone holds up to four chat sockets while the TV shows a multiview.
- Four streams use up to four times the bandwidth.
- The lineup lives in memory and is lost when the TV app quits.

## Measurements

Four streams, about 10 minutes each, on 2026-12-19:

| Apple TV | Streams | Stalls per stream | Dropped frames | Heat |
|---|---|---|---|---|
| 4K (3rd gen) | 4 live from stream.place | 0 | 0 | nominal |
| 4K (2nd gen) | 4 live from stream.place | 0 | 0 | nominal |
| 4K (3rd gen) | 4 × 1080p60 at 12 Mbps, from a Mac | 0–2 | 0 | nominal |
| both at once | 4 × 1080p60 at 12 Mbps each, from a Mac on Wi-Fi | 2–4 | 0 | nominal |

The limit of 1 stall was met with live streams but not from the Mac. In the last
run every tile on both TVs stalled within seconds of each other, with "No
response for media file in 2s", so the delay was in delivery and not in the
TVs. The live streams were three 1080p and one 720p, at 30 to 60 fps; four real
1080p60 streams at once haven't been measured. Apple TV HD and the first 4K
haven't been measured at all and are limited to two.
