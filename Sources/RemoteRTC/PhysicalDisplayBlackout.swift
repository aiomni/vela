import AppKit
import Darwin
import OSLog
import RemoteCore
import RemoteDisplayBridge

public struct BlackoutDisplay: Codable, Sendable {
    let id: UInt32
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32
    let x: Int32
    let y: Int32
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let modeID: Int32
    let mirror: UInt32
    let rotation: Double?
    let builtIn: Bool?

    init(_ id: UInt32) throws {
        guard let mode = CGDisplayCopyDisplayMode(id) else { throw RemoteError.message("Unable to save the display mode.") }
        let bounds = CGDisplayBounds(id)
        self.id = id; vendor = CGDisplayVendorNumber(id); model = CGDisplayModelNumber(id)
        serial = CGDisplaySerialNumber(id); x = Int32(bounds.minX); y = Int32(bounds.minY)
        width = mode.width; height = mode.height; pixelWidth = mode.pixelWidth; pixelHeight = mode.pixelHeight
        modeID = mode.ioDisplayModeID; mirror = CGDisplayMirrorsDisplay(id)
        rotation = CGDisplayRotation(id)
        builtIn = CGDisplayIsBuiltin(id) == 1
    }

    func sameHardware(as other: BlackoutDisplay) -> Bool {
        vendor == other.vendor && model == other.model && serial == other.serial &&
            (builtIn == nil || builtIn == other.builtIn)
    }

    func candidates(in ids: [UInt32]) -> [UInt32] {
        ids.filter {
            CGDisplayVendorNumber($0) == vendor && CGDisplayModelNumber($0) == model &&
                CGDisplaySerialNumber($0) == serial && (builtIn == nil || builtIn == (CGDisplayIsBuiltin($0) == 1))
        }
    }

    func resolve(in ids: [UInt32]) -> UInt32? {
        let matches = candidates(in: ids)
        if matches.contains(id) { return id }
        return matches.count == 1 ? matches[0] : nil
    }
}

/// Captured before attaching any temporary screens so WindowServer changes
/// during preparation cannot overwrite the original layout.
@MainActor
public struct PhysicalDisplaySnapshot {
    fileprivate let displays: [BlackoutDisplay]
    fileprivate let mainID: UInt32
    public let configurations: [UInt32: VirtualDisplayConfiguration]
    public let privacyConfigurations: [UInt32: VirtualDisplayConfiguration]
    public let desktopBounds: [UInt32: CGRect]

    public func restoredPhysicalTargets(for sources: Set<UInt32>, afterRetiring retired: Set<UInt32> = []) -> [UInt32: UInt32]? {
        guard let online = BlackoutLayout.onlineDisplays(), retired.isDisjoint(with: online) else { return nil }
        var targets: [UInt32: UInt32] = [:]
        for display in displays where sources.contains(display.id) {
            guard let target = display.resolve(in: online), CGDisplayIsActive(target) != 0,
                  CGDisplayMirrorsDisplay(target) == kCGNullDirectDisplay,
                  CGDisplayBounds(target) == desktopBounds[display.id] else { return nil }
            targets[display.id] = target
        }
        guard targets.count == sources.count, Set(targets.values).count == targets.count else { return nil }
        return targets
    }

    public init() throws {
        guard let ids = BlackoutLayout.onlineDisplays() else { throw RemoteError.message("Unable to read the display layout.") }
        mainID = CGMainDisplayID()
        displays = try ids.map(BlackoutDisplay.init)
        desktopBounds = Dictionary(uniqueKeysWithValues: displays.filter {
            $0.mirror == kCGNullDirectDisplay && CGDisplayIsActive($0.id) != 0
        }.map { ($0.id, CGDisplayBounds($0.id)) })
        var configurations: [UInt32: VirtualDisplayConfiguration] = [:]
        var privacyConfigurations: [UInt32: VirtualDisplayConfiguration] = [:]
        for display in displays {
            var physical = false
            guard APDisplayIsPhysical(display.id, &physical) else {
                throw RemoteError.message("Unable to identify the physical displays.")
            }
            if physical {
                let bounds = CGDisplayBounds(display.id)
                let rotated = display.rotation == 90 || display.rotation == 270
                configurations[display.id] = Self.replacementMode(
                    width: Int(bounds.width), height: Int(bounds.height),
                    pixelWidth: rotated ? display.pixelHeight : display.pixelWidth,
                    pixelHeight: rotated ? display.pixelWidth : display.pixelHeight)
                privacyConfigurations[display.id] = Self.privacyMode(
                    width: Int(bounds.width), height: Int(bounds.height))
            }
        }
        guard !configurations.isEmpty else { throw RemoteError.message("There are no physical displays to turn off.") }
        self.configurations = configurations
        self.privacyConfigurations = privacyConfigurations
    }

    public func makeReplacement(for physical: CGDirectDisplayID) throws -> VirtualDisplay {
        guard let configuration = configurations[physical] else { throw RemoteError.message("Unable to identify the physical displays.") }
        return try VirtualDisplay(configuration: configuration, physicalSource: physical)
    }

    nonisolated static func replacementMode(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int) -> VirtualDisplayConfiguration {
        let retina = width * 2 == pixelWidth && height * 2 == pixelHeight
        let oneToOne = width == pixelWidth && height == pixelHeight
        if (retina || oneToOne), pixelWidth.isMultiple(of: 2), pixelHeight.isMultiple(of: 2),
           pixelWidth >= 640, pixelHeight >= 480, !retina || (width >= (height > width ? 480 : 640) && height >= (height > width ? 640 : 480)) {
            return .init(width: pixelWidth, height: pixelHeight, hiDPI: retina)
        }
        // Preserve the logical desktop for unusual modes that cannot be represented
        // with even backing pixels at the original scale. These use the ordinary budget.
        if !width.isMultiple(of: 2) || !height.isMultiple(of: 2) {
            let exact = VirtualDisplayConfiguration(width: width * 2, height: height * 2, hiDPI: true)
            if (try? exact.validate()) != nil { return exact }
        }
        let roundedUp = VirtualDisplayConfiguration(width: max(640, width + width % 2),
                                                    height: max(480, height + height % 2), hiDPI: false)
        if (try? roundedUp.validate()) != nil { return roundedUp }
        let w = Double(max(1, width)), h = Double(max(1, height))
        let scale = min(1, 3840 / w, 3840 / h, sqrt(Double(3840 * 2160) / (w * h)))
        return .init(width: max(640, Int(w * scale / 2) * 2),
                     height: max(480, Int(h * scale / 2) * 2), hiDPI: false)
    }

