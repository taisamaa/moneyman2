# MoneyMan logo

The mark is four slices of a ring, clockwise from twelve o'clock, with a small gap between them: the MoneyMap donut. Navy, blue, green and amber are the app's own colours.

| File | What it is |
|---|---|
| `moneyman-mark.svg` / `moneyman-mark-dark.svg` | The mark alone, for a light or a dark page |
| `moneyman-icon.svg` | The app icon: the mark on the navy tile |
| `make_icons.py` | Draws every launcher and web icon from one set of numbers |

Regenerate everything after changing a number: `python3 branding/make_icons.py` (needs Pillow). It rewrites the Android launcher icons (adaptive foreground, background and monochrome layers, plus the older square and round icons), the web favicon (PNG and SVG), the web app icons and the Apple touch icon.

The same numbers are in `frontend/lib/widgets/moneyman_logo.dart`, which draws the mark inside the app. `frontend/test/branding_test.dart` fails if the two disagree or if any icon is the wrong size.

Colours: on a light page `#1f4690 #3b82f6 #10b981 #f59e0b`; on a dark page `#5b8fe0 #93c5fd #34d399 #fbbf24`; on the navy tile `#f1f3f6`, `#a9c1ea`, `#6ee7b7` and `#fcd34d`. The tile is a gradient from `#27467f` to `#12244a`. The name is set in a bold sans-serif, "Money" in weight 800 and "Man" in weight 500 at 62% opacity.
