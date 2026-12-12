# Vela Connect immersive control

Implementation and automated checks, December 13, 2026. [First-release goal](vela-connect-immersive-control-goal-2026-12-12.zh-CN.md) · [Test procedure](../TESTING.txt)

**Status** — Implemented. Live two-Mac acceptance is pending on both controller OS versions. No test in this record installed a system event tap, changed permissions, captured a desktop or posted keyboard or mouse events to the user's session.

## Behavior

The user chooses **Immersive control** after authentication and selection of an unlocked desktop. The controller requires a fresh video frame, live control and pointer channels, host input access and local permissions. A host that does not advertise support keeps ordinary viewing and control. The viewer explains that a host update is needed if the user requests immersive control.

The viewer moves its current video surface into a borderless window on the same screen. A three-second banner names the host and shows **⌃⌥Esc**. One keyboard event tap is active only for the focused immersive window. The host receives physical key codes and modifiers so its own layout and input method handle typing. Force Quit and system lock remain local. Relative movement is bounded to the video rectangle. Clicks and two-axis scrolling carry the current normalized pointer position.

**⌃⌥Esc** first removes local capture, restores the cursor and the previous video viewport, then requests remote release. The media connection stays open. Ordinary input waits for another click on the picture. A failed entry restores the previous routing. A reconnect or an old receipt cannot start a new capture.

## Failure handling

- The authenticated offer opts in to immersive control. Each entry uses a fresh identifier and the selected display. The host confirms the request and returns a starting pointer position before local capture.
- The viewer sends a heartbeat every 250 ms on the ordered control channel. It abandons capture if no acknowledged heartbeat was sent in the preceding second. Measuring from send time prevents a late receipt from keeping capture alive.
- The host expires held inputs 1.2 seconds after the last valid heartbeat, leaving scheduling margin under the 1.5-second acceptance limit. Duplicate heartbeats, unrelated input and unordered mouse traffic cannot extend it. Ending the lease invalidates delayed input. Host input disablement, destination or display changes and channel loss also release held keys and buttons.
- Focus loss, sleep, permission loss, a disabled event tap, a hidden or stale picture, or failed transport ends capture. Remote lock-screen control stays on the existing ordinary path. No privileged helper or persistent capture service was added.

## Automated evidence

Tests ran on macOS 27.2.1 with Swift 6.2.1 and the macOS 26.1 SDK. The table reports the original workspace run, which included other changes under development.

An isolated export of the immersive control change was also checked with `swift build --product VelaPackageTests` and `swift test --skip-build`. It ran 143 XCTest cases with one optional browser skip and zero failures, plus 9 passing Swift Testing cases. All 13 immersive tests, 22 viewport checks per language and 26 Node tests passed in that export.

| Check | Evidence |
| --- | --- |
| `swift test` | 149 XCTest cases with zero failures and one optional browser skip. The separate Swift Testing run passed all 9 tests. The skipped browser case passed when run with its fixture. |
| `swift test --filter Immersive` | 13 cases across the viewer and host suites. Synthetic Core Graphics events cover shortcut key codes and flags, left and right modifiers, clicks, dragging, scroll accumulation, display bounds and expiry. |
| WebRTC loopback within that suite | Two real peers exchanged acknowledgements and input. The test then discarded control traffic with the channels still open. The viewer stopped and the isolated host released a held Command key and mouse button. A separate timing test asserts release within 1.5 seconds of the final accepted heartbeat. |
| `VelaConnect --viewport-test` | 22 hidden-window checks in each language. These cover the actual borderless window, camera inset, long host name, single mouse path, zoom and pan restoration, click to resume, and stale video after a display or peer change. |
| Browser regression | 30 Node tests passed. The isolated Chrome fixture passed 21 language, 36 private session and 39 touch checks, plus 4,146 responsive layout checks across 45 viewport sizes in both languages. The optional H.264 test separately acknowledged a synchronized tile from synthetic WebRTC video using Python 3.11 with OpenSSL for the local certificate. |
| Packaging and resources | `VELA_BUILD_NUMBER=2026121300 ./scripts/build-app.sh release Vela --offline-check` produced an unsigned bundle. Both plists, bundle IDs, build numbers, executables, WebRTC frameworks and translations were verified. Both language runs of the packaged viewer passed all 22 checks. Localization and companion asset checks passed. The installed applications were left untouched. |

## Live acceptance matrix

Use two authorized Macs and the procedure in [TESTING.txt](../TESTING.txt). Record actual local and remote behavior separately. Leave unobserved results pending.

| Operation | macOS 26 controller | macOS 27 controller |
| --- | --- | --- |
| Entry from a window and native full screen, toolbar and cursor visibility, TCC denial and recovery | Pending | Pending |
| ⌘Tab, ⌘Space, ⌃←/→, ⌘Q, Chinese composition and standalone Esc | Pending | Pending |
| Dual-display confinement, right and double click, drag and drop, two-finger scrolling | Pending | Pending |
| ⌃⌥Esc, retained session, restored view and local shortcuts, no input before a click | Pending | Pending |
| Focus, sleep, permission and channel failures, held-input release time, reconnect and emergency exit | Pending | Pending |

macOS may handle system gestures before the application sees them. Use the remote keyboard equivalents for Spaces and Mission Control. Native multi-touch gestures, predicted cursor rendering and virtual display resizing remain outside this release.
