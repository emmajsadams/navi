# Design

How Navi looks, on every device. The owner approved this direction on December 26, 2026.

**Status:** the web, iPhone, Mac and Apple Watch apps follow this page. Build anything new to it too.

## The idea

A Navi is the personal computer in *Serial Experiments Lain*. The show keeps cutting to humming power lines against a washed-out sky, and that is the theme: **power lines at dusk**. Someone who has never seen the show should just find it calm and plain.

- Quiet and simple: a plain heading, a list, one main button.
- Hint at the show, never quote it. No characters, logos, screenshots, catchphrases, glitch effects, scanlines or neon.
- One accent colour. It marks what you can act on or what is selected, not decoration.
- Dark red means overdue or something went wrong, and nothing else.

## Icon

Three sagging wires with one lit point. It also reads as a list with one item marked.

| Light | Dark |
|---|---|
| <img src="design/icon-light.svg" width="128" alt="Dark wires on a pale sky with one teal point"> | <img src="design/icon-dark.svg" width="128" alt="Pale wires on a near-black sky with one light teal point"> |

Make every size from [icon-light.svg](design/icon-light.svg) and [icon-dark.svg](design/icon-dark.svg). They are full squares: iOS and watchOS cut the shape themselves. The point sits near the middle, so it survives a circular crop. Where only one version is possible, use the light one. After changing them, run `node scripts/generate-icons.mjs` to redraw the web and iPhone icons.

## Colours

| Use | Light | Dark |
|---|---|---|
| Background | `#f2f3ef` | `#100e16` |
| Panel | `#ffffff` | `#1b1823` |
| Line | `#dcddd7` | `#322d3d` |
| Text | `#1f1b27` | `#e9eae5` |
| Secondary text | `#5f5a69` | `#a7a2b3` |
| Accent | `#1d6a69` | `#8fd3c8` |
| Overdue | `#a62f4a` | `#f58a9d` |
| Selected | `#dfecea` | `#1f3838` |

Text, secondary text, accent and overdue all have at least 5.7:1 contrast on the background and on panels. Text on an accent-coloured button uses the background colour. Where the system insists on white, as on iPhone swipe buttons, use the light accent in both modes. Follow the system's light or dark setting; the web app can also be set by hand.

In an Xcode colour set, write a full component as `"1.000"`. Xcode reads `"1"` as 1 out of 255, which once made every button in the iPhone app invisible.

## Layout

- Rounded panels on the background, with thin lines between rows. No heavy shadows.
- Tasks have a round checkbox on the left, then the title, with date, repeat and project in small secondary text below.
- An overdue task has a red checkbox and a red date. The date always says it too, so colour is never the only sign.
- Priority is written in words (Urgent, High, Medium) with a flag, in the secondary colour. It has no colour of its own, because red already means overdue.
- While something loads, show what is already known, such as the heading or a note's title. Plain placeholder rows appear only after a third of a second, and nothing pulses or spins.
- One main button per screen, filled with the accent colour. Everything else is quiet. While signed out that is Sign in, except in a sheet, where it stays Save.
- iPhone and Watch use the system font and standard controls, so text size and accessibility settings work.
- On an open iPhone Duo, lists sit beside what they open ([#32](https://github.com/emmajsadams/navi/issues/32)). A button beside what is open hides the list and brings it back ([#86](https://github.com/emmajsadams/navi/issues/86)).

## Signing in

One panel with the wires from the icon, a short line, and one button: **Sign in**. No address, token or setup steps. What went wrong is written under the button, not in an alert. When a session ends, the same button appears under the message above the list, and the list stays.

## Words

Plain and short. Screens are called Today, Tasks, Notes, Memory, Calendar and Settings, not names from the show. An error says what went wrong and what to do.

This replaces the navy and lavender direction in [#8](https://github.com/emmajsadams/navi/issues/8).
