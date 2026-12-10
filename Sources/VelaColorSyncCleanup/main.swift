import ColorSync
import ColorSyncCleanupShared
import CoreGraphics
import Foundation
import SystemConfiguration

private let queue = DispatchQueue(label: "Vela.ColorSyncCleanup")
private var idleExit: DispatchWorkItem?
private func scheduleIdleExit() {
    idleExit?.cancel()
    let item = DispatchWorkItem { exit(EXIT_SUCCESS) }
    idleExit = item
    queue.asyncAfter(deadline: .now() + 60, execute: item)
}

private final class Cleaner: NSObject, ColorSyncCleanupProtocol {
    let uid: uid_t
    init(uid: uid_t) { self.uid = uid }

    func unregister(_ uuid: String, reply: @escaping (Bool) -> Void) {
        queue.async {
            defer { scheduleIdleExit() }
            var consoleUID: uid_t = 0
            guard SCDynamicStoreCopyConsoleUser(nil, &consoleUID, nil) != nil, consoleUID == self.uid,
                  let parsed = UUID(uuidString: uuid), parsed.uuidString == uuid,
                  let key = CFUUIDCreateFromString(nil, uuid as CFString) else { return reply(false) }
            let deviceClass = kColorSyncDisplayDeviceClass.takeUnretainedValue()
            func info() -> NSDictionary? {
                ColorSyncDeviceCopyDeviceInfo(deviceClass, key)?.takeRetainedValue() as NSDictionary?
            }
            guard let device = info() else { return reply(true) }
            let main = CGMainDisplayID()
            guard device[kColorSyncDeviceDescription.takeUnretainedValue()] as? String == "Vela Remote Display",
                  main != 0, CGDisplayIsOnline(main) != 0 else { return reply(false) }
            var ids = [CGDirectDisplayID](repeating: 0, count: 64)
            var count: UInt32 = 0
            guard CGGetOnlineDisplayList(64, &ids, &count) == .success, count > 0, count < 64 else { return reply(false) }
            for id in ids.prefix(Int(count)) {
                guard let online = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
                      !CFEqual(online, key) else { return reply(false) }
            }
            let removed = ColorSyncUnregisterDevice(deviceClass, key)
            reply(removed && info() == nil)
        }
    }
}

private final class Delegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: ColorSyncCleanupProtocol.self)
        connection.exportedObject = Cleaner(uid: connection.effectiveUserIdentifier)
        connection.resume()
        return true
    }
}

guard geteuid() == 0, let requirement = CleanupService.requirement(for: CleanupService.hostID) else { exit(EXIT_FAILURE) }
private let delegate = Delegate()
let listener = NSXPCListener(machServiceName: CleanupService.identifier)
listener.setConnectionCodeSigningRequirement(requirement)
listener.delegate = delegate
listener.resume()
queue.async { scheduleIdleExit() }
dispatchMain()
