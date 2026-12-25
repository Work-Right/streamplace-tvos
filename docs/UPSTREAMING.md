# Upstreaming notes (for Streamplace maintainers)

> **Historical.** On 2026-12-20 the plan changed: the apps now ship on their own
> as **Oxbow for Streamplace** (ST-58), not merged into `streamplace/streamplace`.
> The account and node-setup notes below still apply to whoever publishes them.

This repo is a native tvOS app and an iOS/iPadOS companion for Streamplace,
built in `Work-Right/streamplace-tvos`. The aim is to offer it to
`streamplace/streamplace`. These notes are for whoever reviews and merges it
there: what's tied to the developer account that built it, what Streamplace
would set up on its own Apple account, and the open questions.

## What's in the box

- `Packages/StreamplaceKit` — Swift package. It holds the node API client, chat
  (models, a pure reducer, and a reconnecting WebSocket), the facet composer,
  OAuth through the node's oatproxy (PAR + PKCE + DPoP), and the companion
  protocol. It has unit tests (`swift test`), and those tests don't need a
  simulator.
- `Apps/TV` — the tvOS app:
  - A browse grid and AVPlayer HLS playback.
  - A read-only chat overlay and pairing.
  - Settings: node and TV name.
- `Apps/Companion` — the iOS/iPadOS app:
  - Pairing with a TV and a remote.
  - Chat that follows what the TV is playing.
  - Sign-in.
- `infra/` — a local node in Docker plus an RTMP test-stream pusher.
- `scripts/sim.sh` — builds and runs the apps in simulators or on hardware
  (`--device`).
- ADRs:
  - [0002](decisions/0002-native-swiftui-over-react-native-tvos.md) explains
    why this is native rather than a continuation of `eli/tvos-experiments`.
  - [0003](decisions/0003-companion-protocol.md) covers the pairing protocol
    and its threat model.

It's self-contained, so in the monorepo it could live in one directory (for
example `apple/`). Nothing in `js/` or the Go code depends on it.

## Verified so far

- Kit tests pass: chat decoding and reducer, facet and link safety, OAuth/DPoP
  against a mocked node, and pairing over real sockets.
- On real hardware (Apple TV 4K 2nd gen, iPhone 16 Pro Max) against
  stream.place:
  - Browse and playback.
  - Pairing and token reconnect.
  - Phone → TV play, with chat following the TV.
  - OAuth sign-in, and sending chat.
- Against a local node: playback of the built-in test stream.

## Account-specific settings (nothing committed)

Everything tied to one Apple developer account lives in the gitignored
`Config/Local.xcconfig` (see `Config/Local.xcconfig.example`):

| Setting | Committed default | Notes |
|---|---|---|
| `DEVELOPMENT_TEAM` | — | Your Team ID. |
| `SP_BUNDLE_PREFIX` | `place.stream` | Bundle IDs are `<prefix>.tv` and `<prefix>.companion`. |

The URL schemes, the companion's OAuth return scheme, the Keychain service,
`scripts/sim.sh` and `infra/node.sh` all derive from `SP_BUNDLE_PREFIX`.
Hardware builds provision with an App Store Connect API key when one is
available (`SP_ASC_OP_ITEM`), or with the Apple ID signed in to Xcode.

## Streamplace's Apple account

1. **Bundle IDs.** Pick a prefix (the committed default is `place.stream`).
   Register `<prefix>.tv` (tvOS) and `<prefix>.companion` (iOS), or let Xcode
   automatic signing register them.
2. **User-Assigned Device Name entitlement**
   (`com.apple.developer.device-information.user-assigned-device-name`) on the
   **TV** app ID.
   - Why it's needed: tvOS 16+ reports the generic "Apple TV" without it, so
     a phone can't tell the TVs in a home apart.
   - How to request it: use Apple's request form for this entitlement and
     attach screenshots of the companion's TV picker. Suggested justification:
     the TV advertises its name over Bonjour on the local network only; the
     companion shows the names so the user can choose which TV to pair with
     and control; the name is never sent off the local network.
   - After approval: enable "User Assigned Device Name" on the app ID under
     Additional Capabilities, then add the entitlement to the TV target.
   - Until then, TV Settings → TV Name sets a room name ("Guest Room"). That
     setting works without the entitlement and stays useful afterwards.
3. **TestFlight / App Store** records for both apps, when ready.

## Node-side considerations

- **Production sign-in** follows the same path as the existing app:
  1. The node's oatproxy redirects to `https://<node>/api/app-return`.
  2. That page forwards to the `tv.aquareum:` scheme.
  3. The companion captures `tv.aquareum:` with `ASWebAuthenticationSession`.
     This works whatever other app has that scheme registered.

  Decide whether the companion should keep sharing `tv.aquareum` or get its own
  return scheme.
- **Loopback dev sign-in** (`--dev-public-oauth`) returns to
  `http://127.0.0.1:38080/app-return/<companion bundle id>`. The node needs
  `--app-bundle-id <prefix>.companion`, which `infra/node.sh` sets
  automatically.
- **Chat sends** go through `com.atproto.repo.createRecord` on the node, which
  proxies to the user's PDS. That's the same path the web app uses.

## Open questions for review

- **Native vs. React Native.** This deliberately doesn't continue the RN tvOS
  port; see ADR 0002. Is a separate native Apple client acceptable upstream?
- **Companion protocol.** The protocol (ADR 0003) is new and local-only. Should
  it be documented as a Streamplace protocol, so other clients could act as
  TVs or remotes?
- **Pairing cleartext.** The first code-pairing exchange is cleartext on the
  LAN. Consider TLS-PSK keyed from the pairing code.
- **Scheme sharing.** Should the companion share the `tv.aquareum` return
  scheme or have its own?
- **Feature parity.** The web app has features the native apps don't yet:
  emoji reactions, moderation tools, multistream, WebRTC playback. Which of
  these matter on a TV or a second screen?
