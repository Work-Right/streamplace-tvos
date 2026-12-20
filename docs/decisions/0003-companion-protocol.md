# 0003 — Local companion protocol: Bonjour + framed TCP + HMAC pairing

**Status:** Accepted. Extended by [0005](0005-multiview.md).

**Date:** 2026-12-10

## Context

The phone is the second screen. It needs to find the TV on the LAN, follow
what the TV is playing (so its chat matches), and send remote commands (play,
stop, toggle the chat overlay). Typing on a TV is painful, so the phone does
all chat writing; the TV is read-only and never holds the user's atproto
credentials.

The options were: no direct link (the phone picks the stream by hand), going
through a cloud relay, or a direct LAN link. A cloud relay would need a server
and accounts; a LAN link needs only Bonjour.

## Decision

- **Discovery:** the TV advertises `_spcompanion._tcp` with a TXT record
  `tvid` (a stable random ID per TV install).
- **Transport:** TCP, frames of a 4-byte big-endian length + JSON, max 1 MiB.
  (WebSocket over Network.framework aborted the handshake in testing; plain
  framing has no such issues.)
- **Pairing:** the TV shows a 6-digit code only while its pairing screen is
  open. The phone sends it in `hello`; the TV answers `welcome` with a random
  192-bit token. Tokens are stored per `tvid` on the phone and per device on
  the TV.
- **Reconnect:** challenge-response. The TV sends a nonce; the phone proves the
  token with `HMAC(token, "client|tvNonce|deviceID|clientNonce")`; the TV
  answers with `HMAC(token, "server|clientNonce|tvNonce")`, so the phone also
  authenticates the TV. The token itself never crosses the wire again.
- **Abuse limits:** each host is locked out for 60 s after 5 misses; the code
  rotates every 5 misses; 20 misses in one session close the pairing window.
- **Trust boundary:** the TV advertises the node it plays from, and the phone
  uses it for reads (browse, chat). **Sign-in always uses the node chosen in
  the phone's Settings**, so a paired TV cannot steer OAuth.

## Consequences / threat model

- The first pairing exchange is cleartext on the LAN, and the phone cannot
  authenticate the TV on that first exchange (there is no shared secret yet).
  An attacker on the LAN at that moment could sniff the token, or advertise an
  impostor with the same name and `tvid`, relay the code the user types, and
  become the phone's "paired TV". That controls what the phone *shows*
  (now-playing, the node used for reads), never the user's credentials:
  sign-in is pinned to the phone's Settings node and refuses cleartext
  non-loopback servers. Accepted for a living-room device for now; the real
  fix is a PAKE (e.g. SPAKE2) or TLS-PSK keyed from the code.
- A LAN attacker can deliberately miss codes to close the pairing window (a
  nuisance DoS); the user reopens pairing. This is preferred over unbounded
  guessing.
- An impostor that advertises a paired TV's `tvid` fails the server proof, and
  the phone keeps its token. Tokens are never deleted because of an
  unauthenticated rejection.
- What a paired peer can do is bounded: play, stop and toggle the overlay on
  the TV; publish now-playing to the phone. No credentials cross the link.
