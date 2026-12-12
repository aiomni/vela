# Companion controls · 2026-12-12

The five-button toolbar uses seven circular designs. The mode button shows a sun for display awake, a moon for system awake, or a closing laptop for closed-lid operation. Paired horizons link the day and night choices. The Agent visor echoes the companion’s eyes. The red slash remains reserved for disconnecting displays.

The visual reference was Apple’s [visionOS icon design](https://developer.apple.com/videos/play/wwdc2023/10076/?time=1229). Each 256-pixel PNG flattens a circular background, foreground shapes and shadows for AppKit. Power and Agent have separate alpha masks so system tinting preserves their off-state silhouettes. The app continues to use 24-point toolbar images and 18-point mode images.

## Reproducing the artwork

Run these commands at the repository root on macOS. The [drawing source](ControlIcons.swift) runs separately from the app.

```sh
swift Design/ControlIcons.swift .build/control-icons
diff -qr Sources/Vela/Assets/ControlIcons .build/control-icons
```

## Validation

- All nine exports matched the source assets and the debug resource bundle byte for byte.
- Offscreen AppKit previews covered light and dark appearances, both languages, the toolbar below and on either side of the companion, the two toggle states and the mode picker. The seven visible bounds measured 21.5 × 21.5 points at the self-test threshold. The [guide screenshot](../docs/assets/companion-toolbar.png) shows the idle state.
- The Vela debug build, native self-test, companion integrity and localization checks passed. WindowServer reported the companion occluded, leaving live drawable checks inconclusive. The previews do not verify live glass compositing.
- The installed macOS 26.1 SDK lacks the touch scrolling APIs used in VelaTouchLab, blocking an all-products build and plain `swift test`. Building `VelaPackageTests` directly and running `swift test --skip-build` worked. A virtual display registration test failed once, then passed alone and in the full rerun. The rerun passed 129 XCTest cases and nine Swift Testing cases, with one optional browser test skipped.