    nonisolated static func privacyMode(width: Int, height: Int) -> VirtualDisplayConfiguration {
        let portrait = height > width
        let minimumWidth = portrait ? 480 : 640
        let minimumHeight = portrait ? 640 : 480
        let w = Double(max(minimumWidth, width))
        let h = Double(max(minimumHeight, height))
        // Scale the original logical size only when its 2x backing would exceed the virtual display budget.
        let scale = min(1, 1920 / w, 1920 / h, sqrt(Double(1920 * 1080) / (w * h)))
        return .init(width: max(minimumWidth, Int(w * scale)) * 2,
                     height: max(minimumHeight, Int(h * scale)) * 2, hiDPI: true)
    }
}

public struct BlackoutLayout: Codable, Sendable {
    private static let logger = Logger(subsystem: "app.aiomni.awakepet", category: "display-recovery")
    private struct OutputMode: Equatable {
        let bounds: CGRect
        let id: Int32?
    }
    let owner: Int32
    let virtualID: UInt32
    let displays: [BlackoutDisplay]
    let lockBeforeRestore: Bool?
    let mainID: UInt32?
    // Absent in legacy records and in remote-controlled single-display sessions.
    let replacements: [UInt32: UInt32]?
    let replacementDisplays: [BlackoutDisplay]?
    let localAuthentication: Bool?
    let hotCorner: CGRect?
    // Some development builds persisted a separate source for each output.
    let authenticationDisplays: [UInt32: BlackoutDisplay]?
    let authenticationDisplay: BlackoutDisplay?

    public static var supported: Bool { APDisplayPowerIsAvailable() }

    public init(virtualID: UInt32, lockBeforeRestore: Bool = false) throws {
        guard Self.supported, CGDisplayIsOnline(virtualID) == 1,
              CGDisplayVendorNumber(virtualID) == 0x4157, CGDisplayModelNumber(virtualID) == 1 else {
            throw RemoteError.message("Create a working Vela virtual display first.")
        }
        guard let ids = Self.onlineDisplays() else { throw RemoteError.message("Unable to read the display layout.") }
        displays = try ids.map { try BlackoutDisplay($0) }
        guard displays.contains(where: { $0.id == virtualID }), displays.count > 1 else {
            throw RemoteError.message("There are no physical displays to turn off.")
        }
        self.virtualID = virtualID; owner = getpid()
        self.lockBeforeRestore = lockBeforeRestore
        mainID = CGMainDisplayID()
        replacements = nil
        replacementDisplays = nil
        localAuthentication = nil
        hotCorner = nil
        authenticationDisplays = nil
        authenticationDisplay = nil
    }

    @MainActor
    init(snapshot: PhysicalDisplaySnapshot, replacements: [UInt32: UInt32], lockBeforeRestore: Bool,
         localAuthentication: Bool, authenticationDisplayID: UInt32?, hotCorner: CGRect? = nil) throws {
        let ids = Set(replacements.values)
        guard Self.supported, Set(replacements.keys) == Set(snapshot.configurations.keys),
              localAuthentication == (authenticationDisplayID != nil),
              authenticationDisplayID.map({ !ids.contains($0) && CGDisplayIsOnline($0) == 1 &&
                  CGDisplayVendorNumber($0) == 0x4157 && CGDisplayModelNumber($0) == 1 }) ?? true,
              ids.count == replacements.count, ids.allSatisfy({
                  CGDisplayIsOnline($0) == 1 && CGDisplayVendorNumber($0) == 0x4157 && CGDisplayModelNumber($0) == 1
              }) else { throw RemoteError.message("Create a working Vela virtual display first.") }
        owner = getpid()
        displays = snapshot.displays
        mainID = snapshot.mainID
        virtualID = replacements[snapshot.mainID] ?? snapshot.mainID
        self.lockBeforeRestore = lockBeforeRestore
        self.localAuthentication = localAuthentication
        self.hotCorner = hotCorner
        self.replacements = replacements
        let prepared = try ids.map(BlackoutDisplay.init)
        for (source, target) in replacements {
            guard let requested = snapshot.configurations[source], let mode = prepared.first(where: { $0.id == target }),
                  mode.width == requested.logicalWidth, mode.height == requested.logicalHeight,
                  mode.pixelWidth == requested.width, mode.pixelHeight == requested.height else {
                throw RemoteError.message("The virtual display resolution did not match the request. Creation canceled.")
            }
        }
        replacementDisplays = prepared
        authenticationDisplays = nil
        authenticationDisplay = try authenticationDisplayID.map(BlackoutDisplay.init)
    }

    private var disabledIDs: Set<UInt32> {
        if let replacements { return Set(replacements.keys) }
        return Set(displays.map(\.id)).subtracting([virtualID])
    }

    var authenticationMirrors: [UInt32: UInt32] {
        if let authenticationDisplays { return authenticationDisplays.mapValues(\.id) }
        guard let authenticationDisplay else { return [:] }
        return Dictionary(uniqueKeysWithValues: disabledIDs.map { ($0, authenticationDisplay.id) })
    }

    private var expectedBefore: Set<UInt32> {
        Set(displays.map(\.id)).union(replacements.map { Set($0.values) } ?? [])
            .union(authenticationMirrors.values)
    }

    /// Destroyed IDs can return -1 from CGDisplayIsOnline. Use list membership for retirement checks.
    public static func onlineDisplays() -> [UInt32]? {
        var ids = [UInt32](repeating: 0, count: 64); var count: UInt32 = 0
        guard CGGetOnlineDisplayList(64, &ids, &count) == .success, count < 64 else { return nil }
        return Array(ids.prefix(Int(count)))
    }

