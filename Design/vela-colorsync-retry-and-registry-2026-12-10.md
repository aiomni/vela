# ColorSync retries and retained display registrations

This follow-up to [the compositor trace](vela-colorsync-windowserver-stalls-2026-12-10.md) isolates the virtual display lifecycle on the same macOS 27.2.1 session. The internal panel and Dell U2720Q stayed online throughout. A standalone process reused the previous probe's vendor, product, serial and mode. Each stage lasted 46 seconds. Counts below use the central 40 seconds, four seconds after each operation, and the comparison baseline uses the 40 seconds ending four seconds before initialization. Request latency is measured from service receive to reply, paired by service thread.

| Stage | Online displays at end | Requests per 40 s | Median service latency |
| --- | ---: | ---: | ---: |
| Before initialization | 2 | 160 | 69 ms |
| Initialize descriptor and virtual display object | 2 | 157 | 69 ms |
| Apply mode for the first time | 3 | 167 | 102 ms |
| Reapply identical mode | 3 | 165 | 103 ms |
| Release display and allow removal to settle | 2 | 174 | 69 ms |

Object initialization assigned a display ID without bringing the output online. The first mode application brought it online. The ID still appeared in the synchronous read immediately after release and had disappeared by the end of the stage. The extra requests persisted with only the two physical outputs online. This single staged experiment points to topology transitions. Reapplying an identical mode showed no comparable increase.

## Why the waits repeat

The installed SkyLight implementation of WS::Displays::CAWSManager::restore_color_preferences() gives the semaphore a 50,000,000 ns deadline. When that wait times out, the method schedules its callback on the main thread for the current time plus five seconds through reschedule_callback_on_session. This explains both the approximately 51 ms waits seen in the live scheduler trace and the repeated groups visible in five-second request counts. A persistent increment of approximately 12 requests per minute is consistent with an additional callback retrying at about five-second intervals. The individual callback identities were not traced.

## What makes a request expensive on this Mac

After the virtual output retired, the public ColorSync device profile iterator returned 205 distinct display device identities. The UUIDs of both online physical outputs matched registrations. The remaining 203 identities had descriptions containing Vela, and none matched an online display. The Displays profile directory separately contained 217 Vela-named ICC files. File counts and device registrations are different measurements. The most recently modified Vela ICC file dated from the first unique probe identity, before the fixed-serial repetitions.

An Instruments CPU sample of colorsync.displayservices attributed 77.8% of its 496 ms of sampled CPU weight to stacks containing ColorSyncDeviceRegistryCopyInfo. 75.4% included binary property list decoding. These inclusive shares overlap. Actual ICC file loading through ColorSyncProfileCreateWithURLAndOptions appeared in 1.4%. A read-only client calling ColorSyncDeviceCopyDeviceInfo eight times per target after warmup measured median times of 18.6 ms and 17.9 ms for the two physical devices and 4.8 ms for an unregistered UUID. This client benchmark measures a public lookup rather than the entire WindowServer request.

Vela currently chooses a fresh random descriptor serial on each construction. Reusing the test serial still reproduced the topology-related query increase. Stable per-role identities are a candidate for bounding future registry growth. The effect of reducing the existing registry on the 50 ms deadline requires a separate controlled comparison. No display registrations, files or color preferences were removed in this experiment.
