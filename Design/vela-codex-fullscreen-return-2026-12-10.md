# Codex fullscreen ownership during privacy-screen recovery

A read-only sampler followed the WindowServer window number and its fullscreen
Space owner at 250 ms intervals on the dual-display Mac. Times below are local
(UTC+8). Vela build 20261210164638 generated the placement events.

| Observed time | Display owning Codex window 121 | State |
| --- | --- | --- |
| 16:54:02.170 | External 5 | Fullscreen before disconnect |
| 16:54:12.905 | Virtual 21 | WindowServer initially grouped the window on the primary replacement |
| 16:54:14.560 | Virtual 22 | Vela moved it to the external replacement and verified fullscreen placement |
| 16:54:24.410 | Virtual 22 | Both physical displays had their saved bounds again |
| 16:54:25.203 | Built-in 1 | Both virtual replacements had disappeared |
| 16:54:25.464 | Built-in 1 | The privacy output had also disappeared |
| 16:54:56.500 | External 5 | No physical-return event from Vela accompanied the later change |

After retirement, CGGetOnlineDisplayList enumerated physical displays 1 and 5.
CGDisplayIsOnline returned -1 for retired IDs 21, 22 and 23. The service
required zero for each retired ID before starting window placement. The placement
worker and its interrupted-fullscreen recovery also used per-ID boolean checks.

The service now checks retirement against the enumerated online outputs when
resolving the saved physical targets. The worker checks the same source again
before making window changes. A failed enumeration defers the operation. The
unlocked-console, physical bounds, active-target and mirroring checks still apply.

## Signed build verification

Build 20261210165604 ran from /Applications/Vela.app for a second privacy-screen
and unlock cycle. At 17:01:34.463 WindowServer placed window 121 fullscreen on
external replacement 25. At 17:01:46.170 retirement displaced it onto built-in
display 1 again. At 17:01:47.723 the independent sampler found the same window
fullscreen on external display 5. At 17:01:48 Vela recorded physical-return
attempt 1 with source, target and actual display all 5, successful fullscreen
exit and re-entry, and matching position, size and mode. The Swift suite passed,
including the retired-ID regression. The installed app, controller and cleanup
helper passed signature verification.
