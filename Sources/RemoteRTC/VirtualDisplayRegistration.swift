import ColorSync
import CoreGraphics
import CryptoKit
import Foundation
import os
import ColorSyncCleanupShared

/// A role can briefly own two outputs when capture switches to a prepared replacement.
public enum VirtualDisplayRole {
    case remote, remotePrivacy, companionPrivacy
}

@MainActor
final class VirtualDisplayRegistration {
    static let shared = VirtualDisplayRegistration(defaults: .standard, cleanup: { await clean($0) })

    private let defaults: UserDefaults
    private let cleanup: @Sendable ([String]) async -> Set<String>

    init(defaults: UserDefaults, cleanup: @escaping @Sendable ([String]) async -> Set<String>) {
        self.defaults = defaults
        self.cleanup = cleanup
    }

    nonisolated private static let logger = Logger(subsystem: "app.aiomni.awakepet", category: "VirtualDisplayRegistration")
    private let defaultsKey = "velaOwnedDisplayRegistrations"
    private var reserved = Set<UInt32>()
    private var pending: [UInt32: String] = [:]
    private var worker: Task<Void, Never>?

    static func serialBase(role: VirtualDisplayRole, physicalUUID: String?, user: uid_t) -> UInt32 {
        let scope: String
        if let physicalUUID { scope = "physical-" + physicalUUID.lowercased() }
        else {
            switch role {
            case .remote: scope = "remote"
            case .remotePrivacy: scope = "remote-privacy"
            case .companionPrivacy: scope = "companion-privacy"
            }
        }
        let digest = SHA256.hash(data: Data("Vela/display/v1/\(user)/\(scope)".utf8))
        return (digest.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } & 0x7ffffffc) | 0x80000000
    }

    nonisolated private static func onlineDisplays() -> [CGDirectDisplayID]? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 64)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(64, &ids, &count) == .success, count < 64 else { return nil }
        return Array(ids.prefix(Int(count)))
    }

    nonisolated static func uuid(of id: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    func reserve(role: VirtualDisplayRole, physical: CGDirectDisplayID?) -> UInt32? {
        let source = physical.flatMap(Self.uuid(of:))
        guard physical == nil || source != nil, let online = Self.onlineDisplays() else { return nil }
        let base = Self.serialBase(role: role, physicalUUID: source, user: getuid())
        let occupied = Set(online.filter { CGDisplayVendorNumber($0) == 0x4157 && CGDisplayModelNumber($0) == 1 }
            .map { CGDisplaySerialNumber($0) })
        return reserve(base: base, occupied: occupied)
    }

    func reserve(base: UInt32, occupied: Set<UInt32>) -> UInt32? {
        for slot in UInt32(0)..<4 {
            let serial = base + slot
            if !occupied.contains(serial), reserved.insert(serial).inserted { return serial }
        }
        return nil
    }

    private var owned: [String: String] {
        get { defaults.dictionary(forKey: defaultsKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: defaultsKey) }
    }

    func remember(id: CGDirectDisplayID, serial: UInt32) -> String? {
        guard id != 0, CGDisplayVendorNumber(id) == 0x4157, CGDisplayModelNumber(id) == 1,
              CGDisplaySerialNumber(id) == serial, let uuid = Self.uuid(of: id) else { return nil }
        if owned[uuid] != String(serial) { owned[uuid] = String(serial) }
        return uuid
    }

    func releaseUnused(_ serial: UInt32) { reserved.remove(serial) }

    func retire(serial: UInt32, uuid: String?) {
        guard let uuid else {
            Self.logger.error("Could not identify the retired virtual display registration")
            releaseUnused(serial)
            return
        }
        pending[serial] = uuid
        guard worker == nil else { return }
        worker = Task { [self] in
            while !pending.isEmpty {
                // A companion session retires its replacement and privacy displays together.
                try? await Task.sleep(for: .milliseconds(250))
                let batch = pending
                pending.removeAll()
                let removed = await Task.detached(priority: .utility) { [cleanup] in await cleanup(Array(batch.values)) }.value
                for (number, id) in batch {
                    if removed.contains(id), owned[id] == String(number) { owned.removeValue(forKey: id) }
                    if !removed.contains(id) { Self.logger.error("ColorSync cleanup deferred for serial \(number, privacy: .public)") }
                    releaseUnused(number)
                }
            }
            worker = nil
        }
    }

    func retryAfterLaunch() {
        for (uuid, value) in owned {
            guard let serial = UInt32(value), UUID(uuidString: uuid) != nil,
                  reserved.insert(serial).inserted else { continue }
            retire(serial: serial, uuid: uuid)
        }
    }

    func drain() async {
        await worker?.value
    }

    private enum Presence { case offline, online, unknown }

    nonisolated private static func presence(of target: String) -> Presence {
        guard let ids = onlineDisplays(), !ids.isEmpty else { return .unknown }
        let uuids = ids.compactMap(uuid(of:))
        guard uuids.count == ids.count else { return .unknown }
        return uuids.contains(target) ? .online : .offline
    }

    nonisolated private static func info(_ uuid: String) -> NSDictionary? {
        guard let key = CFUUIDCreateFromString(nil, uuid as CFString) else { return nil }
        return ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass.takeUnretainedValue(), key)?.takeRetainedValue() as NSDictionary?
    }

    nonisolated private static func clean(_ targets: [String]) async -> Set<String> {
        var remaining = Set(targets)
        var completed = Set<String>()
        guard CleanupService.daemon.status == .enabled,
              let requirement = CleanupService.requirement(for: CleanupService.identifier) else { return [] }
        let description = kColorSyncDeviceDescription.takeUnretainedValue() as String
        for _ in 0..<50 {
            for id in remaining {
                guard presence(of: id) == .offline, let device = info(id) else { continue }
                remaining.remove(id)
                guard device[description] as? String == "Vela Remote Display",
                      await unregister(id, requirement: requirement),
                      presence(of: id) == .offline, info(id) == nil else { continue }
                completed.insert(id)
            }
            if remaining.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        completed.formUnion(remaining.filter { presence(of: $0) == .offline && info($0) == nil })
        return completed
    }

    nonisolated private static func unregister(_ id: String, requirement: String) async -> Bool {
        let connection = NSXPCConnection(machServiceName: CleanupService.identifier, options: .privileged)
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: ColorSyncCleanupProtocol.self)
        let (responses, result) = AsyncStream<Bool>.makeStream()
        connection.interruptionHandler = { result.finish() }
        connection.invalidationHandler = { result.finish() }
        connection.resume()
        defer { connection.invalidate() }
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            result.finish()
        }
        defer { timeout.cancel() }
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in result.finish() }) as? ColorSyncCleanupProtocol
        else { return false }
        proxy.unregister(id) { removed in
            result.yield(removed)
            result.finish()
        }
        for await removed in responses { return removed }
        return false
    }
}
