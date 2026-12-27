# Build, Development, and Deployment Guide

This guide covers setting up a local development environment, building and running the tvOS and iOS/iPadOS apps in simulators and on physical Apple hardware, and running a local Streamplace node.

For upstreaming considerations and Streamplace Apple-account setup notes, see [UPSTREAMING.md](UPSTREAMING.md).

---

## 1. Repository Layout

| Path | Purpose |
|---|---|
| `Packages/StreamplaceKit` | Dependency-free Swift 6 package: XRPC/HLS/WHEP API client, chat models/reducer/WebSocket, facet composer, atproto OAuth (PAR + PKCE + DPoP), Keychain session store, and Bonjour/TCP+HMAC companion protocol. |
| `Apps/TV` | `OxbowTV` (tvOS SwiftUI): live browse grid, HLS `AVPlayer`, read-only chat overlay, pairing screen, settings. |
| `Apps/Companion` | `OxbowRemote` (iOS/iPadOS SwiftUI): live stream viewer (WebRTC WHEP low-latency playback + HLS fallback, PiP in both), VODs, search, follows, chat + moderation, atproto OAuth sign-in, Apple TV pairing and remote. |
| `Apps/Shared` | Shared SwiftUI views and helpers (`Brand.swift`, `ChatMessageRow.swift`, `Playback.swift`, `NodeSettings`). |
| `project.yml` | XcodeGen specification used to generate `Oxbow.xcodeproj` (the `.xcodeproj` is generated, not committed). |
| `Config/` | `Base.xcconfig` (shared settings + default `SP_BUNDLE_PREFIX`) and `Local.xcconfig.example` (per-developer Team ID / bundle prefix template). |
| `scripts/` | `sim.sh`, `bundle-ids.sh`, `make-icons.py`, `install-hooks.sh`, `restore-dbs.sh`, `link-shared-dbs.sh`. |
| `infra/` | Local Docker Streamplace node (`node.sh`), RTMP test-stream pusher (`push-stream.sh`), and self-hosted macOS CI runner setup (`gha-macos-runners/`). |
| `docs/` | Architecture Decision Records (`docs/decisions/`), `upstream-protocol.md`, `UPSTREAMING.md`, and this guide. |

---

## 2. Prerequisites

### Required

- **macOS with Xcode**: Both apps target **iOS 18.0** / **tvOS 18.0** in **Swift 6.0** (`SWIFT_STRICT_CONCURRENCY: complete`). CI builds on Xcode 27.2 (self-hosted runners) and Xcode 26.6 (GitHub-hosted `macos-26`).
  - Make sure both **iOS** and **tvOS** platform support & simulator runtimes are installed in **Xcode → Settings → Components**.
- **XcodeGen**:
  ```sh
  brew install xcodegen
  ```

### Optional (depending on workflow)

- **Docker** (OrbStack or Docker Desktop): Required for `infra/node.sh` (local Streamplace node) and as a fallback for `infra/push-stream.sh`.
- **ffmpeg** (`brew install ffmpeg`): Used by `infra/push-stream.sh` to push RTMP test streams (falls back to Docker if missing).
- **librsvg** (`brew install librsvg`): Provides `rsvg-convert`, required only if regenerating app icons with `scripts/make-icons.py`.
- **1Password CLI (`op`)**: Used by `scripts/sim.sh --device` if you provision hardware via an App Store Connect API key stored in 1Password.
- **awscli** + **sqlite3**: Used by the pre-commit hook if you configure S3/R2 backups for the `.deciduous/` database in `.env`.

---

## 3. First-Time Setup

### 3.1 Install git hooks and local ignores

