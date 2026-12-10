@preconcurrency import ColorSync
import ColorSyncCleanupShared
import CoreGraphics
import Foundation
import RemoteCore
import RemoteRTC

@MainActor
func runColorSyncCleanupProbe() async -> Int32 {
    guard CleanupService.daemon.status == .enabled else {
        print("Enable virtual display cleanup in Vela Settings before running this probe.")
        return 2
    }
    do {
        var first: UUID?
        for _ in 0..<2 {
            let display = try VirtualDisplay(configuration: .init(width: 1280, height: 960, hiDPI: true))
            defer { display.close() }
            guard let key = CGDisplayCreateUUIDFromDisplayID(display.id)?.takeRetainedValue(),
                  let uuid = UUID(uuidString: CFUUIDCreateString(nil, key) as String),
                  first == nil || first == uuid else { print("Display identity mismatch."); return 1 }
            first = uuid
            func registered() -> Bool {
                ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass.takeUnretainedValue(), key)?.takeRetainedValue() != nil
            }
            for _ in 0..<50 where !registered() { try await Task.sleep(for: .milliseconds(100)) }
            guard registered() else { print("No ColorSync registration appeared."); return 1 }
            display.close()
            await VirtualDisplay.finishRegistrationCleanup()
            guard !registered() else { print("The offline registration remains."); return 1 }
        }
        print("Verified two registration removals and reuse of the display identity.")
        return 0
    } catch { print(error.localizedDescription); return 1 }
}
