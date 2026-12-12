# Companion icon themes · 2026-12-12

**Settings → Appearance → Icon theme** previews the seven controls and switches both the companion toolbar and the mode picker. The app saves the style ID in `petControlIconStyle`. Missing or unknown IDs and a settings reset select Spatial. A style change updates only the images and keeps the active mode, manual and Agent states, button actions and hit areas intact.

| Style | Artwork |
| --- | --- |
| Spatial | Original layered discs |
| Outline | Rounded strokes tinted by AppKit |
| Codex | Original symbols with a distinct color for each function |
| Duotone | Violet and jade shapes with transparent cutouts |
| Pixel | Hand-drawn sprites on a 16-cell grid |

Run `swift Design/ControlIcons.swift .build/control-icons` and `diff -qr Sources/Vela/Assets/ControlIcons .build/control-icons` to compare the [editable artwork](ControlIcons.swift) with the resources. All 38 PNGs matched the source and debug bundle byte for byte. They include three off-state masks for the two Spatial toggles and the Codex robot.

The Vela debug build and native self-test passed. The icon tests cover switching, stored preferences, reset, menu synchronization, and the visible bounds of each icon including both off states. The largest to smallest bounding area ratio in each set was below 1.1. All six localization tests, 26 web tests, catalog checks and companion integrity checks passed.

Offscreen AppKit checks covered all five styles in English and Simplified Chinese, light and dark appearances, 740- and 800-point settings widths, all three toolbar positions, and the disabled display action. WindowServer reported an occluded companion during the self-test, so live desktop rendering remains unverified.

## Follow-up on 2026-12-12

The default changed from Spatial to Outline for new preferences, unknown IDs and resets. Saved selections, including Spatial, still take precedence. The native self-test passed with the new default. Offscreen AppKit checks confirmed the initial and reset selections in both languages and appearances. The live companion window was still occluded.
