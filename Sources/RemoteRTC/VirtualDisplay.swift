import AppKit
import RemoteCore
import RemoteDisplayBridge

@MainActor
public final class VirtualDisplay {
    private var handle: APVirtualDisplayRef?
    private let createdID: UInt32
    private let serialNumber: UInt32
    private var registrationUUID: String?
    public var id: UInt32 {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        if CGGetOnlineDisplayList(32, &ids, &count) == .success,
           let current = ids.prefix(Int(count)).first(where: {
               CGDisplayVendorNumber($0) == 0x4157 && CGDisplayModelNumber($0) == 1 && CGDisplaySerialNumber($0) == serialNumber
           }) { return current }
        return createdID
    }
    public let configuration: VirtualDisplayConfiguration
    public static var isAvailable: Bool { APVirtualDisplayIsAvailable() }
    public var currentSystemID: UInt32 { handle.map(APVirtualDisplayGetID) ?? 0 }

    public convenience init(configuration: VirtualDisplayConfiguration, role: VirtualDisplayRole = .remote) throws {
        try self.init(configuration: configuration, physicalSource: nil, role: role)
    }

    init(configuration: VirtualDisplayConfiguration, physicalSource: CGDirectDisplayID?, role: VirtualDisplayRole = .remote) throws {
        let needsPhysicalMode = physicalSource != nil && (try? configuration.validate()) == nil
        if !needsPhysicalMode { try configuration.validate() }
        guard Self.isAvailable else { throw RemoteError.message("This system does not support Vela virtual displays.") }
        guard let width = UInt32(exactly: configuration.width), let height = UInt32(exactly: configuration.height) else {
            throw RemoteError.message("The system did not provide the requested virtual display mode.")
        }
        guard let serial = VirtualDisplayRegistration.shared.reserve(role: role, physical: physicalSource) else {
            throw RemoteError.message("The virtual display identity is unavailable. Try again after the display transition.")
        }
        let created: APVirtualDisplayRef?
        if needsPhysicalMode, let physicalSource {
            created = APVirtualDisplayCreatePhysicalReplacement(physicalSource, width, height, configuration.hiDPI, serial)
        } else {
            created = APVirtualDisplayCreate(width, height, configuration.hiDPI, serial)
        }
        guard let handle = created else {
            VirtualDisplayRegistration.shared.releaseUnused(serial)
            throw RemoteError.message("The system could not create a virtual display. Existing displays remain connected.")
        }
        self.handle = handle; self.createdID = APVirtualDisplayGetID(handle); self.serialNumber = serial; self.configuration = configuration
        registrationUUID = VirtualDisplayRegistration.shared.remember(id: createdID, serial: serial)
    }

    /// WindowServer may initially select a generated 1x mode even for a HiDPI
    /// descriptor. Select and verify the exact mode before advertising readiness.
    public func prepare(mayConfigure: () -> Bool = { true }) async throws {
        for _ in 0..<40 {
            guard handle != nil, mayConfigure() else { throw RemoteError.message("Virtual display creation canceled.") }
            let target = id
            if registrationUUID == nil { registrationUUID = VirtualDisplayRegistration.shared.remember(id: target, serial: serialNumber) }
            let serial = serialNumber
            let requestedMode = configuration
            if try await DisplayConfigurationQueue.perform({
                try Self.configureMode(requestedMode, displayID: target, serial: serial)
            }) {
                for _ in 0..<20 {
                    guard handle != nil, mayConfigure() else { throw RemoteError.message("Virtual display creation canceled.") }
                    let actual = CGDisplayCopyDisplayMode(id)
                    let bounds = CGDisplayBounds(id)
                    if actual?.pixelWidth == configuration.width && actual?.pixelHeight == configuration.height &&
                        Int(bounds.width) == configuration.logicalWidth && Int(bounds.height) == configuration.logicalHeight { return }
                    try await Task.sleep(for: .milliseconds(50))
                }
                throw RemoteError.message("The virtual display resolution did not match the request. Creation canceled.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw RemoteError.message("The system did not provide the requested virtual display mode.")
    }

    nonisolated private static func configureMode(_ requested: VirtualDisplayConfiguration, displayID: UInt32,
                                                 serial: UInt32) throws -> Bool {
        guard CGDisplaySerialNumber(displayID) == serial else { return false }
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] ?? []
        guard let mode = modes.first(where: {
            $0.pixelWidth == requested.width && $0.pixelHeight == requested.height &&
            $0.width == requested.logicalWidth && $0.height == requested.logicalHeight
        }) else { return false }
        var transaction: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&transaction) == .success, let transaction else {
            throw RemoteError.message("Unable to begin virtual display configuration.")
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(32, &ids, &count) == .success else {
            CGCancelDisplayConfiguration(transaction)
            throw RemoteError.message("Unable to read the existing display layout.")
        }
        let right = ids.prefix(Int(count)).filter { $0 != displayID }.map { CGDisplayBounds($0).maxX }.max() ?? 0
        guard CGConfigureDisplayWithDisplayMode(transaction, displayID, mode, nil) == .success,
              CGConfigureDisplayMirrorOfDisplay(transaction, displayID, kCGNullDirectDisplay) == .success,
              CGConfigureDisplayOrigin(transaction, displayID, Int32(right), 0) == .success else {
            CGCancelDisplayConfiguration(transaction)
            throw RemoteError.message("Unable to configure virtual display resolution or position.")
        }
        guard CGCompleteDisplayConfiguration(transaction, .forSession) == .success else {
            throw RemoteError.message("The system rejected the virtual display configuration.")
        }
        return true
    }

    public func close() {
        guard let handle else { return }
        let uuid = registrationUUID ?? VirtualDisplayRegistration.shared.remember(id: APVirtualDisplayGetID(handle), serial: serialNumber)
        self.handle = nil
        APVirtualDisplayDestroy(handle)
        VirtualDisplayRegistration.shared.retire(serial: serialNumber, uuid: uuid)
    }

    isolated deinit { close() }

    public static func retryRegistrationCleanupAfterLaunch() { VirtualDisplayRegistration.shared.retryAfterLaunch() }
    public static func finishRegistrationCleanup() async { await VirtualDisplayRegistration.shared.drain() }
}
