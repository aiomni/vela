# Recent devices and quick settings in Vela Connect

December 14, 2026. This follows the [window and swipe changes](vela-connect-window-and-swipes-2026-12-14.md). The [advanced guide](../docs/advanced.md#recent-devices-in-vela-connect) covers user actions.

## Device history and authorization

A successful direct sign-in puts its canonical address and port at the front of **Recent devices**. The viewer keeps up to twelve ordinary addresses in addition to remembered devices. It imports the previous viewer's last successful address without inferring consent to save credentials. The paired internet shortcut remains independent.

The password form offers **Remember this device for 30 days**. It starts unchecked for new addresses. The host issues a revocable grant through its existing device API. The native viewer keeps the grant and its certificate fingerprint in a device-only Keychain item scoped to the endpoint. Preferences hold display metadata and the expiry, along with the existing certificate trust records. Neither the sign-in password nor the live session token is persisted.

Each direct login gets an ephemeral HTTPS session. It disables automatic cookies, credential storage, response caching and redirects. Device requests supply the exact origin. Quick sign-in requires the current host authentication mode and generation, the stored certificate pin and a matching grant. An active session keeps its original leaf certificate. A changed pin requires an explicit password sign-in, including the normal certificate comparison. A repeat login to the same address waits for any pending logout before attempting to resume.

Forgetting a row removes local access and requests revocation from that host using the original pin. An unreachable host cannot confirm revocation. The viewer reports this limitation and keeps the local removal. A failed network connection alone does not erase a grant.

## Local session controls

The sliders action opens the same AppKit popover from the connection page, the session toolbar and the immersive shelf. The connection page offers streaming and language defaults. The ordinary session adds swipe availability and pairing. Command-comma opens settings outside immersive control.

A click on the immersive settings action releases the host input lease, removes the capture tap, restores the local cursor and keeps the video in place. Closing the popover cannot start capture. **Resume immersive control** requests a fresh lease, waits for the matching acknowledgement and then reattaches capture. Exit, focus loss and disconnect cancel pending capture. A remote drag retains its release when crossing the local controls.

## Verification

- The native test target now uses the existing RemoteServer target for an isolated HTTPS login and revocation test. No package version changed. Tests used a temporary preferences domain and an in-memory vault.
- The AppKit tests checked English and Simplified Chinese in both appearances, nine rows in a scrollable list, separate menu and sign-in targets, credential-field preservation, and the actual presentation and closing of all three popovers.
- Two WebRTC peers and an isolated event sink verified that opening settings releases a held modifier. Tests also checked that a stale acknowledgement cannot restore control, and that input resumes only after a fresh acknowledgement.
- The full suite with the popover check enabled ran 178 XCTest cases with one optional browser skip and zero failures, plus 17 passing Swift Testing cases. The optional Chrome transport case passed separately.
- The native renderer passed 25 checks. Node passed 31 tests. Chrome passed 21 localization, 36 private-session and 39 touch checks, plus 4,146 layout checks across 45 sizes. Both catalogs contained the same 1,030 translations. Companion assets and watch policy checks passed.
- `VELA_BUILD_NUMBER=2026121404 ./scripts/build-app.sh release Vela --offline-check` produced an unsigned structure-check bundle. Both apps passed resource, plist, bundle identifier and version checks. The embedded release controller passed all 25 viewport checks.

The [live procedure](../TESTING.txt) still requires signed apps and two authorized Macs to verify real Keychain prompts, physical input, cursor behavior, and system gestures. The automated tests did not replace a running app, use real credentials or capture a private screen.
