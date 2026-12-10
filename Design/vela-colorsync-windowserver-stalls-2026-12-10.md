# WindowServer stalls after virtual display changes

On December 10, 2026, the installed Vela build 20261210153817 completed a privacy-screen round trip with the internal display and a Dell U2720Q. The physical outputs disconnected at 15:55:51, the privacy screen appeared at 15:56:03, and recovery reported success at 15:56:10. All times are local (UTC+8).

## Trigger

The ColorSync display service received 24 display information requests in the minute before the switch and 190, 189 and 189 in the three minutes following recovery. Physical display callbacks returned to approximately 120 and 60 per second. Earlier in the day, quitting Vela left the elevated request rate effectively unchanged (345 versus 344 per minute).

A separate process then created a single 1280 by 960 HiDPI virtual display using the production Objective-C bridge, released the display after 12 seconds, and exited. Both physical displays remained online. The process did not start Vela's blackout, authentication or window reconciliation. A second run used the same descriptor serial. The table counts received XPC_DISPLAY_INFO_REQUEST events in nonoverlapping 60-second intervals.

| Interval | Requests | Condition |
| --- | ---: | --- |
| 16:02:02–16:03:02 | 190 | Before the standalone probe |
| 16:03:19–16:04:19 | 212 | After the first display release |
| 16:04:43–16:05:43 | 240 | After reuse of the same serial |

Both standalone runs increased the persistent query rate. Reusing a descriptor serial alone did not prevent the increase. These experiments do not distinguish creation, mode application and removal within the standalone lifecycle.

## Caller and blocking path

Two Instruments System Trace recordings targeted the current WindowServer (PID 423). Both recorded the following stacks.

- The WindowServer main thread called run_timer_pass, then WS::Displays::CAWSManager::restore_color_preferences(), and blocked in a timed dispatch semaphore wait.
- WindowServer workers inside the block submitted by restore_color_preferences() called ColorSyncXPCAcquireDisplayInfo and xpc_connection_send_message_with_reply_sync.
- In the first recording, matching the main-thread stack samples to scheduler state transitions by thread and exact timestamp yielded 40 blocked intervals, totaling 2.038 seconds. The median was 51.0 ms.
- In a separate one-minute window starting at 16:04:43, all 240 completed ColorSync requests took over 50 ms between the service's receive and send log entries, with a median of 70 ms. Entries were paired by service thread.

The machine's December 8 CPU resource report independently attributed all 34 sampled stacks of colorsync.displayservices to WindowServer during that earlier incident.

## Visible effect

For the second recording, two small nonactivating Metal windows continuously submitted drawables, one on each physical display. The probe recorded CAMetalDrawable.presentedTime. The comparison used adjacent presentations inside the interval between the first and last matched WindowServer color wait. A long interval was defined as over 40 ms. The clocks were aligned using the trace start date and the probe's host-time to local-time offset. Times below are rounded.

| Physical output | Presentation intervals | Long intervals | Long intervals overlapping a color wait | Longest |
| --- | ---: | ---: | ---: | ---: |
| Internal | 735 | 31 | 31 | 108 ms |
| Dell U2720Q | 366 | 30 | 30 | 117 ms |

The main thread entered 35 matched color waits in the joint trace, each about 50–51 ms. They occupied 1.782 seconds, about 23% of the interval from the first such wait to the end of the last. These stacks and actual presentation gaps identify a recurring compositor stall after recovery. The measurement used probe windows and did not record mouse events or user window contents.

The separate 250 ms display reconfiguration waits on com.apple.menubaragent occurred during the topology transitions. None appeared during the following three-minute window. The traces do not establish why macOS continues scheduling additional color restores internally, or validate a production workaround. A mitigation should demonstrate both that successive round trips no longer increase the persistent query rate and that actual presentation intervals recover.