    static func allDisplays() -> [UInt32] {
        var ids = [UInt32](repeating: 0, count: 64); var count: UInt32 = 0
        guard APGetAllDisplayList(64, &ids, &count) == .success, count < 64 else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    public func disablePhysicalDisplays() throws {
        let session = DesktopSessionSnapshot.current()
        guard session.available, session.loginDone, session.onConsole,
              !session.locked || (replacements == nil && lockBeforeRestore == true),
              CGDisplayIsOnline(virtualID) == 1 else { throw RemoteError.message("The current user session or virtual display is unavailable.") }
        // WindowServer can shift the physical origins while inserting the
        // replacement displays. The saved origins are applied during recovery.
        guard Self.onlineDisplays().map(Set.init) == expectedBefore,
              replacements == nil || (CGMainDisplayID() == mainID && displays.allSatisfy { saved in
                  CGDisplayMirrorsDisplay(saved.id) == saved.mirror &&
                      CGDisplayCopyDisplayMode(saved.id)?.ioDisplayModeID == saved.modeID
              }) else {
            throw RemoteError.message("The display layout changed. Try connecting again.")
        }
        if let authenticationDisplay {
            try mirrorPhysicalDisplays(to: authenticationDisplay.id)
        }
        var transaction: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&transaction) == .success, let transaction else { throw RemoteError.message("Unable to begin display configuration.") }
        for id in disabledIDs {
            guard APConfigureDisplayEnabled(transaction, id, false) == .success else {
                CGCancelDisplayConfiguration(transaction); throw RemoteError.message("The system refused to turn off physical displays.")
            }
        }
        if let replacements {
            guard configureArrangement(transaction, ids: displays.map { ($0, replacements[$0.id] ?? $0.id) }) else {
                CGCancelDisplayConfiguration(transaction)
                throw RemoteError.message("Unable to arrange the replacement virtual displays.")
            }
        } else if CGConfigureDisplayOrigin(transaction, virtualID, 0, 0) != .success {
            CGCancelDisplayConfiguration(transaction); throw RemoteError.message("Unable to make the virtual display the active desktop.")
        }
        guard CGCompleteDisplayConfiguration(transaction, .forSession) == .success else {
            throw RemoteError.message("The system could not apply the physical display shutdown configuration.")
        }
    }

