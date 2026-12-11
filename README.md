# Streamplace for Apple TV + second-screen companion

A native tvOS app for [Streamplace](https://stream.place) live streams, plus an
iOS/iPadOS companion app that pairs with the TV over the local network and
handles chat: it reads along with what the TV is playing, sends messages as
your atproto account, and works as a remote.

```
┌──────────── Apple TV ────────────┐        ┌────────── iPhone / iPad ──────────┐
│ Browse live streams (grid)       │ Bonjour│ Find + pair with the TV (6 digits)│
│ AVPlayer HLS + Siri Remote       │◀──────▶│ Chat follows what the TV plays    │
│ Read-only chat overlay           │  TCP   │ Send / reply / delete (OAuth)     │
│ Pairing screen, settings         │        │ Play on TV · overlay · stop       │
└──────────────┬───────────────────┘        └──────────────┬────────────────────┘
               │  XRPC · HLS · chat WebSocket              │ XRPC · WebSocket · OAuth (DPoP)
               └──────────────▶  Streamplace node  ◀───────┘
                          (stream.place, or infra/node.sh)
```

## Layout

| Path | What |
|---|---|
| `Packages/StreamplaceKit` | Shared Swift package: node API client, chat models/reducer/socket, composer (facets), OAuth (PAR + PKCE + DPoP via the node), authenticated client, companion protocol (server + client). Unit tested. |
| `Apps/TV` | tvOS app (SwiftUI): browse grid, player with chat overlay, pairing, settings. |
| `Apps/Companion` | iOS/iPadOS viewer & companion (SwiftUI): live streams (WebRTC WHEP + HLS/PiP fallback), VODs, search, follows, chat & moderation, OAuth sign-in, TV pairing and remote. |
| `Apps/Shared` | Brand, logo, chat row, playback controller, and node settings used by both apps. |
| `Config/` | `Base.xcconfig` and `Local.xcconfig.example` for signing & bundle ID prefix. |
| `project.yml` | xcodegen spec. The `.xcodeproj` is generated and not committed. |
| `infra/` | Local Streamplace node in Docker, RTMP test-stream pusher, and self-hosted macOS CI runners. |
| `scripts/` | `sim.sh` (build and run in simulators or on devices), `make-icons.py` (icon assets), `install-hooks.sh`. |
| `docs/DEVELOPMENT.md` | Full guide to local setup, building, testing, local node workflows, and TestFlight/App Store deployment. |
| `docs/UPSTREAMING.md` | Notes for merging into `streamplace/streamplace`: account-specific settings, Apple-account setup, open questions. |
| `docs/decisions/` | ADRs — [0002](docs/decisions/0002-native-swiftui-over-react-native-tvos.md) why native, [0003](docs/decisions/0003-companion-protocol.md) companion protocol and threat model, [0004](docs/decisions/0004-webrtc-playback-on-ios.md) WebRTC playback on iOS. |

## Requirements

Xcode (tvOS/iOS 18+ deployment, Swift 6; CI uses Xcode 27.2 / 26.6), [xcodegen](https://github.com/yonaskolb/XcodeGen),
and Docker for the local node. `rsvg-convert` only to regenerate icons.

See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for complete setup, development, signing, and TestFlight/App Store release instructions.

## Run it

```sh
./scripts/install-hooks.sh           # once per clone (from primary checkout)
xcodegen generate                    # creates Streamplace.xcodeproj
scripts/sim.sh                       # build + launch TV and phone simulators against stream.place
```

Then on the TV press **Pair**, and type the code into the phone (or
`scripts/sim.sh phone --no-build --pair 123456`). Pick a stream on either
device; the phone's chat follows the TV.

`scripts/sim.sh --help` lists the options: `tv|phone|both`, `--local`,
`--node URL`, `--play DID|HANDLE`, `--play-test`, `--pair CODE`,
`--show-pairing`, `--no-build`. Device names come from `TV_SIM` and
`PHONE_SIM`.

### Real hardware

Signing comes from `Config/Base.xcconfig`, which includes the gitignored
`Config/Local.xcconfig`. Put your Team ID there, plus a bundle ID prefix your
team owns if not `place.stream` (copy `Config/Local.xcconfig.example`). Then
pair the devices in Xcode → Devices and
Simulators, then:

```sh
scripts/sim.sh --device                 # build, sign, install, launch on the paired Apple TV + iPhone
scripts/sim.sh tv --device --dry-run    # show the commands without running them
```

Provisioning uses the App Store Connect API key from 1Password
(`SP_ASC_OP_ITEM`, default `op://apikeys/ASC-key`). The `.p8` is written to a
private temp directory and deleted on exit. Without `op`, it falls back to
the Apple ID signed in to Xcode. The first run on a new device also registers
it in the developer account (`-allowProvisioningDeviceRegistration`; this
uses one of the account's yearly device slots). Choose devices with `TV_DEVICE` /
`PHONE_DEVICE`. Both apps ask for local-network permission the first time
they pair.

### Deploying (TestFlight / App Store)

There is no automated release upload workflow yet; archive and upload `StreamplaceTV` and `StreamplaceCompanion` via Xcode (**Product → Archive**) or `xcodebuild archive` / `-exportArchive`. See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md#8-deploying-releases-testflight--app-store) for the pre-release checklist, version bumping, entitlements, and CLI steps.

## Test

```sh
cd Packages/StreamplaceKit && swift test          # 64 offline tests (plus 1 live test gated by SP_LIVE_TESTS=1)
SP_LIVE_TESTS=1 swift test --filter liveParAgainstStreamPlace   # hits stream.place (PAR request only)
```

## Local Streamplace node

You don't need your own node to use the apps: they default to
`https://stream.place`. A local node is for testing without real streams or
for changing the server.

```sh
infra/node.sh up            # ghcr.io/streamplace/streamplace on 127.0.0.1:38080 (+ RTMP :1935)
infra/node.sh status        # health, the built-in test stream's DID, any pushed streams
infra/push-stream.sh        # push a test pattern over RTMP (or: infra/push-stream.sh video.mp4)
scripts/sim.sh tv --play-test   # TV plays the node's built-in test stream
infra/node.sh down          # data stays in infra/data; `reset` deletes it
```

What the local node does:

- `SP_TEST_STREAM` publishes a built-in test stream at boot, and
  `SP_WIDE_OPEN` lets any RTMP key ingest.
- Local test streams are `did:key` streamers with no `place.stream.livestream`
  record. They play, and their chat socket connects, but they **don't appear
  in the browse grid**. Open them with `--play <did>` / `--play-test`.
- `SP_NO_FIREHOSE` is on by default, so the node is offline from the atproto
  network. To mirror real streams: `SP_NO_FIREHOSE=false SP_SYNDICATE='*' infra/node.sh up`.
- OAuth over plain HTTP is enabled only on loopback (`SP_DEV_PUBLIC_OAUTH`),
  and it returns to the companion's bundle id (`SP_APP_BUNDLE_ID`). Sign-in on
  the local node is wired up but hasn't been tested end to end.
- To use a real Apple TV or iPhone, start the node with
  `SP_BIND=0.0.0.0 infra/node.sh up` and set the node in each app's Settings to
  `http://<mac-ip>:38080`. Sign-in is then unavailable on that node; keep the
  phone's sign-in node on stream.place.
- If the host `ffmpeg` is broken or missing, `push-stream.sh` runs ffmpeg in
  Docker instead.

For a full local atproto stack (PDS + PLC + test account), upstream has
`streamplace e2e` / `hack/e2e-local.sh` in the
[`Work-Right/streamplace`](https://github.com/Work-Right/streamplace) fork.

## How it talks to Streamplace

- **Live list:** `place.stream.live.getLiveUsers`. Profiles and avatars come
  from `public.api.bsky.app` (`app.bsky.actor.getProfiles`).
- **Playback:** `place.stream.playback.getLivePlaylist?streamer=` (CMAF HLS),
  played by AVPlayer.
- **Chat:** `wss://<node>/api/websocket/<did>`. The connection opens with a
  burst (profile, livestream, viewer count, the last 100 messages, the pinned
  message), then streams live events. `ChatState` is a pure reducer over
  these events.
- **Sending:** OAuth through the node's oatproxy (PAR + PKCE S256 + DPoP ES256)
  in `ASWebAuthenticationSession`, then `com.atproto.repo.createRecord` with
  `place.stream.chat.message`. The session lives in the Keychain on the phone
  only.
- **Safety:**
  - Facet byte ranges are bounds- and boundary-checked before rendering.
  - Links are tappable only for http(s), and only when the visible text names
    the same host.

## Debug launch arguments (DEBUG builds)

| App | Argument | Effect |
|---|---|---|
| TV | `-SPAutoplay <did-or-handle>` | Start playing immediately |
| TV | `-SPShowPairing YES` | Open the pairing screen |
| both | `-place.stream.nodeURL <url>` | Override the node (what `--local` does) |
| phone | `-SPOpenChat <did-or-handle>` | Open a chat directly |
| phone | `-SPPairCode <code>` | Pair with the first TV discovered |
| phone | `-SPPlayOnTV <did>` | Once connected, ask the TV to play it |