Run the hook installer once from the primary checkout (linked worktrees inherit the primary checkout's hooks and `.git/info/exclude`):

```sh
./scripts/install-hooks.sh
```

> [!NOTE]
> Re-run `./scripts/install-hooks.sh` whenever a pull changes it: git doesn't update installed hooks. A commit refused because `docs/graph-data.json` is ignored means the clone still has the old hook.
>
> The repository's `.gitignore` is template-managed. Put machine- or project-specific ignore patterns in a local `.gitignore.local` file (gitignored itself, and symlinked into `.git/info/exclude` by `scripts/install-hooks.sh`). Recommended entries for `.gitignore.local`:
>
> ```gitignore
> build/
> DerivedData/
> *.xcodeproj/
> *.xcuserstate
> .swiftpm/
> .build/
> Config/Local.xcconfig
> infra/data/
> infra/media/*.mp4
> ```
>
> Never commit `Oxbow.xcodeproj`, `Config/Local.xcconfig`, `build/`, or `infra/data/`.

### 3.2 Configure signing (`Config/Local.xcconfig`)

Simulator builds and `swift test` do **not** require an Apple Developer account. For real-hardware builds, copy the example config:

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Edit `Config/Local.xcconfig`:

```xcconfig
DEVELOPMENT_TEAM = XXXXXXXXXX
// Optional: override if your team does not own com.workright.oxbow
// SP_BUNDLE_PREFIX = com.example.oxbow
```

To find your 10-character Team ID from an installed signing certificate:

```sh
security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
```

How bundle IDs and OAuth schemes derive from `SP_BUNDLE_PREFIX` (defined in `Config/Base.xcconfig` and read by `scripts/bundle-ids.sh`):

- tvOS bundle ID: `$(SP_BUNDLE_PREFIX).tv` (default `com.workright.oxbow.tv`)
- iOS/iPadOS bundle ID: `$(SP_BUNDLE_PREFIX).companion` (default `com.workright.oxbow.companion`)
- The companion app's bundle ID is also registered as a URL scheme in `Apps/Companion/Info.plist` for loopback dev OAuth (`http://127.0.0.1:38080/app-return/<companion bundle id>`).

### 3.3 Generate the Xcode project

```sh
xcodegen generate
```

The first build or project open also fetches `https://github.com/stasel/WebRTC` (`158.0.0`) via Swift Package Manager for `OxbowRemote`. `OxbowTV` and `StreamplaceKit` do not depend on WebRTC (see [ADR 0004](decisions/0004-webrtc-playback-on-ios.md)).

---

## 4. Building and Running in Simulators

### 4.1 Quick start with `scripts/sim.sh`

`scripts/sim.sh` regenerates `Oxbow.xcodeproj`, builds the selected scheme(s) into `build/dd`, installs them on booted simulators, and launches them:

```sh
scripts/sim.sh
```

By default, both apps talk to `https://stream.place`. Once launched, open **Pair iPhone or iPad** on the TV simulator and enter the 6-digit code in the **Apple TV** tab on the iPhone simulator (or automate pairing with `--show-pairing` / `--pair`).

#### Useful `scripts/sim.sh` invocations

```sh
# Run only one simulator
scripts/sim.sh tv
scripts/sim.sh phone

# Point apps at your local Docker node (http://127.0.0.1:38080)
scripts/sim.sh --local

# Point apps at a custom Streamplace node
scripts/sim.sh --node https://my-node.example.com

# Auto-play a specific streamer on the TV simulator
scripts/sim.sh tv --play alice.bsky.social

# Start local node first (infra/node.sh up), then auto-play its test stream
scripts/sim.sh tv --play-test

# Open pairing on the TV, then launch phone and auto-pair without rebuilding
scripts/sim.sh tv --show-pairing
scripts/sim.sh phone --no-build --pair 123456

# Print xcodebuild / simctl commands without executing them
scripts/sim.sh both --dry-run
```

#### Selecting specific simulators

Default simulator names are `Apple TV 4K (4th generation)` (`TV_SIM`) and `iPhone 17` (`PHONE_SIM`). Override them if your Xcode installation has different simulator names or OS runtimes:

```sh
xcrun simctl list devices available
TV_SIM="Apple TV 4K (3rd generation)" PHONE_SIM="iPhone 16 Pro" scripts/sim.sh
```

### 4.2 Working in Xcode IDE

1. Run `xcodegen generate`.
2. Open `Oxbow.xcodeproj`.
3. Choose either the **OxbowTV** scheme (with a tvOS simulator) or **OxbowRemote** scheme (with an iOS/iPadOS simulator) and press **Run** (`Cmd+R`).
4. Re-run `xcodegen generate` whenever you edit `project.yml` or add/remove/rename source or asset files.

### 4.3 `DEBUG` Launch Arguments

Both apps read `UserDefaults` overrides in `DEBUG` builds (pass them via `scripts/sim.sh` flags or **Xcode → Product → Scheme → Edit Scheme → Run → Arguments Passed On Launch**):

| App | Argument | Effect |
|---|---|---|
| TV | `-SPMultiview <did,did,…>` | Open a multiview. Optional: `-SPMultiviewLayout grid\|stripBelow\|stripAbove`, `-SPMultiviewFull <n>`, `-SPMultiviewChat YES` (tiles count from 1) |
| TV | `-SPFakeTeleportTile <n>` | With `-SPMultiview` and `-SPFakeTeleport`: which tile gets the pretend teleport |
| TV | `-SPMultiviewBench <did,did,…>` | Stress test: play these at once and print frame rate, stalls and dropped frames |
| TV | `-SPAutoplay <did-or-handle>` | Start playing the streamer immediately on launch |
| TV | `-SPVideoURL <m3u8>` | Play this in place of the `-SPAutoplay` stream, e.g. a sample with subtitles. It applies every time that stream is opened until the app quits |
| TV | `-SPShowPairing YES` | Open the pairing sheet on launch |
| Both | `-place.stream.nodeURL <url>` | Override the Streamplace server URL |
| Companion | `-SPOpenChat <did-or-handle>` | Open a stream's page/chat directly |
| Companion | `-SPTab tv\|account\|search` | Start on a specific tab |
| Companion | `-SPPairCode <code>` | Pair with the first TV discovered on Bonjour |
| Companion | `-SPPairTV <name>` | With `-SPPairCode`: only pair with the TV of this name. Use it when real TVs are on the network |
| Companion | `-SPFakeChat <results>` | Pretend to be signed in, to try the chat box. Nothing is ever posted. Each send takes 2 seconds and goes as listed, e.g. `fail,ok`; after that they all work |
| Companion | `-SPOpenTVChat YES` | With `-SPTab tv`: open the page for what the TV is playing |
| Companion | `-SPPlayOnTV <did>` | Once connected, ask the TV to play that streamer |
| Both | `-SPFakeTeleport <did>` | Pretend the first stream opened starts a 20-second teleport to that DID (with `-SPAutoplay` / `-SPOpenChat`); exercises the countdown banner and channel switch without a streamer account. `-SPFakeTeleportSeconds <n>` changes the wait |

---

## 5. Building and Running on Real Hardware

### 5.1 Device prerequisites

1. Set `DEVELOPMENT_TEAM` (and `SP_BUNDLE_PREFIX` if needed) in `Config/Local.xcconfig`.
2. Connect and pair your Apple TV and/or iPhone/iPad in **Xcode → Window → Devices and Simulators**.
3. On iOS/iPadOS 16+, enable **Settings → Privacy & Security → Developer Mode**.

### 5.2 Install and launch via `scripts/sim.sh --device`

```sh
scripts/sim.sh --device                  # build, sign, install, and launch on paired TV + iPhone
scripts/sim.sh tv --device --dry-run     # inspect commands without running
```

Target specific devices when multiple are paired:

```sh
xcrun devicectl list devices
TV_DEVICE="Living Room Apple TV" PHONE_DEVICE="Bryan's iPhone" scripts/sim.sh --device
```

### 5.3 Provisioning behavior

- `scripts/sim.sh --device` passes `-allowProvisioningUpdates -allowProvisioningDeviceRegistration` to `xcodebuild`. The first run on a new device registers its UDID in your Apple Developer account (consuming one of the account's yearly device slots).
- If `op` (1Password CLI) is installed and can read `SP_ASC_OP_ITEM` (default `op://apikeys/ASC-key` with fields `key ID`, `Issuer ID`, and `AuthKey_<key ID>.p8`), the script writes the `.p8` to a private temporary directory, authenticates `xcodebuild` with it, and deletes it on exit.
- Otherwise, `xcodebuild` uses the Apple ID signed in to **Xcode → Settings → Accounts**.

### 5.4 Hardware notes and differences from Simulator

- **Local Network permission**: Both apps advertise/browse `_spcompanion._tcp` over Bonjour and declare `NSLocalNetworkUsageDescription`. Accept the local network permission prompt on first pairing.
- **Using a local node (`--local`) on real devices**:
  - Start the node bound to all interfaces so devices on your LAN can reach it:
    ```sh
    SP_BIND=0.0.0.0 infra/node.sh up
    ```
  - ⚠️ This exposes the node's HTTP API (`:38080`) and RTMP ingest (`:1935`) to every host on the network, over plain HTTP and with the dev node's open defaults. Only do it on a trusted network, and run `infra/node.sh down` when you're done.
  - Run `scripts/sim.sh --device --local` (automatically substitutes your Mac's LAN IP from `en0`/`en1`) or enter `http://<mac-ip>:38080` in each app's Settings.
  - Plain-HTTP OAuth (`SP_DEV_PUBLIC_OAUTH`) is only enabled on `127.0.0.1`. On real hardware pointing at a LAN IP, keep the companion's sign-in server (in the **Account** tab) set to `https://stream.place` (or another HTTPS node).
- **WebRTC audio on iPhone/iPad**: `Apps/Companion/PlayoutOnlyAudioDevice.swift` provides a receive-only `RemoteIO` audio device so WebRTC playback never activates the microphone (iOS kills physical-device builds that touch the mic without `NSMicrophoneUsageDescription`, whereas the simulator does not enforce this).
- **Apple TV device name**: On tvOS 16+, `UIDevice.current.name` returns `"Apple TV"` unless the app has Apple's restricted **User-Assigned Device Name** entitlement. Until that entitlement is granted on the TV App ID, set a friendly name (e.g. `Living Room`) in **TV Settings → TV Name**.

---

## 6. Development Workflow & Testing

### 6.1 Running `StreamplaceKit` unit tests

`StreamplaceKit` runs natively on macOS without launching a simulator:

```sh
cd Packages/StreamplaceKit && swift test
```

This runs the offline tests (multiview rules, layout and messages, chat burst/reducer, facet and URL safety, OAuth/DPoP against a mocked node, WHEP SDP handling, social/VOD/moderation models, and companion pairing over real loopback sockets).

To also run the opt-in live test (`liveParAgainstStreamPlace`, which sends a PAR request to `https://stream.place`):

```sh
cd Packages/StreamplaceKit && SP_LIVE_TESTS=1 swift test --filter liveParAgainstStreamPlace
```

#### UI tests

`MultiviewRemoteTests` drives the TV app with a simulated Siri Remote and needs no network. `MultiviewLiveTests` builds a multiview from Browse with whatever is live on stream.place, and skips if too little is:

```sh
xcodebuild -project Oxbow.xcodeproj -scheme OxbowTV \
  -destination 'platform=tvOS Simulator,id=<udid>' -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO test
```

`MultiviewFromPhoneTests` controls a TV from the phone app, and skips without one. First pair the two simulators, then start the TV with four live streams (`-SPMultiview <did,did,did,did>`), then run the same command with `-scheme OxbowRemote` and an iOS simulator. CI compiles the apps but doesn't run the UI tests.

`ChatComposerTests` (same scheme, iOS simulator) covers sending a message: it leaves the box at once, posts once, and comes back if it fails. It uses `-SPFakeChat`, so it needs no TV, account or network.

#### Measuring multiview on an Apple TV

```sh
xcrun devicectl device process launch --device <udid> --terminate-existing --console \
  <tv-bundle-id> -- -SPMultiviewBench <did,did,did,did>
```

It prints `BENCH` lines every 10 seconds. To pass, each stream needs at most 1 stall and under 1% dropped frames over 10 minutes, with no decoding errors or serious heat. When the streams come from your Mac, keep the Mac idle: a busy encoder looks like a stall on the TV. Set the model's limit in `TVModel.tileLimit`.

#### Checking Picture in Picture on an Apple TV

The simulator doesn't support it. No live stream may have captions, so use Apple's sample:

```sh
xcrun devicectl device process launch --device <udid> --terminate-existing --console \
  <tv-bundle-id> -- -SPAutoplay <did> -SPFakeTeleport <did> -SPFakeTeleportSeconds 75 \
  -SPVideoURL https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8
```

Start PiP, play a show in another app, and check:

- captions turn on and are readable from the sofa;
- the window follows the teleport;
- a paired phone can switch the stream, and warns before Stop;
- the window's full-screen button brings the same stream back without reloading;
- the show never pauses, including when the window switches or closes.

### 6.2 Building from the CLI without launching

You can reproduce the exact CI build locally:

```sh
xcodegen generate --quiet
xcodebuild -project Oxbow.xcodeproj -scheme OxbowTV \
  -destination 'generic/platform=tvOS Simulator' \
  -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Oxbow.xcodeproj -scheme OxbowRemote \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO build
```

### 6.3 Regenerating icons & accent colors

App icons (tvOS layered `.imagestack` + Top Shelf assets, iOS `1024x1024` `AppIcon`, and `AccentColor`) are generated from the Oxbow mark in `scripts/make-icons.py`. The iOS icon also gets dark and tinted versions. The mark and palette are repeated in `Apps/Shared/Brand.swift` (`OxbowMark`, `Brand`), so change both together:

```sh
python3 -I scripts/make-icons.py
```

Requires `rsvg-convert` (`brew install librsvg`).

### 6.4 Branch & PR conventions

- Direct commits, merges, and pushes to `main` are blocked by local git hooks (`scripts/install-hooks.sh`) and GitHub branch protection. Always work on a branch (`feat/...`, `fix/...`, `docs/...`) and open a pull request.
- Use Conventional Commits (`feat:`, `fix:`, `docs:`, `refactor:`, `test:`, `chore:`).
- Stage files explicitly by name (`git add path/to/file`) rather than `git add -A` or `git add .`.
- Keep `Packages/StreamplaceKit` dependency-free and clean under Swift 6 strict concurrency (`SWIFT_STRICT_CONCURRENCY: complete`).
- Before modifying companion pairing/auth or WebRTC playback, read [ADR 0003](decisions/0003-companion-protocol.md) and [ADR 0004](decisions/0004-webrtc-playback-on-ios.md). For multiview, read [ADR 0005](decisions/0005-multiview.md), and for Picture in Picture on Apple TV, [ADR 0006](decisions/0006-tvos-picture-in-picture.md).

---

## 7. Local Streamplace Node & Test Streams (`infra/`)

You do not need a local node for normal development — both apps default to `https://stream.place`. Use `infra/node.sh` when testing offline, without real live streams, or against server changes.

```sh
infra/node.sh up        # starts ghcr.io/streamplace/streamplace on 127.0.0.1:38080 (+ RTMP :1935)
infra/node.sh status    # checks /xrpc/_health, prints test stream DID and any pushed streams
infra/node.sh logs      # follows container logs
infra/node.sh down      # stops & removes container (keeps infra/data)
infra/node.sh reset     # stops & deletes infra/data
```

### Pushing an RTMP test stream

```sh
infra/push-stream.sh                    # synthetic 720p30 test pattern + 440 Hz tone
infra/push-stream.sh path/to/video.mp4  # loops a local video file (re-encoded to H.264 + AAC)
SP_STREAM_NAME=two infra/push-stream.sh # a second stream, with its own key and DID
```

- Uses host `ffmpeg` when available, or falls back to `lscr.io/linuxserver/ffmpeg:latest` in Docker (force either with `FFMPEG_DOCKER=1` or `FFMPEG_DOCKER=0`).
- Generates and persists a secp256k1 private key in `infra/data/stream.key` so the pushed `did:key` remains stable across runs.

### Node environment overrides

| Variable | Default | Purpose |
|---|---|---|
| `SP_IMAGE` | `ghcr.io/streamplace/streamplace:latest` | Docker image tag |
| `SP_BIND` | `127.0.0.1` | Host interface (`0.0.0.0` exposes HTTP `:38080` & RTMP `:1935` to LAN devices) |
| `SP_NO_FIREHOSE` | `true` | Keep node offline from the atproto firehose |
| `SP_SYNDICATE` | unset | Mirror DIDs (e.g. `'*'` with `SP_NO_FIREHOSE=false` to mirror public streams) |

### Important local-node caveats

- Built-in and RTMP-pushed test streams are `did:key` streamers without `place.stream.livestream` records: they **will not appear in the browse grid**. Open them directly with `scripts/sim.sh tv --play-test` or `--play <did>`.
- Loopback OAuth (`SP_DEV_PUBLIC_OAUTH=true`, `SP_APP_BUNDLE_ID=$COMPANION_BUNDLE_ID`) is enabled only when `SP_BIND=127.0.0.1`.

---

## 8. CI & Automation

| Workflow | Trigger | What it does |
|---|---|---|
| `.github/workflows/build.yml` | PRs (non-draft) and pushes to `main` touching `Apps/**`, `Packages/**`, `Config/**`, `project.yml`, or `build.yml` | Runs `swift test` in `Packages/StreamplaceKit`, runs `xcodegen generate --quiet`, and compiles both `OxbowTV` and `OxbowRemote` for generic simulators (`CODE_SIGNING_ALLOWED=NO`). |
| `.github/workflows/semgrep.yml` | PRs (non-draft) | Runs Semgrep SAST (`p/default`) and uploads SARIF. |
| `.github/workflows/review-private.yml` / `review-public.yml` | PRs (non-draft) and `/review` comments | Runs PR-Agent automated review. |
| `.github/workflows/deploy-pages.yml` | Pushes to `main` touching `docs/**` | Publishes `docs/` (the deciduous decision graph viewer, without graph data: the exports aren't committed) to `gh-pages`. |

For private repositories under `Work-Right`, `build.yml` dispatches on-demand Tart macOS VMs (`infra/gha-macos-runners/runners.sh`, `macos-tahoe-xcode:27.2`); public repositories fall back to GitHub-hosted `macos-26` (Xcode 26.6).

---

## 9. Notes for agents

Things an automated agent (or anyone driving this from a terminal) tends to trip over:

- **List devices:** `xcrun devicectl list devices` shows paired hardware and simulators with their identifiers. `scripts/sim.sh --device` picks the paired TV and iPhone; set `TV_DEVICE` / `PHONE_DEVICE` to choose.
- **`--no-build` reinstalls the last build.** It doesn't compile, so after changing code run without it, or you will test stale code.
- **Launch arguments on a device need `--`.** Without it `devicectl` parses them as its own options:
  ```sh
  xcrun devicectl device process launch --device <udid> --terminate-existing --console \
    <bundle-id> -- -SPOpenChat did:plc:…
  ```
  `--console` streams the app's stdout/stderr (the companion protocol logs there). Ending it with `timeout` reports "signal 15", which is the launch being stopped, not a crash.
- **Crash reports from a device:**
  ```sh
  xcrun devicectl device info files --device <udid> --domain-type systemCrashLogs | grep Streamplace
  xcrun devicectl device copy from --device <udid> --domain-type systemCrashLogs \
    --source <name>.ips --destination /tmp/<name>.ips
  ```
  The `.ips` file is one JSON header line followed by a JSON body; `termination.details` usually states the cause.
- **The simulator is more permissive than hardware.** Privacy enforcement (TCC: microphone, camera, …) only kills the app on a real device, so verify WebRTC playback and anything touching protected resources with `--device`.
- **Test WebRTC Picture in Picture on a device.** The iPhone simulator has no PiP, and the iPad simulator opens the window but leaves it black for WebRTC (HLS is fine). Background the app by launching another one with `devicectl device process launch`; check nobody is using the phone first.
- **Which streams use WebRTC:** streams whose segments have B-frames always play over HLS. The chat WebSocket (`wss://<node>/api/websocket/<did>`) sends `place.stream.segment` messages with `video[].bframes`; use a stream without B-frames to exercise WebRTC.
- **Commit hooks:** the repo's pre-commit and pre-push hooks back up the issue and decision databases and run checks, so run `git add`, `git commit` and `git push` as separate steps and read each one's output. If a safety hook blocks a git command, stop and tell the human; don't rephrase the command to get past it.