    // WindowServer retains mirror relationships when it disables an output.
    // Establish the protected source while the physical outputs accept layout changes.
    private func mirrorPhysicalDisplays(to source: UInt32) throws {
        let error = RemoteError.message("The physical display privacy screen could not be opened.")
        // Keep all physical outputs in one mirror group. Separate groups can
        // be lost when WindowServer re-enables the outputs.
        var transaction: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&transaction) == .success, let transaction else { throw error }
        for id in disabledIDs.sorted() {
            let result = CGConfigureDisplayMirrorOfDisplay(transaction, id, source)
            guard result == .success else {
                CGCancelDisplayConfiguration(transaction)
                Self.logger.error("Could not stage privacy mirror for display \(id): \(result.rawValue)")
                throw error
            }
        }
        let result = CGCompleteDisplayConfiguration(transaction, .forSession)
        guard result == .success else {
            Self.logger.error("Could not commit privacy mirror group: \(result.rawValue)")
            throw error
        }
        for id in disabledIDs {
            let actual = CGDisplayMirrorsDisplay(id)
            guard actual == source else {
                Self.logger.error("Privacy mirror mismatch for display \(id): expected \(source), got \(actual)")
                throw error
            }
        }
    }

    private func configureArrangement(_ configuration: CGDisplayConfigRef, ids: [(BlackoutDisplay, UInt32)]) -> Bool {
        // Move the new main first, then position the extended displays and attach mirror followers.
        for (saved, id) in ids.sorted(by: { $0.0.id == mainID && $1.0.id != mainID }) {
            let mirror = ids.first(where: { $0.0.id == saved.mirror })?.1 ?? kCGNullDirectDisplay
            if (CGDisplayMirrorsDisplay(id) != mirror || mirror != kCGNullDirectDisplay),
               CGConfigureDisplayMirrorOfDisplay(configuration, id, mirror) != .success { return false }
            if mirror == kCGNullDirectDisplay,
               CGConfigureDisplayOrigin(configuration, id, saved.x, saved.y) != .success { return false }
        }
        return true
    }

    public var onlyVirtualOnline: Bool {
        CGMainDisplayID() == virtualID &&
            Self.onlineDisplays().map(Set.init) == expectedBefore.subtracting(disabledIDs) && virtualMirrorsMatch
    }

    fileprivate var replacementModesMatch: Bool {
        guard let replacements, let replacementDisplays else { return true }
        // Mirror followers take the leader's effective geometry in the final topology.
        return displays.filter { $0.mirror == kCGNullDirectDisplay }.allSatisfy { physical in
            guard let target = replacements[physical.id] else { return true }
            guard let prepared = replacementDisplays.first(where: { $0.id == target }),
                  let current = CGDisplayCopyDisplayMode(target) else { return false }
            return current.width == prepared.width && current.height == prepared.height &&
                current.pixelWidth == prepared.pixelWidth && current.pixelHeight == prepared.pixelHeight
        }
    }

    private var virtualMirrorsMatch: Bool {
        guard let replacements else { return true }
        return displays.allSatisfy { saved in
            CGDisplayMirrorsDisplay(replacements[saved.id] ?? saved.id) == (replacements[saved.mirror] ?? saved.mirror)
        }
    }

    fileprivate var topologyChanged: Bool {
        Self.onlineDisplays().map(Set.init) != expectedBefore ||
            displays.contains { CGDisplayMirrorsDisplay($0.id) != $0.mirror }
    }

    func requiresCompanionLock(showDesktop: Bool) -> Bool {
        replacements != nil && (lockBeforeRestore == true || (localAuthentication == true && !showDesktop))
    }

    fileprivate var privacyDisplaysOnline: Bool {
        let mirrors = authenticationMirrors
        guard !mirrors.isEmpty else { return false }
        return CGMainDisplayID() == virtualID && Self.onlineDisplays().map(Set.init) == expectedBefore && virtualMirrorsMatch &&
            mirrors.allSatisfy { CGDisplayMirrorsDisplay($0.key) == $0.value }
    }

    fileprivate static func disconnectOutputs(_ ids: some Sequence<UInt32>) -> Bool {
        var transaction: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&transaction) == .success, let transaction else { return false }
        for id in ids where CGDisplayIsOnline(id) != 0 {
            guard APConfigureDisplayEnabled(transaction, id, false) == .success else {
                CGCancelDisplayConfiguration(transaction)
                return false
            }
        }
        return CGCompleteDisplayConfiguration(transaction, .forSession) == .success
    }

    @MainActor
    fileprivate func reconnectForAuthentication(mayReconnect: () -> Bool) async -> Bool {
        guard localAuthentication == true, !authenticationMirrors.isEmpty, onlyVirtualOnline,
              disabledIDs.isSubset(of: Set(Self.allDisplays())), mayReconnect() else { return false }
        // Re-enable the preconfigured mirrors without asking WindowServer to
        // change the arrangement of currently disabled outputs.
        var transaction: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&transaction) == .success, let transaction else { return false }
        for id in disabledIDs {
            guard APConfigureDisplayEnabled(transaction, id, true) == .success else {
                CGCancelDisplayConfiguration(transaction)
                return false
            }
        }
        guard CGCompleteDisplayConfiguration(transaction, .forSession) == .success else { return false }
        var previousModes: [UInt32: OutputMode] = [:]
        var settledSamples = 0
        for _ in 0..<50 {
            guard mayReconnect() else { return false }
            // The black privacy windows already cover the mirrors. Wait for
            // WindowServer to finish choosing the physical scanout modes before showing controls.
            let modes = privacyDisplaysOnline ? disabledIDs.reduce(into: [UInt32: OutputMode]()) { modes, id in
                let bounds = CGDisplayBounds(id)
                if bounds.width > 1, bounds.height > 1 {
                    modes[id] = OutputMode(bounds: bounds, id: CGDisplayCopyDisplayMode(id)?.ioDisplayModeID)
                }
            } : [:]
            if modes.count == disabledIDs.count, modes == previousModes {
                settledSamples += 1
                if settledSamples == 3 { return true }
            } else {
                settledSamples = 0
            }
            previousModes = modes
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return false }
        }
        return false
    }

    static func companionLockAllowsRestore(_ session: DesktopSessionSnapshot) -> Bool {
        session.available && (session.locked || !session.onConsole)
    }

    static func companionRecoveryAllowsRestore(_ session: DesktopSessionSnapshot,
                                               hasOfflineOutputs: Bool, visibleLayoutOnly: Bool) -> Bool {
        companionLockAllowsRestore(session) ||
            (session.available && !hasOfflineOutputs && visibleLayoutOnly)
    }

    @MainActor
    private func prepareForRestore(showDesktop: Bool, allowLock: Bool, directory: URL,
                                   allowVisibleLayout: Bool) async throws {
        if requiresCompanionLock(showDesktop: showDesktop) {
            guard !allowVisibleLayout, !outputsRestored(in: directory) else { return }
            let locked = Self.companionLockAllowsRestore(DesktopSessionSnapshot.current())
            if (locked || allowLock) && Self.claimSystemLockRequest(in: directory) && !locked {
                try await DesktopSession.ensureLocked()
            }
        } else if lockBeforeRestore == true && !showDesktop {
            guard allowLock else { throw RemoteError.message("Physical display restoration is incomplete. Retrying.") }
            try? await DesktopSession.ensureLocked()
        }
    }

    // The app and watchdog share a single claim, including across app restarts.
    nonisolated static func claimSystemLockRequest(in directory: URL) -> Bool {
        let path = directory.appendingPathComponent("system-lock-requested").path
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }

    private func outputsRestored(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("physical-outputs-restored").path)
    }

    @MainActor
    fileprivate func recover(in directory: URL, showDesktop: Bool = false, allowLock: Bool = true,
                             allowVisibleLayout: Bool = false, attempts: Int = 1) async throws -> Bool {
        let protected = requiresCompanionLock(showDesktop: showDesktop)
        do {
            try await prepareForRestore(showDesktop: showDesktop, allowLock: allowLock,
                                        directory: directory, allowVisibleLayout: allowVisibleLayout)
        } catch {
            guard protected, allowLock else { throw error }
            // A lock request may finish after the initial state poll times out.
            // Every restore attempt checks the current lock state again.
        }
        // The lock flag changes before loginwindow finishes its first frame.
        // Keep outputs disconnected through that transition.
        if protected && Self.companionLockAllowsRestore(DesktopSessionSnapshot.current()) {
            try await Task.sleep(for: .milliseconds(700))
        }
        try Task.checkCancellation()
        for attempt in 0..<attempts {
            let plan = try await DisplayConfigurationQueue.perform {
                restore(protected: protected, directory: directory, allowVisibleLayout: allowVisibleLayout)
            }
            if let plan {
                var verification = DisplayRestorePlan.Readback()
                for sample in 0..<12 {
                    if sample > 0 { try await Task.sleep(for: .milliseconds(75)) }
                    let matches = try await DisplayConfigurationQueue.perform { restored(plan) }
                    if verification.observe(matches) {
                        if !plan.detached.isEmpty {
                            Self.logger.info("Restored available layout with \(plan.detached.count) saved displays detached")
                        }
                        return true
                    }
                }
                Self.logger.error("Restored display modes and arrangement did not stabilize")
            }
            if attempt + 1 < attempts { try await Task.sleep(for: .milliseconds(300)) }
        }
        return false
    }

    private func restorePlan() -> DisplayRestorePlan? {
        let all = Self.allDisplays()
        guard !all.isEmpty else { return nil }
        return DisplayRestorePlan(displays: displays, mainID: mainID, disabled: disabledIDs) { $0.candidates(in: all) }
    }

    private func restored(_ plan: DisplayRestorePlan) -> Bool {
        guard let online = Self.onlineDisplays(), restorePlan()?.mapping == plan.mapping,
              replacementDisplays?.contains(where: { $0.resolve(in: online) != nil }) != true else { return false }
        return plan.matches(mainID: CGMainDisplayID(), online: Set(online),
                            active: { CGDisplayIsActive($0) == 1 }, snapshot: { try? BlackoutDisplay($0) })
    }

    /// Enable saved hardware first, then restore its layout. The virtual screen
    /// may already be gone after a parent crash; that must not prevent recovery.
    private func restore(protected: Bool, directory: URL, allowVisibleLayout: Bool) -> DisplayRestorePlan? {
        guard let plan = restorePlan(), let online = Self.onlineDisplays() else {
            Self.logger.error("Unable to resolve saved display identities for recovery")
            return nil
        }
        let disabled = disabledIDs
        let attached = plan.targets.filter { disabled.contains($0.saved.id) }
        let offline = attached.filter { !online.contains($0.id) }
        let session = DesktopSessionSnapshot.current()
        let locked = Self.companionLockAllowsRestore(session)
        let visibleLayoutOnly = allowVisibleLayout || outputsRestored(in: directory)
        guard !protected || Self.companionRecoveryAllowsRestore(session, hasOfflineOutputs: !offline.isEmpty,
                                                               visibleLayoutOnly: visibleLayoutOnly) else { return nil }
        var enabled = true
        if !offline.isEmpty {
            // Commit output enablement before attempting modes or arrangement.
            var transaction: CGDisplayConfigRef?
            let start = CGBeginDisplayConfiguration(&transaction)
            guard start == .success, let transaction else {
                Self.logger.error("Begin physical output enablement failed, code \(start.rawValue)")
                return nil
            }
            for target in offline {
                let id = target.id
                let result = APConfigureDisplayEnabled(transaction, id, true)
                if result != .success {
                    Self.logger.error("Could not stage physical display \(id) enablement: \(result.rawValue)")
                    enabled = false
                }
            }
            guard !protected || Self.companionLockAllowsRestore(DesktopSessionSnapshot.current()) else {
                CGCancelDisplayConfiguration(transaction)
                return nil
            }
            let result = CGCompleteDisplayConfiguration(transaction, .forSession)
            guard result == .success else {
                Self.logger.error("Could not commit physical display enablement: \(result.rawValue)")
                return nil
            }
        }
        // Keep the companion's virtual fallback until a physical output can show the lock screen.
        guard enabled, let current = Self.onlineDisplays(), restorePlan()?.mapping == plan.mapping,
              attached.allSatisfy({ current.contains($0.id) }) else { return nil }
        let physicalOutputIsActive = attached.contains { target in
            let mirror = CGDisplayMirrorsDisplay(target.id)
            return CGDisplayIsActive(target.id) == 1 ||
                (mirror != 0 && current.contains(mirror) && CGDisplayIsActive(mirror) == 1)
        }
        guard physicalOutputIsActive else { return nil }
        if protected && locked && !outputsRestored(in: directory) {
            try? Data().write(to: directory.appendingPathComponent("physical-outputs-restored"), options: .atomic)
        }
        let retiring = replacementDisplays?.compactMap { $0.resolve(in: current) } ?? []
        guard Set(retiring).isDisjoint(with: plan.mapping.values) else { return nil }
        return plan.apply(retiring: retiring)
    }
}

