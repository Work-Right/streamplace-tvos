# Build, Development, and Deployment Guide

This guide covers setting up a local development environment, building and running the tvOS and iOS/iPadOS apps in simulators and on physical Apple hardware, running a local Streamplace node, and archiving/deploying releases to TestFlight and the App Store.

For upstreaming considerations and Streamplace Apple-account setup notes, see [UPSTREAMING.md](UPSTREAMING.md).

---

## 1. Repository Layout

| Path | Purpose |
|---|---|
| `Packages/StreamplaceKit` | Dependency-free Swift 6 package: XRPC/HLS/WHEP API client, chat models/reducer/WebSocket, facet composer, atproto OAuth (PAR + PKCE + DPoP), Keychain session store, and Bonjour/TCP+HMAC companion protocol. |
| `Apps/TV` | `StreamplaceTV` (tvOS SwiftUI): live browse grid, HLS `AVPlayer`, read-only chat overlay, pairing screen, settings. |
| `Apps/Companion` | `StreamplaceCompanion` (iOS/iPadOS SwiftUI): live stream viewer (WebRTC WHEP low-latency playback + HLS/PiP fallback), VODs, search, follows, chat + moderation, atproto OAuth sign-in, Apple TV pairing and remote. |
| `Apps/Shared` | Shared SwiftUI views and helpers (`Brand.swift`, `ChatMessageRow.swift`, `Playback.swift`, `NodeSettings`). |
| `project.yml` | XcodeGen specification used to generate `Streamplace.xcodeproj` (the `.xcodeproj` is generated, not committed). |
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
- **awscli** + **sqlite3**: Used by the pre-commit hook if you configure S3/R2 backups for `.chainlink/` and `.deciduous/` databases in `.env`.

---

## 3. First-Time Setup

### 3.1 Install git hooks and local ignores

