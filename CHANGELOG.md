# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## [Unreleased]

### Changed
- Renamed the apps to Oxbow ("Oxbow for Streamplace" on Apple TV, "Oxbow Remote" on iPhone/iPad): home-screen names, on-screen text, Xcode targets, the `oxbow-tv://` link scheme, and default bundle IDs `com.workright.oxbow.*` (ST-58)
- New Oxbow logo, app icons (with dark and tinted versions on iPhone/iPad) and Top Shelf art, and a pink, sky-blue and plum palette in both apps (ST-59)

### Security
- Companion logs: never interpolate state (welcome carries token) (#16)
- Companion: evict oldest pending instead of rejecting newest (#10)
- Security: don't adopt TV-advertised node for sign-in (#8)

### Added
- TV: Picture in Picture over other apps, with the phone as its remote and captions turned on and enlarged when the stream has them (#54)
- TV + iOS: multiview. Watch up to four streams at once, choose which you hear, resize or go full screen, and control it and switch chats from the phone (#48)
- TV + iOS: follow a streamer's teleport (countdown banner, auto-switch to the target, arrival notice in chat) (#45)
- iOS: Appearance setting (System / Light / Dark) (#37)
- iOS viewer: WebRTC (WHEP) low-latency playback with HLS fallback (#29)
- iOS viewer: chat report/block, mod actions (pin/hide/ban), chat name colour (#28)
- iOS viewer: VOD list, video page with likes, past streams (#27)
- iOS viewer: search, follow/unfollow, offline state + recommendations (#26)
- iOS viewer: tabs, stream page (video + chat), PiP, shared playback (#25)
- Build tvOS Streamplace app with iOS/iPadOS second-screen chat + test infra (#1)

### Fixed
- iOS chat: a message is sent once, even if you retry or the reply is lost, and the keyboard's Send key sends instead of adding a line (#53)
- PR #8 review: keep text typed mid-send, drop reply target on teleport (#50)
- TV companion listener dies with DefunctConnection after the app is suspended (#36)
- Segment decode failure shouldn't mark a stream B-frame-free (#35)
- PR-Agent round 3: WebRTC gaveUp reset, https-only PDS, fail-closed grant expiry (#34)
- HLS: clear stale offline/failed problem once playback resumes (#33)
- Likes: don't treat a truncated getLikes scan as 'not liked' (#32)
- Address PR-Agent findings on PR #4 (#31)
- Fix /code-review findings on feat/ios-viewer (#30)
- Companion chat UI: false 'New messages' pill covers last message; layout (#17)
- Pairing fails on real devices: phone flashes and returns to code entry (#15)
- Fix /code-review findings on feat/tvos-app (#9)

### Changed
- iOS: collapse the 'Playing on <TV>' box for full-screen chat (#49)
- Sync main checkout to main after PR #1 and #2 merges (#23)
- Verify PR #2 state after main merge and close out #20 (#22)
- Update PR #2 (template sync + macOS CI) against main after PR #1 merge (#20)
- Pre-merge check for PR #1 (CI, PR-Agent review, conflicts) (#19)
- Upstreaming prep for Eli: device-name entitlement, bundle IDs, notes (#18)
- Device signing: Team ID from 1Password, gitignored xcconfig, sim.sh --device (#11)
- Infra: local Streamplace node + test stream + docs (#7)
- iOS/iPadOS companion app: pair, chat, send, remote (#6)
- tvOS app UI: browse, player, chat overlay, pairing (#5)
- Kit: atproto OAuth via node (PAR/PKCE/DPoP) + chat send (#4)
- Kit: chat WebSocket stream + ChatRoom reducer (#3)
- Kit: node API client (live users, HLS, thumbnails, profiles) (#2)
- macOS runners: reduce idle memory (on-demand VMs) (#14)
- Align repo with project-template and adapt upstream fork workflows (#12)
- Self-hosted macOS GitHub Actions runners on the Mac mini (#13)
