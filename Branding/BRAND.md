# Jott brand

## Name
The app is **Jott**. Everything a user reads says Jott, including the DMG
background ("Drag Jott to Applications").

## Files
- `generator/JotArt.swift` draws every asset in code; `./build.sh` runs it and
  writes `out/`. The mark is one vector path and one circle in that file, the
  single source for everything below. There is no bitmap input.
- `out/` is what the app build and `Tools/package.sh` use: `AppIcon.icns`,
  `AppIcon-1024.png` (also the README's icon), the menu bar templates in
  `out/menubar/`, the DMG backgrounds, and `Jott.icon` (an Icon Composer bundle
  for macOS 26, with a dark appearance; not used by the build yet).
- `out/jot-mark.svg` is the mark alone. `out/site/` holds web-ready copies:
  `favicon.svg`, `favicon-32.png`, `icon-64/192/256.png`,
  `apple-touch-icon-180.png` (opaque; iOS rounds it) and `mark.svg`/`mark.png`
  (the mark alone, transparent, for the page header). The site does not use
  them yet.
- `./build.sh` also writes review sheets to `explorations/`, which are not
  committed.

## The mark
One quick, confident brush stroke, like a word jotted in a hurry: it rises
from the bottom left in a long curve, hooks over, drops, and swings right into
a short tail. A round aqua dot follows it, the full stop after the thought.
Ink on a cream tile, flat.

The stroke was traced from the chosen design and fitted with 19 cubic curves;
it keeps the design's uneven weight and soft rounded ends. On the tile the mark
spans about 76% of the tile's width, sitting slightly right of centre and
slightly above it, as in the design.

Sizes 16 and 32 are drawn for their size: the stroke is a little heavier, and
the stroke and dot move apart so the gap stays open (at 16 px the dot is also
larger). From 64 px up it is the design exactly.

## Palette

| Role | Value | Notes |
|---|---|---|
| Ink (the stroke) | `#181818` | Not pure black |
| Aqua (the dot) | `#02B2C3` | The mark's only colour |
| Cream (the tile) | `#F6F2EC` | Flat, no gradient |
| Dark tile | `#262626` | Dark variant: white stroke `#FFFFFF`, same aqua dot |
| Lagoon | `#1FB6D5` | The app UI's default accent, and the DMG's chevron |
| Paper (DMG) | `#F1ECE3` to `#E3DACC` | |
| Quiet ink (DMG text) | `#6E655B` | |

In the app, Lagoon is the **default** accent; users may pick another accent
in Settings, and the window, setup and pill follow it. The app icon, the menu
bar icons, the DMG and everything in `out/` keep their own colours whatever
the user picks: they are the brand, not the user's theme.

## The menu bar icon
`JotMenuTemplate` is the stroke and dot as one black silhouette on a 22 x 18 pt
canvas (the mark is wide), drawn for the size: the stroke about 2 pt, like a
regular-weight SF Symbol, the dot about 3 pt across, a full point of gap
between them. While listening, `JotMenuRecordingTemplate` is the inverse: a
filled rounded tile with the mark knocked out, so the state reads at a glance
without colour. Both are pure black with alpha at @1x, @2x and @3x (plus a
vector PDF); set `isTemplate = true`.

## Using the icon
**Do**
- Use `out/AppIcon.icns` (or `out/Jott.icon` with an `Assets.car` on macOS 26) as it is.
- Keep the mark's proportions and the dot's place after the stroke. Use the
  dark variant (white stroke, aqua dot, charcoal tile) on dark surfaces where
  a tile is needed.
- Give the icon clear space of at least 20% of its width.

**Don't**
- Don't recolour the stroke or the dot, add a second colour, or put the mark
  on a saturated tile.
- Don't add gloss, glass, depth, outlines or a glow. The mark is flat.
- Don't redraw, re-letter or "tidy" the stroke; it is meant to look written.
- Don't separate the dot from the stroke or use the stroke without it.