Run the hook installer once from the primary checkout (linked worktrees inherit the primary checkout's hooks and `.git/info/exclude`):

```sh
./scripts/install-hooks.sh
```

> [!NOTE]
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
> Never commit `Streamplace.xcodeproj`, `Config/Local.xcconfig`, `build/`, or `infra/data/`.

### 3.2 Configure signing (`Config/Local.xcconfig`)

Simulator builds and `swift test` do **not** require an Apple Developer account. For real-hardware builds or TestFlight/App Store archives, copy the example config:

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Edit `Config/Local.xcconfig`:

```xcconfig
DEVELOPMENT_TEAM = XXXXXXXXXX
// Optional: override if your team does not own place.stream
// SP_BUNDLE_PREFIX = com.example.streamplace
```

To find your 10-character Team ID from an installed signing certificate:

```sh
security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
```

How bundle IDs and OAuth schemes derive from `SP_BUNDLE_PREFIX` (defined in `Config/Base.xcconfig` and read by `scripts/bundle-ids.sh`):

- tvOS bundle ID: `$(SP_BUNDLE_PREFIX).tv` (default `place.stream.tv`)
- iOS/iPadOS bundle ID: `$(SP_BUNDLE_PREFIX).companion` (default `place.stream.companion`)
- The companion app's bundle ID is also registered as a URL scheme in `Apps/Companion/Info.plist` for loopback dev OAuth (`http://127.0.0.1:38080/app-return/<companion bundle id>`).

### 3.3 Generate the Xcode project

```sh
xcodegen generate
```

The first build or project open also fetches `https://github.com/stasel/WebRTC` (`158.0.0`) via Swift Package Manager for `StreamplaceCompanion`. `StreamplaceTV` and `StreamplaceKit` do not depend on WebRTC (see [ADR 0004](decisions/0004-webrtc-playback-on-ios.md)).

---

## 4. Building and Running in Simulators

### 4.1 Quick start with `scripts/sim.sh`

`scripts/sim.sh` regenerates `Streamplace.xcodeproj`, builds the selected scheme(s) into `build/dd`, installs them on booted simulators, and launches them:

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
2. Open `Streamplace.xcodeproj`.
3. Choose either the **StreamplaceTV** scheme (with a tvOS simulator) or **StreamplaceCompanion** scheme (with an iOS/iPadOS simulator) and press **Run** (`Cmd+R`).
4. Re-run `xcodegen generate` whenever you edit `project.yml` or add/remove/rename source or asset files.

### 4.3 `DEBUG` Launch Arguments

Both apps read `UserDefaults` overrides in `DEBUG` builds (pass them via `scripts/sim.sh` flags or **Xcode → Product → Scheme → Edit Scheme → Run → Arguments Passed On Launch**):

| App | Argument | Effect |
|---|---|---|
| TV | `-SPAutoplay <did-or-handle>` | Start playing the streamer immediately on launch |
| TV | `-SPShowPairing YES` | Open the pairing sheet on launch |
| Both | `-place.stream.nodeURL <url>` | Override the Streamplace server URL |
| Companion | `-SPOpenChat <did-or-handle>` | Open a stream's page/chat directly |
| Companion | `-SPTab tv\|account\|search` | Start on a specific tab |
| Companion | `-SPPairCode <code>` | Pair with the first TV discovered on Bonjour |
| Companion | `-SPPlayOnTV <did>` | Once connected, ask the TV to play that streamer |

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

This runs **64 offline tests** across 15 suites (chat burst/reducer, facet and URL safety, OAuth/DPoP against a mocked node, WHEP SDP handling, social/VOD/moderation models, and companion pairing over real loopback sockets).

To also run the opt-in live test (`liveParAgainstStreamPlace`, which sends a PAR request to `https://stream.place`):

```sh
cd Packages/StreamplaceKit && SP_LIVE_TESTS=1 swift test --filter liveParAgainstStreamPlace
```

### 6.2 Building from the CLI without launching

You can reproduce the exact CI build locally:

```sh
xcodegen generate --quiet
xcodebuild -project Streamplace.xcodeproj -scheme StreamplaceTV \
  -destination 'generic/platform=tvOS Simulator' \
  -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Streamplace.xcodeproj -scheme StreamplaceCompanion \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO build
```

### 6.3 Regenerating icons & accent colors

App icons (tvOS layered `.imagestack` + Top Shelf assets, iOS `1024x1024` `AppIcon`, and `AccentColor`) are generated from the SVG mark in `scripts/make-icons.py`:

```sh
python3 -I scripts/make-icons.py
```

Requires `rsvg-convert` (`brew install librsvg`).

### 6.4 Branch & PR conventions

- Direct commits, merges, and pushes to `main` are blocked by local git hooks (`scripts/install-hooks.sh`) and GitHub branch protection. Always work on a branch (`feat/...`, `fix/...`, `docs/...`) and open a pull request.
- Use Conventional Commits (`feat:`, `fix:`, `docs:`, `refactor:`, `test:`, `chore:`).
- Stage files explicitly by name (`git add path/to/file`) rather than `git add -A` or `git add .`.
- Keep `Packages/StreamplaceKit` dependency-free and clean under Swift 6 strict concurrency (`SWIFT_STRICT_CONCURRENCY: complete`).
- Before modifying companion pairing/auth or WebRTC playback, read [ADR 0003](decisions/0003-companion-protocol.md) and [ADR 0004](decisions/0004-webrtc-playback-on-ios.md).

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

## 8. Deploying Releases (TestFlight & App Store)

> [!IMPORTANT]
> There is currently no automated release/TestFlight upload workflow in `.github/workflows/`. Releases are archived and uploaded via Xcode or `xcodebuild` + App Store Connect.

### 8.1 One-time Apple Developer & App Store Connect setup

1. **Bundle IDs & App Records**:
   - Choose `SP_BUNDLE_PREFIX` (`place.stream` for official Streamplace releases, or your team's domain prefix in `Config/Local.xcconfig`).
   - Ensure App IDs `<SP_BUNDLE_PREFIX>.tv` (tvOS) and `<SP_BUNDLE_PREFIX>.companion` (iOS) exist in the Apple Developer portal and matching app records exist in App Store Connect.
2. **tvOS User-Assigned Device Name entitlement**:
   - Request `com.apple.developer.device-information.user-assigned-device-name` for `<SP_BUNDLE_PREFIX>.tv` from Apple, enable **User Assigned Device Name** under Additional Capabilities on the App ID, and add it to the TV target's `.entitlements` (see [UPSTREAMING.md](UPSTREAMING.md) for the suggested justification).
3. **OAuth callback scheme check**:
   - Production nodes (`https://stream.place`) currently return via `https://<node>/api/app-return` → `tv.aquareum:`, which `StreamplaceCompanion` intercepts via `ASWebAuthenticationSession`. Self-hosted nodes configured with `--app-bundle-id <SP_BUNDLE_PREFIX>.companion` return directly to the companion's bundle-ID URL scheme. Confirm whether `OAuthClient.nodeCallbackScheme` needs adjustment if shipping against a custom production node.

### 8.2 Pre-release checklist

1. Confirm `SP_DEFAULT_NODE_URL` in `project.yml` is `https://stream.place` (or the intended production node).
2. Bump the marketing version and build number before archiving:
   - Update `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`.
   - Also update `CFBundleShortVersionString` and `CFBundleVersion` in `Apps/TV/Info.plist` and `Apps/Companion/Info.plist` (currently those plists store literal version/build values rather than `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)`).
3. Regenerate the project and run the test suite:
   ```sh
   xcodegen generate
   cd Packages/StreamplaceKit && swift test
   ```
4. Verify `Config/Local.xcconfig` has the release `DEVELOPMENT_TEAM` (and `SP_BUNDLE_PREFIX` if overriding `place.stream`).

### 8.3 Option A: Archive & upload in Xcode (recommended)

1. Open `Streamplace.xcodeproj`.
2. **tvOS (`StreamplaceTV`)**:
   - Select scheme **StreamplaceTV** and destination **Any tvOS Device (arm64)**.
   - Run **Product → Archive**.
   - In the Organizer window, click **Distribute App → App Store Connect → Upload**.
3. **iOS / iPadOS (`StreamplaceCompanion`)**:
   - Select scheme **StreamplaceCompanion** and destination **Any iOS Device (arm64)**.
   - Run **Product → Archive**.
   - In the Organizer window, click **Distribute App → App Store Connect → Upload**.
4. In App Store Connect, wait for processing, answer export compliance questions if prompted (standard HTTPS, `ASWebAuthenticationSession`, and HMAC-SHA256), and assign builds to internal/external TestFlight groups or App Store review.

### 8.4 Option B: Archive & upload from the CLI

1. Generate the Xcode project:
   ```sh
   xcodegen generate
   ```
2. Archive both targets in `Release` configuration:
   ```sh
   xcodebuild archive \
     -project Streamplace.xcodeproj \
     -scheme StreamplaceTV \
     -configuration Release \
     -destination 'generic/platform=tvOS' \
     -archivePath build/StreamplaceTV.xcarchive \
     -allowProvisioningUpdates

   xcodebuild archive \
     -project Streamplace.xcodeproj \
     -scheme StreamplaceCompanion \
     -configuration Release \
     -destination 'generic/platform=iOS' \
     -archivePath build/StreamplaceCompanion.xcarchive \
     -allowProvisioningUpdates
   ```
   *(If running headless with an App Store Connect API key, also pass `-authenticationKeyPath <path/to/AuthKey.p8> -authenticationKeyID <key-id> -authenticationKeyIssuerID <issuer-id>`.)*

3. Create an untracked `ExportOptions.plist` (for App Store Connect upload):
   ```xml
   <?xml version="1.0" encoding="UTF-8"?>
   <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
   <plist version="1.0">
   <dict>
       <key>method</key>
       <string>app-store-connect</string>
       <key>destination</key>
       <string>upload</string>
       <key>signingStyle</key>
       <string>automatic</string>
       <key>teamID</key>
       <string>YOUR_TEAM_ID</string>
   </dict>
   </plist>
   ```
4. Export and upload both archives:
   ```sh
   xcodebuild -exportArchive \
     -archivePath build/StreamplaceTV.xcarchive \
     -exportPath build/export/tv \
     -exportOptionsPlist ExportOptions.plist \
     -allowProvisioningUpdates

   xcodebuild -exportArchive \
     -archivePath build/StreamplaceCompanion.xcarchive \
     -exportPath build/export/companion \
     -exportOptionsPlist ExportOptions.plist \
     -allowProvisioningUpdates
   ```
   *(Alternatively, set `destination` to `export` and upload the generated `.ipa` files using Apple's **Transporter** app or `xcrun altool`.)*

---

## 9. CI & Automation

| Workflow | Trigger | What it does |
|---|---|---|
| `.github/workflows/build.yml` | PRs (non-draft) and pushes to `main` touching `Apps/**`, `Packages/**`, `Config/**`, `project.yml`, or `build.yml` | Runs `swift test` in `Packages/StreamplaceKit`, runs `xcodegen generate --quiet`, and compiles both `StreamplaceTV` and `StreamplaceCompanion` for generic simulators (`CODE_SIGNING_ALLOWED=NO`). |
| `.github/workflows/semgrep.yml` | PRs (non-draft) | Runs Semgrep SAST (`p/default`) and uploads SARIF. |
| `.github/workflows/review-private.yml` / `review-public.yml` | PRs (non-draft) and `/review` comments | Runs PR-Agent automated review. |
| `.github/workflows/deploy-pages.yml` | Pushes to `main` touching `docs/**` | Publishes `docs/` (the deciduous decision graph viewer) to `gh-pages`. |

For private repositories under `Work-Right`, `build.yml` dispatches on-demand Tart macOS VMs (`infra/gha-macos-runners/runners.sh`, `macos-tahoe-xcode:27.2`); public repositories fall back to GitHub-hosted `macos-26` (Xcode 26.6).
