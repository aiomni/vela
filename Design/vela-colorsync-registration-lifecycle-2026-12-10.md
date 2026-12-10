# Virtual display registration lifecycle

The [WindowServer trace](vela-colorsync-windowserver-stalls-2026-12-10.md) and [registration measurements](vela-colorsync-retry-and-registry-2026-12-10.md) motivated this change. After the operator authorized removal of the 203 historical offline registrations, the two physical display lookups fell from 18.6 and 17.9 ms to about 0.43 and 0.44 ms. In a subsequent 15-second window the ColorSync display service received no display information requests. Neither Metal probe window showed a presentation gap above 40 ms in its measured intervals.

## Implementation

Remote desktops, standby remote privacy displays and the local authentication display each have a distinct identity. Each physical replacement derives its identity from its physical source UUID. The serial derivation includes the host user and allows bounded overlapping identities while switching capture or retiring an output. Resolution changes do not contribute to the identity.

Vela records the UUID once it verifies the virtual display vendor, product and serial. Explicit close and object destruction schedule the same cleanup. The worker waits for retirement, checks the exact identity and registered name, and verifies absence in ColorSync after unregistering. System-wide factory registrations require an administrator-authorized system writer on the tested macOS installation. The batch rechecks online state and device name after authorization. Unfinished owned registrations are retained for a later launch, and normal host shutdown waits for queued cleanup.

## Verification

On macOS 27.2.1 with the built-in display and Dell U2720Q online, the opt-in integration test created and retired a small HiDPI virtual display twice. It observed the ColorSync entry while live, called close twice per creation, verified removal after retirement, and verified the same UUID on the next creation. An independent ColorSync enumeration afterward reported two registered display devices, both online physical displays, and zero Vela registrations.

The first implementation using the ordinary process for an any-user registration failed the readback even after the authorization right was granted. The final integration test passed using the scoped administrator-authorized operation. Automated tests also check role, user and physical source separation and identity selection while slots are occupied. The integration test kept the physical outputs online. A complete protected blackout and recovery with the signed trial build remains a separate live check.
