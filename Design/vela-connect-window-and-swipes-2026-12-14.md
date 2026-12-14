# Vela Connect window and immersive swipes

December 14, 2026. This extends the [initial immersive control implementation](vela-connect-immersive-control-2026-12-13.md). The toolbar and exit behavior described here reflect the later request for a local hover control.

## Native window

The connection view owns the address, secure password field, pairing shortcut, language picker, progress, cancellation and error feedback. The signed-in view uses the same window with a single native toolbar and a compact footer. Display selection, zoom, centering, text entry, session settings, full screen, immersive control and disconnect remain accessible from the toolbar or its overflow menu. Replacing a display while its menu is open invalidates the old menu item, even if the replacement has the same name and dimensions.

The text drawer opens on demand. The system password field remains a separate secure control. Session settings hold streaming preferences, quality, lossless text, pairing, language and negotiated swipe availability. Changing languages leaves user edits and the current session intact.

In a 1,464 × 879 point test window with a 3,420 × 2,214 source, the actual fitted video view measured **1,225 × 793 points** with the drawer closed. The reference image shows a video area roughly 568 points tall at 2× backing scale. These sizes give about 40% more height. This comparison describes layout, independent of encoder quality.

## Input path

During foreground immersive control, the viewer maps its confined pointer to the fitted video rectangle. A small handle at its top center expands on hover. Only a local press and release on the expanded control requests exit. A remote drag retains its original owner, including the release. Both the button and Control-Option-Escape use the same release and window restoration path. The next ordinary input still requires a fresh click.

Both peers negotiate `trackpadSwipes` with the immersive capability. A supported swipe carries axis, phase, progress, position, velocity, a bounded direction mask and modifiers on the ordered WebRTC control channel. The host requires a live authenticated desktop control lease for the selected display. Ordinary mode, lock-screen input and older peers have no swipe path. The host builds a new event pair from validated fields and stamps it with its local clock. No serialized system event, process identity, raw finger contacts, keystroke mapping or desktop-switch command is transferred. Release cancels a pending gesture.

AppKit documents [system gesture interception](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/EventOverview/HandlingTouchEvents/HandlingTouchEvents.html). The implementation isolates the undocumented event fields used on macOS 26 and the extra fluid gesture record on macOS 27 in [DesktopTrackpad.swift](../Sources/RemoteRTC/DesktopTrackpad.swift). Format references include [iss](https://github.com/joshuarli/iss) and [dockswipe](https://github.com/oomol-lab/dockswipe). Negotiation is limited to these major versions and requires a local event round trip. The probe cannot establish whether a particular OS build or trackpad configuration will deliver or act on the gesture.

## Verification

Tests used Xcode 27.2 on macOS 27.2.1. The [test procedure](../TESTING.txt) lists the isolated and two-Mac checks separately.

| Check | Result |
| --- | --- |
| Swift package | `swift test` ran 171 XCTest cases with one optional browser skip and zero failures. The 16 Swift Testing cases passed. The skipped case passed separately with the browser fixture running. |
| Hidden native windows | English and Simplified Chinese in both appearances. Tested connection progress, paired controls, minimum width, settings, toolbar overflow, language switching, secure entry, reconnection and hover. Previews contain only generated artwork. |
| Synthetic gestures | Both axes, both signs, reversals, ordered phases, marker pairing, cancellation after a malformed sample or axis change, lock transition and the macOS 27 queue payload were checked without posting input to the desktop. |
| Encrypted loopback | Two real WebRTC peers exchanged 37 swipe samples. The last gesture was interrupted by the local exit button. The isolated host received a cancellation and no exit click or shortcut. |
| Viewport | 25 checks on the actual renderer and native scrolling hierarchy including layout, zoom, letterboxing, restored pan and the text drawer. |
| Offline release | `VELA_BUILD_NUMBER=2026121403 ./scripts/build-app.sh release Vela --offline-check` produced an unsigned structure-check bundle. Both apps passed plist, version, bundle ID and embedded resource checks. The bundled controller passed the same 25 viewport checks. |
| Browser | 31 Node tests. Chrome passed 21 localization, 36 private-session and 39 touch checks, plus 4,146 layout checks at 45 sizes. The optional synthetic browser transport case passed separately. |
| Resources | Matching English keys and 1,009 Chinese translations, unchanged companion artwork, and verified embedded resources for both apps. |
| Pairing instructions | The isolated signaling project passed its local test and deployment dry run. No service was deployed. |

## Remaining live checks

On two authorized Macs, confirm physical three- or four-finger swipes move only the intended remote Space, follow a partial or reversed motion, and open or dismiss Mission Control according to system settings. Check the hover control over live video, including a notched display and a remote window drag. Repeat on macOS 26 and 27, including mixed pairs. The automated results above do not establish live Dock behavior, permission prompts or physical gesture capture. No installed app was replaced.
