---
name: tvos-design
description: Apple TV design rules for this repo's tvOS app. Use for any work that designs, critiques, audits, polishes, animates or changes UI in Apps/TV, or UI in Apps/Shared that the TV app shows, including every /impeccable command run on them. Overrides Impeccable's iOS reference there. Not for Apps/Companion.
---

# tvOS design

Impeccable has no tvOS platform. It sees the Companion target in `project.yml`
and treats the whole repo as `ios`, so without this file the TV app is judged
by iPhone rules. Use Impeccable for taste and process, and this file for the
platform.

## Which rules apply

| Files | Platform rules |
|---|---|
| `Apps/TV/**` | This file. Where Impeccable's `ios.md`, `audit.native.md` or `adapt.native.md` disagrees, this file wins. |
| `Apps/Companion/**` | Impeccable's iOS reference. Ignore this file. |
| `Apps/Shared/**` | Both. The same view is seen from across a room and from a hand, so pass the size in or branch with `#if os(tvOS)`. |

Order of precedence: the user's request, then this repo's ADRs and specs, then
this file, then Impeccable. Rules marked **[HIG]** come from Apple's Human
Interface Guidelines. **[Repo]** rules are this project's own judgment, and can
be argued with.

### Impeccable's iOS rules, translated

| iOS rule | On Apple TV |
|---|---|
| 44×44 pt touch targets | No touch. Every control must be reachable by moving focus, with room to grow when focused. |
| Body 17 pt, floor 11 pt | Body 29 pt, floor 23 pt. |
| Notch, Dynamic Island, home indicator | A 60 pt top and bottom, 80 pt side safe area. |
| Edge-swipe back | The remote's Back button. |
| Swipe to dismiss, swipe actions | Back to dismiss; a hold menu (`.contextMenu`) for item actions. |
| Tab bar at the bottom, large titles | Tab bar at the top, or a sidebar. No collapsing large titles. |
| Size classes, rotation, Split View | One landscape screen. Score "Adaptivity" on text size, overscan and artwork scaling instead. |
| Light and dark both first-class | Dark is the design here (`Brand.background`). Don't add a light theme unasked. **[Repo]** |

## The couch test

Look at a full-screen screenshot from about 3 metres, or shrink it to roughly
a quarter of its width on a laptop. In one second, can you tell:

1. what is focused,
2. what pressing Select will do,
3. where you are?

If not, it fails, however good it looks up close.

The usual tells of a weak TV app: an iPad layout stretched wide, small grey
text, focus shown only by a thin outline or a slight colour change, walls of
text, and typing where a phone or a picker would do.

## Focus is the interface

- **Use the system's focus effects** (`.card`, `.borderless` for artwork,
  `.bordered`, `.borderedProminent`). Make a custom one only when it's truly
  needed. **[HIG]**
- **A custom effect has to do the whole job.** Show focus with more than
  colour, keep it visible over any artwork or video, and show the press.
- **Existing exception: multiview tiles** use `PlainTileStyle` with their own
  border, because video shouldn't scale. Don't "fix" it back to `.card`.
- **Everything interactive must be reachable** with directional moves.
  **[HIG]** Bridge gaps between groups with `.focusSection()`.
- **Never move focus on the user's behalf**, unless the focused item
  disappears. Then move to a neighbour. **[HIG]**
- **Leave room for growth.** A focused item gets bigger; it mustn't be clipped
  or cover text. Supply artwork sharp enough for the larger size. **[HIG]**
- **Design the states**: unfocused, focused, pressed, selected, unavailable.
  Selected and focused must look different from each other. **[HIG]**
- **Set the first focus on purpose.** On each screen it should land on the
  thing most people came for.
- **In full screen, gestures act on the content**, not on focus. **[HIG]** So
  put controls in the system player rather than floating them over video.

For focus *bugs* and API details, use a focus-engine skill if one is installed.
This file covers how focus should look and feel.

## Remote

- **Back goes to the parent screen**; from the top level it leaves the app.
  Never trap it or give it another job. **[HIG]**
- **Play/Pause always controls playback** while something is playing. **[HIG]**
- **Don't react to a light tap during live video.** Thumbs rest on the remote.
  **[HIG]**
- **A hold menu is hidden.** Anything essential also needs a visible route.
  **[Repo]**
- **Avoid typing.** Hand it to the paired phone, or offer presets. **[Repo]**

## Layout

Work in a 1920×1080 pt canvas.

- **Safe area:** keep primary content 60 pt from the top and bottom and 80 pt
  from the sides. **[HIG]** Let backgrounds, artwork and video run to the edges.
- **Don't inset twice.** SwiftUI already applies the safe area, so extra
  padding adds to it. Measure on a screenshot before changing either.
- **Grids:** 40 pt between columns and at least 100 pt between rows. **[HIG]**

  | Columns | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
  |---|---|---|---|---|---|---|---|---|
  | Unfocused width (pt) | 860 | 560 | 410 | 320 | 260 | 217 | 184 | 160 |

- **Give titled rows extra vertical space**, both above the title and between
  it and its items. **[HIG]**
