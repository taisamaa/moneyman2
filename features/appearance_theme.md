# Light, Dark and System theme

## Description

Settings -> Appearance: **System** (follows the phone, the default), **Light** or **Dark**, as three tiles that preview the result. It applies at
once, is remembered on the device (not per ledger) and is read before the first frame. System follows the phone's setting live. Every colour
is a named role in `frontend/lib/core/theme.dart` (`AppPalette`, one value per theme); `AppTheme` role getters answer for the theme on screen
and `ThemeBridge` (just inside MaterialApp) sets it, themes the Android status and navigation bars, and rebuilds every open screen on a switch.

## Requirements & Test Cases

| # | Requirement | Test Case |
|---|---|---|
| R1 | Every text, status and brand pairing meets 4.5:1 and every graphic (donut layers, goal colours, switch, focus ring) 3:1 on the surface it sits on, in both themes, including on tinted badges | `frontend/test/core/theme_contrast_test.dart` |
| R2 | Selected segment/chip labels, menus, snackbar actions and error containers are readable in both themes | `theme_contrast_test.dart` |
| R3 | The choice is remembered, defaults to System, survives an unknown stored value, and notifies once | `frontend/test/core/theme_controller_test.dart` |
| R4 | The card offers three tiles, says what System is matching, applies and persists, and is described for a screen reader | `frontend/test/widgets/appearance_card_test.dart` |
| R5 | A screen that reads a colour role directly repaints on a switch without losing its state | `appearance_card_test.dart` (the bridge test) |
| R6 | No screen or widget names a colour literally; a pinned header must notice a theme change | `frontend/test/core/no_literal_colors_test.dart`, `theme_rebuild_guard_test.dart` |
| R7 | Donut pattern ink and layer colours have light values and no two layers look alike | `frontend/test/core/money_map_test.dart` |
| R8 | The app's typeface is IBM Plex Sans (bundled), the selected tab or segment is a raised pill, chips are hairline pills, and notices are neutral cards with a tinted icon | `frontend/test/core/theme_contrast_test.dart` (contrast), `frontend/test/widgets/` (text fits a 360 px phone with Plex), and the before/after captures in the 2026-12-23 decision |

## Limitations

- The Android launch screen and the app icon are one look (dark background, indigo tile); the launcher icon has a themed variant from v0.12.1.
- The web theme-color follows the phone's scheme, not the in-app choice (a static `<meta>`); the app itself follows the choice.
- Charts for investments use an eight-colour palette per theme; very many series would repeat colours.
- The web app still loads CanvasKit and a fallback font from Google's CDN, and Plaid's Link script, on every load (a build setting and `web/index.html`, not the theme).
- Flutter web falls back to another font for the few symbols Plex does not have (▲ ▼ ● ↔).
