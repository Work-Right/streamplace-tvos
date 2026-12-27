# Streamplace protocol notes for the native viewer

What the upstream React Native app (`~/Code/streamplace`, `js/app` +
`js/components`) calls, collected 2026-12-10 so the Swift apps can match it.
Paths are relative to the upstream repo. Verify against the lexicons in
`lexicons/` when something looks off.

## Auth model

- Anonymous reads go to the node (`{node}`) or, for Bluesky profiles, to
  `https://public.api.bsky.app`.
- Signed-in calls go **to the node** with the DPoP-bound oatproxy token; the
  node forwards `com.atproto.repo.*` writes to the user's PDS.

## Playback

**WebRTC (WHEP), the upstream default**

- `POST {node}/xrpc/place.stream.playback.whep?streamer=<did|handle>&rendition=source`
- Body: SDP offer. Response: 200, SDP answer (`application/octet-stream`).
  No Location/PATCH/DELETE; tear down by closing the peer connection.
- ICE is not trickled. Gather (≤1 s) and send the complete offer. The server
  uses STUN `stun.l.google.com:19302`, no TURN.
- Transceivers: 1 video recvonly, 1–3 audio recvonly (the first is the mix).
  H.264 (PT 102) and Opus (PT 111, `stereo=1`). Strip AV1 from the offer.
- No auth for public streams. Retry every 5 s on failure.
- Legacy: `POST {node}/api/playback/{user}/webrtc?rendition=source` (201).
- Optional server routing: `place.stream.config.getEnv` → `playbackWorkerUrl`
  → `GET {worker}/xrpc/place.stream.playback.getPlaybackServer?stream=<did>`
  → `{servers:[url]}`.

**HLS**

- Live: `{node}/xrpc/place.stream.playback.getLivePlaylist?streamer=…[&rendition=…]`
  (302 adds `sid`).
- **HLS is forced when the latest `place.stream.segment` (WebSocket) has any
  `video[].bframes == true`**, because WebRTC can't carry B-frames.
- Thumbnail: `{node}/api/playback/{did}/stream.jpg`.

## Discovery

- Home: `place.stream.live.getLiveUsers?limit=50`, polled every 3 s upstream.
- Search: actors only, by handle prefix:
  `place.stream.live.searchActorsTypeahead?q=<text>&limit=20` → `{actors:[{did,handle}]}`.
  Get avatars from bsky `app.bsky.actor.getProfiles`.
- Offline streamer page: `place.stream.live.getRecommendations?userDID=<streamer>`
  → `{recommendations:[{did, source}]}`.
- Latest livestream for a user: `GET {node}/api/livestream/{did}` (404 if none).

## Follows

- State (public): `place.stream.graph.getFollowingUser?userDID=<me>&subjectDID=<streamer>`
  → `{follow?:{uri,cid}}`.
- Follow: `createRecord app.bsky.graph.follow {subject, createdAt}`.
- Unfollow: `deleteRecord app.bsky.graph.follow <rkey of follow.uri>`.

## VOD

- List: `place.stream.media.getVideoList?[repo=<did>]&limit=24&cursor=`
  → `{videos:[videoView], cursor?}`. `videoView` = `{uri, cid, author, record,
  likeCount?, viewCounts?}`. `record` (`place.stream.video`) has `title`,
  `durationMs`, `createdAt`, `thumb`, `description`, …
- Playback: `{node}/xrpc/place.stream.playback.getVideoPlaylist?uri=<at-uri>&ext=hls.m3u8`.
- Likes: `place.stream.getLikes?subject=<uri>`; like with `createRecord place.stream.like {subject, createdAt}`.
- Comments: `place.stream.vod.getComments`; write with `place.stream.vod.comment`.

## Chat (WebSocket `{node}/api/websocket/{did}`)

- Messages are `place.stream.chat.defs#messageView` with `badges[]` (≤3,
  `place.stream.badge.defs#badgeView {badgeType, name?, imageUrl?}`) and
  `chatProfile.color {red, green, blue}`. `deleted: true` removes a message.
- Built-in badge types: `#mod`, `#streamer`, `#vip`, `#bot`. Others use `imageUrl`.
- Name colour: record `place.stream.chat.profile/self` `{color:{red,green,blue}}`.
  Upstream picks a random colour on first login.
- Emoji are plain Unicode; there are no custom emoji.
- Danmu is a local-only overlay of chat scrolling across the video (off by default).
- Viewer count: `place.stream.livestream#viewerCount {count, presence?, total?}` every 3 s.

## Moderation (signed in)

- Any viewer can:
  - delete their own message
  - report: `com.atproto.moderation.createReport {reasonType, reason?, subject: strongRef}`
  - block: `createRecord app.bsky.graph.block {subject, createdAt}`
- Streamers write records directly. Delegated mods call node procedures:
  `place.stream.moderation.createBlock|deleteBlock|createGate|deleteGate|createPin|deletePin`
  (body `{streamer, …}`). Permissions are in the streamer's
  `place.stream.moderation.permission` records (`ban`, `hide`, `message.pin`,
  `livestream.manage`).
- There are no timeouts or temporary bans.