- **Show there's more** by letting the next item peek in, evenly on both
  sides. **[HIG]**
- **Fewer things, bigger.** If a screen feels crowded, remove something before
  shrinking anything. **[Repo]**

## Type

Never go below 23 pt; the default is 29 pt. **[HIG]** Use text styles, not
`.system(size:)`:

| SwiftUI style | Size (pt) | Use for |
|---|---|---|
| `.title` | 76 | One hero line |
| `.title2` | 57 | Screen title |
| `.title3` | 48 | Section title, featured stream |
| `.headline`, `.subheadline` | 38 | Panel headers, names |
| `.callout` | 31 | Card titles |
| `.body` | 29 | Anything meant to be read |
| `.caption` | 25 | Supporting detail |
| `.caption2` | 23 | The floor. Badges only |

- **People can resize text** (Dynamic Type, new in tvOS 27). A fixed size
  ignores that. For a size with no matching style, scale it with `@ScaledMetric`.
- **Check the largest text size** for clipping and overlap. Give a line limit
  only to text that is safe to cut.
- **Emphasise with weight and size**, not with ever-paler greys, which
  disappear on a TV across a bright room. **[Repo]**

## Colour and materials

- **Liquid Glass belongs to navigation and controls**, not content. System
  controls pick it up on focus by themselves. **[HIG]**
- **Never stack glass on glass.** Inside a glass panel, use `.bordered` or
  `.borderedProminent`.
- **Overlays on video use standard materials:** `.regular` normally, `.thick`
  when the overlay needs a dark look. **[HIG]** Check the text over a bright,
  busy frame, not a black one.
- **The app supports tvOS 18**, so put glass APIs behind an availability check
  and make sure the older look is good too.
- **Brand colours come from `Brand`.** The accent marks what matters; it isn't
  the focus indicator, except on multiview tiles, whose border is
  `Brand.accent` (ST-59). **[Repo]**

## Motion

- Subtle and fluid. Focus movement is constant, so anything that runs on each
  focus change must be quick and interruptible.
- Don't animate the focused view's own scale on top of the system effect.
- Respect Reduce Motion (`accessibilityReduceMotion`): cross-fade in place of
  slides and parallax.
- Nothing decorative should move while video is playing. **[Repo]**

## Modals

- Prefer `.fullScreenCover` for multi-step tasks. If you use `.sheet`, test on
  a real Apple TV that focus can't escape: press each direction several times.
- Back must dismiss it, and there should be a visible way out in the content.
- In a destructive confirmation, first focus goes to the safe choice.
- The player can't open over a sheet, and the phone can start playback at any
  time. Keep the dismissal in `BrowseView` working.

## Beyond the app's own screens

These are where a TV app is seen first: the layered app icon (test its parallax
when focused), the Top Shelf image, and the player's transport bar and info
panel. Prefer adding to `AVPlayerViewController` over replacing its controls.

## Running Impeccable commands here

- `audit`: score Platform Conformance and Adaptivity against this file. Replace
  the touch-target check with focus reachability and focus visibility.
- `critique`, `polish`: run the couch test first.
- `layout`, `typeset`: use the tables above.
- `animate`, `delight`, `overdrive`: spend the effort on focus, artwork and
  transitions into video.
- The detector, `live`, `generate` and the edit hook read HTML and CSS only. A
  clean result from them says nothing about this app.
- If Impeccable writes `PRODUCT.md`, keep `## Platform` as `ios` (it has no
  `tvos` value), and say in the text that `Apps/TV` follows this skill.

## Before you call it done

Build with `scripts/sim.sh tv`, then take a screenshot of the TV simulator,
naming its UDID because the phone simulator may be running too:

```sh
xcrun simctl list devices booted
xcrun simctl io <tv-udid> screenshot /tmp/tv.png
```

- [ ] Passes the couch test, with focus on the first, middle and last items
- [ ] Every control reachable; nothing clipped or covered when focused
- [ ] Back works from every state, including open menus and modals
- [ ] No text under 23 pt; still works at the largest text size
- [ ] Primary content inside the safe area
- [ ] Loading, empty, error and offline states look designed
- [ ] VoiceOver reads each control sensibly
- [ ] `Apps/Shared` changes also checked in the phone app

Simulator focus differs from hardware. Say which one you tested on, and never
report a check you didn't run.

## Sources

Apple's Human Interface Guidelines, read December 2026:
[Designing for tvOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-tvos),
[Layout](https://developer.apple.com/design/human-interface-guidelines/layout),
[Typography](https://developer.apple.com/design/human-interface-guidelines/typography),
[Focus and selection](https://developer.apple.com/design/human-interface-guidelines/focus-and-selection),
[Materials](https://developer.apple.com/design/human-interface-guidelines/materials),
[Remotes](https://developer.apple.com/design/human-interface-guidelines/remotes).
The advice on sheets, glass on glass and destructive dialogs follows the
MIT-licensed [apple-tvos skill](https://github.com/eworthing/agent-skills/tree/main/apple-tvos).