/// A per-blackout child of the signed application. It owns no remote listener,
/// password or video stream, and exits after restoring the displays.
@MainActor
public enum PhysicalDisplayWatchdog {
    nonisolated static func authenticationTopologyIsValid(presented: Bool, expectedTopology: Bool,
                                                          preparationSeconds: TimeInterval) -> Bool {
        presented ? expectedTopology : preparationSeconds < 8
    }

    nonisolated static func isRestoreInput(_ event: CGEvent, isActive: Bool, hotCorner: CGRect? = nil) -> Bool {
        guard isActive, event.getIntegerValueField(.eventSourceUnixProcessID) == 0,
              event.getIntegerValueField(.eventSourceUserData) != 0x41575045545243 else { return false }
        return event.type != .mouseMoved || hotCorner?.contains(event.location) != true
    }

    private final class Input {
        var tap: CFMachPort?
        var source: CFRunLoopSource?
        var requested = false
        var failed = false
        var armed = false
        var committedPath: String?
        var hotCorner: CGRect?

        var isActive: Bool {
            guard let committedPath else { return armed }
            return FileManager.default.fileExists(atPath: committedPath)
        }
        func start() -> Bool {
            guard CGPreflightListenEventAccess() else { return false }
            let types: [CGEventType] = [.keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
            tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
                                   eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let input = Unmanaged<Input>.fromOpaque(context).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    input.failed = true
                } else {
                    // Remember a corner exit during the display commit. Recovery must
                    // wait for the parent to finish the WindowServer transaction.
                    let trackingExit = type == .mouseMoved && input.hotCorner != nil
                    if PhysicalDisplayWatchdog.isRestoreInput(event, isActive: trackingExit || input.isActive,
                                                              hotCorner: input.hotCorner) {
                        input.requested = true
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
            guard let tap else { return false }
            source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            return CGEvent.tapIsEnabled(tap: tap)
        }
        func stop() {
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            if let tap { CFMachPortInvalidate(tap) }
            source = nil
            tap = nil
        }
    }

    static func rearmAfterIdle(in directory: URL, observeInput: () -> Bool, disconnect: () -> Bool,
                               isolated: () -> Bool, pause: () async throws -> Void) async throws {
        guard observeInput(), disconnect() else { throw RemoteError.message("Privacy display disconnect failed.") }
        for _ in 0..<30 {
            if isolated() {
                // Clear the wake request first so the host cannot present the previous cycle again.
                for name in ["authentication-requested", "authentication-ready", "authentication-idle", "authentication-presented"] {
                    try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
                }
                return
            }
            try await pause()
        }
        throw RemoteError.message("Physical displays remained online.")
    }

    public static func run(directory: URL) async -> Int32 {
        let file = directory.appendingPathComponent("layout.json")
        guard let ownership = try? await DisplayRecoveryLock.acquire(file, timeout: .zero) else { return 2 }
        defer { close(ownership) }
        guard let data = try? Data(contentsOf: file), data.count < 65536,
              let layout = try? JSONDecoder().decode(BlackoutLayout.self, from: data),
              layout.owner == getppid() else { return 2 }
        let input = Input()
        input.hotCorner = layout.hotCorner
        if layout.replacements != nil { input.committedPath = directory.appendingPathComponent("committed").path }
        guard input.start() else { return 3 }
        defer { input.stop() }
        try? Data("ready".utf8).write(to: directory.appendingPathComponent("ready"), options: .atomic)
        let leaseURL = directory.appendingPathComponent("lease")
        var lease = DisplayLeaseMonitor(now: ProcessInfo.processInfo.systemUptime)
        var activeSince: TimeInterval?
        var committedSince: TimeInterval?
        var keyboardBlackout: UnsafeMutableRawPointer?
        var lastKeyboardCheck: TimeInterval?
        var authenticationRequested = false
        var presentationSince: TimeInterval?
        var reason = "parent-exited"
        var showDesktop = false
        while true {
            let now = ProcessInfo.processInfo.systemUptime
            let active = FileManager.default.fileExists(atPath: directory.appendingPathComponent("active").path)
            if active && activeSince == nil { activeSince = now }
            if committedSince == nil, let path = input.committedPath, FileManager.default.fileExists(atPath: path) {
                committedSince = now
            }
            let topologySettled = (input.committedPath == nil ? activeSince : committedSince).map { now - $0 > 0.8 } ?? false
            input.armed = input.committedPath == nil ? topologySettled : committedSince != nil
            if input.failed { reason = "input-monitor-stopped"; break }
            if input.requested && (input.hotCorner == nil || committedSince != nil) {
                input.requested = false
                input.hotCorner = nil
                if layout.localAuthentication != true {
                    reason = "local-input"; break
                }
                if !authenticationRequested {
                    do {
                        try Data().write(to: directory.appendingPathComponent("authentication-requested"), options: .atomic)
                        APKeyboardBlackoutEnd(keyboardBlackout)
                        keyboardBlackout = nil
                        authenticationRequested = true
                        input.stop()
                    } catch {
                        reason = "authentication-unavailable"; break
                    }
                }
            }
            if let request = try? String(contentsOf: directory.appendingPathComponent("restore"), encoding: .utf8) {
                reason = "requested"; showDesktop = request == "show-desktop"; break
            }
            if kill(layout.owner, 0) != 0 { break }
            if lease.expired(token: try? Data(contentsOf: leaseURL), now: now) { reason = "heartbeat-expired"; break }
            if active && CGDisplayIsOnline(layout.virtualID) != 1 { reason = "virtual-display-lost"; break }
            if authenticationRequested, FileManager.default.fileExists(atPath: directory.appendingPathComponent("authentication-idle").path) {
                do {
                    guard layout.privacyDisplaysOnline, let outputs = layout.replacements?.keys else {
                        throw RemoteError.message("The privacy display topology changed.")
                    }
                    try await rearmAfterIdle(in: directory, observeInput: input.start,
                        disconnect: { BlackoutLayout.disconnectOutputs(outputs) }, isolated: { layout.onlyVirtualOnline },
                        pause: { try await Task.sleep(for: .milliseconds(100)) })
                    authenticationRequested = false
                    input.requested = false
                    presentationSince = nil
                    lastKeyboardCheck = nil
                } catch {
                    reason = "privacy-idle-disconnect-failed"; break
                }
            }
            if authenticationRequested && presentationSince == nil &&
                FileManager.default.fileExists(atPath: directory.appendingPathComponent("authentication-presented").path) {
                presentationSince = now
            }
            let validTopology = if let presentationSince {
                authenticationTopologyIsValid(
                    presented: FileManager.default.fileExists(atPath: directory.appendingPathComponent("authentication-ready").path),
                    expectedTopology: layout.privacyDisplaysOnline, preparationSeconds: now - presentationSince)
            } else {
                layout.onlyVirtualOnline
            }
            if active && validTopology && !authenticationRequested {
                if lastKeyboardCheck == nil {
                    keyboardBlackout = APKeyboardBlackoutBegin()
                    lastKeyboardCheck = now
                } else if let keyboardBlackout, let checked = lastKeyboardCheck, now - checked >= 1 {
                    APKeyboardBlackoutMaintain(keyboardBlackout)
                    lastKeyboardCheck = now
                }
            }
            if topologySettled && !validTopology {
                reason = "display-topology-changed"; break
            }
            if input.armed && layout.replacements != nil {
                let session = DesktopSessionSnapshot.current()
                if !session.available || !session.onConsole || session.locked {
                    reason = "local-session-changed"; break
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        APKeyboardBlackoutEnd(keyboardBlackout)
        var restored = activeSince == nil && !FileManager.default.fileExists(atPath: directory.appendingPathComponent("active").path)
        if !restored {
            try? Data().write(to: directory.appendingPathComponent("recovering"), options: .atomic)
            restored = (try? await layout.recover(in: directory, showDesktop: showDesktop, attempts: 10)) ?? false
        }
        let result = ["reason": reason, "restored": restored ? "true" : "false",
                      "maximumLeaseIntervalMs": String(Int(lease.maximumInterval * 1000))]
        if let data = try? JSONEncoder().encode(result) { try? data.write(to: directory.appendingPathComponent("result.json"), options: .atomic) }
        return restored ? 0 : 4
    }
}

@MainActor
public final class PhysicalDisplayBlackout {
    private let directory: URL
    private var process: Process?
    private var layout: BlackoutLayout?
    private var restoring = false
    private var committingBlackout = false
    private var renewal: Task<Void, Never>?
    public private(set) var isActive = false {
        didSet {
            guard oldValue != isActive else { return }
            renewal?.cancel()
            renewal = nil
            if isActive, let child = process {
                renewal = DisplayLease.start(url: directory.appendingPathComponent("lease")) { [weak self, weak child] in
                    guard let self, let child else { return false }
                    return self.isActive && self.process === child && child.isRunning && !self.restoring
                }
            }
        }
    }
    public var isIsolated: Bool {
        let validTopology = if isPresentingAuthentication { layout?.privacyDisplaysOnline == true } else { layout?.onlyVirtualOnline == true }
        return isActive && !restoring && process?.isRunning == true && validTopology &&
            !FileManager.default.fileExists(atPath: directory.appendingPathComponent("recovering").path)
    }
    public var isPresentingAuthentication: Bool {
        isActive && layout?.localAuthentication == true &&
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("authentication-presented").path)
    }
    public var localAuthenticationRequested: Bool {
        isActive && layout?.localAuthentication == true &&
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("authentication-requested").path)
    }
    public var authenticationPresentationConfirmed: Bool {
        isPresentingAuthentication &&
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("authentication-ready").path)
    }
    public func isAuthenticationDisplay(_ id: UInt32) -> Bool {
        layout?.authenticationMirrors.values.contains(id) == true ||
            (isPresentingAuthentication && layout?.replacements?[id] != nil)
    }
    public func reconnectForAuthentication() async throws {
        guard localAuthenticationRequested, !isPresentingAuthentication, isIsolated, let layout else {
            throw RemoteError.message("The physical display privacy screen could not be opened.")
        }
        try Data().write(to: directory.appendingPathComponent("authentication-presented"), options: .atomic)
        guard await layout.reconnectForAuthentication(mayReconnect: {
            isActive && !restoring && process?.isRunning == true &&
                !FileManager.default.fileExists(atPath: directory.appendingPathComponent("recovering").path)
        }) else {
            throw RemoteError.message("The physical display privacy screen could not be opened.")
        }
    }
    public func confirmAuthenticationPresentation() throws {
        guard isPresentingAuthentication, isIsolated else {
            throw RemoteError.message("The physical display privacy screen could not be opened.")
        }
        try Data().write(to: directory.appendingPathComponent("authentication-ready"), options: .atomic)
    }
    public func disconnectAuthenticationDisplays() {
        guard isPresentingAuthentication, let layout,
              let physical = layout.replacements?.keys else { return }
        _ = BlackoutLayout.disconnectOutputs(physical)
    }

    public func requestIdleDisconnect() throws {
        guard authenticationPresentationConfirmed, isIsolated else {
            throw RemoteError.message("The physical display privacy screen could not be opened.")
        }
        try Data().write(to: directory.appendingPathComponent("authentication-idle"), options: .atomic)
    }
    public static var isAvailable: Bool { BlackoutLayout.supported }
    public static var canObserveLocalInput: Bool { CGPreflightListenEventAccess() }
    public static func physicalDisplaysAreAsleep(excluding virtualIDs: Set<UInt32>) -> Bool {
        guard let displays = BlackoutLayout.onlineDisplays() else { return true }
        return displays.filter { !virtualIDs.contains($0) }.allSatisfy { CGDisplayIsAsleep($0) != 0 }
    }

    public init(directory: URL) { self.directory = directory }

    public func recoverPreviousSession(allowLock: Bool = true) async throws {
        let path = directory.appendingPathComponent("layout.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return }
        let ownership = try await DisplayRecoveryLock.acquire(path)
        defer { close(ownership) }
        let data = try Data(contentsOf: path)
        guard data.count < 65536 else { throw RemoteError.message("Invalid display recovery record.") }
        let saved = try JSONDecoder().decode(BlackoutLayout.self, from: data)
        if saved.lockBeforeRestore != nil && !FileManager.default.fileExists(atPath: directory.appendingPathComponent("active").path) {
            try FileManager.default.removeItem(at: directory)
            return
        }
        // Older watchdogs did not lock the recovery record. Allow time for
        // those processes to publish their final result before reuse.
        let resultURL = directory.appendingPathComponent("result.json")
        for _ in 0..<40 {
            if let data = try? Data(contentsOf: resultURL),
               let result = try? JSONDecoder().decode([String: String].self, from: data) {
                if result["restored"] == "true" {
                    try FileManager.default.removeItem(at: directory)
                    return
                }
                break
            }
            let recovering = directory.appendingPathComponent("recovering").path
            let ready = directory.appendingPathComponent("ready").path
            guard FileManager.default.fileExists(atPath: recovering) ||
                (saved.owner != getpid() && FileManager.default.fileExists(atPath: ready)) else { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        // An old record can survive quitting with physical screens already
        // visible. When the replacement displays are gone, arrange the visible
        // outputs without asking the user to unlock a second time.
        let online = BlackoutLayout.onlineDisplays() ?? []
        let all = BlackoutLayout.allDisplays()
        let attachedPhysical = saved.displays.filter { saved.replacements?[$0.id] != nil }
            .compactMap { $0.resolve(in: all) }
        let allowVisibleLayout = saved.owner != getpid() && !attachedPhysical.isEmpty &&
            attachedPhysical.allSatisfy { online.contains($0) } &&
            (saved.replacementDisplays?.allSatisfy { $0.resolve(in: online) == nil } == true)
        guard try await saved.recover(in: directory, allowLock: allowLock, allowVisibleLayout: allowVisibleLayout) else {
            throw RemoteError.message("Previously disabled physical displays are not fully restored. Connect a physical display and try again.")
        }
        try FileManager.default.removeItem(at: directory)
    }

    public func begin(virtualID: UInt32, lockBeforeRestore: Bool = false,
                      mayCommit: () -> Bool = { true }) async throws {
        try await begin(layout: BlackoutLayout(virtualID: virtualID, lockBeforeRestore: lockBeforeRestore), mayCommit: mayCommit)
    }

    public func begin(snapshot: PhysicalDisplaySnapshot, replacements: [UInt32: UInt32],
                      lockBeforeRestore: Bool = false,
                      localAuthentication: Bool = false,
                      authenticationDisplayID: UInt32? = nil,
                      hotCorner: CGRect? = nil, onCommit: (() -> Void)? = nil,
                      mayCommit: () -> Bool) async throws {
        try await begin(layout: BlackoutLayout(snapshot: snapshot, replacements: replacements,
                                                lockBeforeRestore: lockBeforeRestore,
                                                localAuthentication: localAuthentication,
                                                authenticationDisplayID: authenticationDisplayID, hotCorner: hotCorner),
                        onCommit: onCommit, mayCommit: mayCommit)
    }

    private func begin(layout saved: BlackoutLayout, onCommit: (() -> Void)? = nil, mayCommit: () -> Bool) async throws {
        guard !isActive, process == nil else { throw RemoteError.message("Physical display shutdown is already in progress.") }
        guard !FileManager.default.fileExists(atPath: directory.appendingPathComponent("layout.json").path) else {
            throw RemoteError.message("Physical display restoration is incomplete. Retrying.")
        }
        guard Self.canObserveLocalInput else { throw RemoteError.message("Grant Vela Input Monitoring access in System Settings so local input can restore physical displays.") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for name in ["ready", "active", "committed", "restore", "recovering", "result.json",
                     "system-lock-requested", "physical-outputs-restored",
                     "authentication-requested", "authentication-presented", "authentication-ready", "authentication-idle"] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
        layout = saved
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["--remote-display-watchdog", directory.path]
        child.standardOutput = FileHandle.nullDevice; child.standardError = FileHandle.nullDevice
        process = child
        do {
            try JSONEncoder().encode(saved).write(to: directory.appendingPathComponent("layout.json"), options: .atomic)
            try Data().write(to: directory.appendingPathComponent("lease"), options: .atomic)
            try child.run()
            for _ in 0..<40 {
                if FileManager.default.fileExists(atPath: directory.appendingPathComponent("ready").path) { break }
                guard child.isRunning else { throw RemoteError.message("Local input recovery monitoring could not start. Check Input Monitoring access.") }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard child.isRunning, FileManager.default.fileExists(atPath: directory.appendingPathComponent("ready").path) else {
                throw RemoteError.message("Display recovery protection is not ready. No physical displays were turned off.")
            }
            try Task.checkCancellation()
            guard process === child, child.isRunning, mayCommit() else { throw RemoteError.message("Connection canceled.") }
            // Persist recovery intent before the atomic WindowServer commit.
            try Data().write(to: directory.appendingPathComponent("active"), options: .atomic)
            if saved.replacements != nil {
                // Keep AppKit responsive to WindowServer's reconfiguration
                // notifications while the countdown cover is still visible.
                onCommit?()
                committingBlackout = true
                defer { committingBlackout = false }
                try await DisplayConfigurationQueue.perform { try saved.disablePhysicalDisplays() }
            } else {
                try saved.disablePhysicalDisplays()
            }
            isActive = true
            if saved.replacements != nil {
                try Data().write(to: directory.appendingPathComponent("committed"), options: .atomic)
            }
            var matchingSamples = 0
            for _ in 0..<30 {
                guard process === child, mayCommit() else { throw RemoteError.message("Connection canceled.") }
                if isIsolated {
                    if saved.replacements == nil { return }
                    matchingSamples = saved.replacementModesMatch ? matchingSamples + 1 : 0
                    if matchingSamples == 3 { return }
                } else { matchingSamples = 0 }
                try await Task.sleep(for: .milliseconds(100))
            }
            if isIsolated && !saved.replacementModesMatch {
                throw RemoteError.message("The virtual display resolution did not match the request. Creation canceled.")
            }
            throw RemoteError.message("The system did not disable all physical displays.")
        } catch {
            if process === child {
                // A failed transaction can be ambiguous if WindowServer exited.
                // Keep the recovery record when the saved topology disappeared.
                if !isActive, FileManager.default.fileExists(atPath: directory.appendingPathComponent("active").path),
                   saved.topologyChanged {
                    isActive = true
                }
                await restore()
            }
            throw error
        }
    }

    /// Returns a recovery reason once. A hardware wake leaves the virtual screen
    /// available so the remote user can continue or explicitly select another.
    public func heartbeat() async -> String? {
        guard isActive else { return nil }
        guard !restoring else { return nil }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("result.json")),
           let result = try? JSONDecoder().decode([String: String].self, from: data) {
            if result["restored"] == "true" {
                isActive = false; layout = nil; process = nil
                try? FileManager.default.removeItem(at: directory.appendingPathComponent("layout.json"))
                return result["reason"] ?? "restored"
            }
            return await restore() ? (result["reason"] ?? "restored") : "restore-failed"
        }
        if process?.isRunning != true {
            return await restore() ? "watchdog-exited" : "restore-failed"
        }
        return nil
    }

    @discardableResult
    public func restore(showDesktop: Bool = false) async -> Bool {
        while committingBlackout {
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return false }
        }
        if restoring {
            while restoring {
                do { try await Task.sleep(for: .milliseconds(50)) }
                catch { return false }
            }
            return !isActive
        }
        guard layout != nil || process != nil else { return !isActive }
        if !isActive {
            if process?.isRunning == true { process?.terminate() }
            process = nil; layout = nil
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("layout.json"))
            return true
        }
        restoring = true
        defer { restoring = false }
        // Recovery must complete even when the caller is cancelling an in-flight
        // capture or exiting. A cancelled sleep would exhaust the child wait immediately.
        return await Task { await completeRestore(showDesktop: showDesktop) }.value
    }

    private func completeRestore(showDesktop: Bool) async -> Bool {
        try? Data((showDesktop ? "show-desktop" : "").utf8).write(to: directory.appendingPathComponent("restore"), options: .atomic)
        for _ in 0..<100 {
            if let data = try? Data(contentsOf: directory.appendingPathComponent("result.json")),
               let result = try? JSONDecoder().decode([String: String].self, from: data), result["restored"] == "true" {
                isActive = false; layout = nil; process = nil
                try? FileManager.default.removeItem(at: directory.appendingPathComponent("layout.json"))
                return true
            }
            if process?.isRunning != true { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Leave an in-progress WindowServer transaction to the watchdog.
        guard process?.isRunning != true else { return false }
        let restored = if let layout { (try? await layout.recover(in: directory, showDesktop: showDesktop)) ?? false } else { !isActive }
        if restored {
            if process?.isRunning == true { process?.terminate() }
            isActive = false; layout = nil; process = nil
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("layout.json"))
        }
        return restored
    }
}
