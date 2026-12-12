import CoreGraphics
import Foundation
import OSLog
import RemoteDisplayBridge

/// Resolve the saved identities once, before enabling any outputs. A failed or
/// ambiguous lookup must never silently redirect a transaction to another screen.
struct DisplayRestorePlan: Sendable {
    struct Target: Sendable {
        let saved: BlackoutDisplay
        let id: UInt32
        let mirror: UInt32
        let x: Int32
        let y: Int32

        func matches(_ actual: BlackoutDisplay) -> Bool {
            actual.id == id && saved.sameHardware(as: actual) &&
                actual.width == saved.width && actual.height == saved.height &&
                actual.pixelWidth == saved.pixelWidth && actual.pixelHeight == saved.pixelHeight &&
                actual.x == x && actual.y == y && actual.mirror == mirror &&
                (saved.rotation == nil || actual.rotation == saved.rotation)
        }
    }

    let targets: [Target]
    let primary: UInt32
    let mapping: [UInt32: UInt32]
    let detached: Set<UInt32>
    private var selectedModes: [UInt32: Int32] = [:]

    init?(displays: [BlackoutDisplay], mainID: UInt32?, disabled: Set<UInt32>,
          candidates: (BlackoutDisplay) -> [UInt32]) {
        guard Set(displays.map(\.id)).count == displays.count else { return nil }
        var remaining = displays.map { ($0, candidates($0)) }
        var ids: [UInt32: UInt32] = [:]
        // Prefer unchanged IDs when identical monitors report the same serial.
        for (saved, matches) in remaining where matches.contains(saved.id) { ids[saved.id] = saved.id }
        remaining.removeAll { ids[$0.0.id] != nil }
        let assigned = Set(ids.values)
        for (saved, matches) in remaining {
            let unassigned = matches.filter { !assigned.contains($0) }
            if unassigned.isEmpty {
                // External outputs can be unplugged and virtual displays disappear
                // on a parent crash. A missing built-in panel is not a disconnect.
                guard saved.builtIn != true else { return nil }
                continue
            }
            guard unassigned.count == 1, !ids.values.contains(unassigned[0]) else { return nil }
            ids[saved.id] = unassigned[0]
        }
        let present = displays.filter { ids[$0.id] != nil }
        guard present.contains(where: { disabled.contains($0.id) }) else { return nil }
        // Promote a remaining mirror follower if its old source was unplugged.
        var leaders = ids
        for saved in present where saved.mirror != 0 && leaders[saved.mirror] == nil {
            leaders[saved.mirror] = ids[saved.id]
        }
        func mirror(_ saved: BlackoutDisplay) -> UInt32 {
            let source = leaders[saved.mirror] ?? 0
            return source == ids[saved.id] ? 0 : source
        }
        let independent = present.filter { mirror($0) == 0 }
        let original = independent.first { $0.id == mainID }
        guard let main = original ?? independent.first(where: { $0.x == 0 && $0.y == 0 })
                ?? independent.first(where: { disabled.contains($0.id) }) ?? independent.first,
              let primary = ids[main.id] else { return nil }
        var targets: [Target] = []
        // If the primary was removed, translate all positions by the same offset.
        for saved in present {
            guard let id = ids[saved.id],
                  let x = Int32(exactly: Int(saved.x) - Int(main.x)),
                  let y = Int32(exactly: Int(saved.y) - Int(main.y)) else { return nil }
            targets.append(Target(saved: saved, id: id, mirror: mirror(saved), x: x, y: y))
        }
        self.targets = targets.sorted { $0.id == primary && $1.id != primary }
        self.primary = primary
        mapping = ids
        detached = Set(displays.map(\.id)).subtracting(ids.keys)
    }

    enum Step {
        case retire(UInt32), mode(Target), mirror(Target), origin(Target)

        var name: String {
            switch self {
            case .retire: return "retire"
            case .mode: return "mode"
            case .mirror: return "mirror"
            case .origin: return "origin"
            }
        }

        var id: UInt32 {
            switch self {
            case .retire(let id): return id
            case .mode(let target), .mirror(let target), .origin(let target): return target.id
            }
        }
    }

    /// Only a complete layout can be committed. The enablement transaction is
    /// separate so that a failed mode change cannot roll back a usable output.
    func commit(retiring: [UInt32], stage: (Step) -> CGError?,
                commit: () -> CGError, cancel: () -> Void) -> Bool {
        func apply(_ step: Step) -> Bool {
            let result = stage(step)
            guard result == .success else {
                if let result {
                    Self.logger.error("Restore \(step.name, privacy: .public) failed for display \(step.id), code \(result.rawValue)")
                }
                cancel()
                return false
            }
            return true
        }
        for id in retiring {
            guard apply(.retire(id)) else { return false }
        }
        for target in targets {
            guard apply(.mode(target)) else { return false }
        }
        for target in targets {
            guard apply(.mirror(target)) else { return false }
            if target.mirror == 0, !apply(.origin(target)) { return false }
        }
        let result = commit()
        guard result == .success else {
            Self.logger.error("Restored layout commit failed, code \(result.rawValue)")
            return false
        }
        return true
    }

    private static let logger = Logger(subsystem: "app.aiomni.awakepet", category: "display-recovery")

    func apply(retiring: [UInt32]) -> Self? {
        var configuration: CGDisplayConfigRef?
        let result = CGBeginDisplayConfiguration(&configuration)
        guard result == .success, let configuration else {
            Self.logger.error("Begin restored layout failed, code \(result.rawValue)")
            return nil
        }
        var applied = self
        let committed = commit(retiring: retiring, stage: { step in
            let id = step.id
            switch step {
            case .mode(let target):
                let saved = target.saved
                let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
                let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
                let matching = modes.filter {
                    $0.width == saved.width && $0.height == saved.height &&
                    $0.pixelWidth == saved.pixelWidth && $0.pixelHeight == saved.pixelHeight
                }
                guard let mode = matching.first(where: { $0.ioDisplayModeID == saved.modeID }) ?? matching.first else {
                    Self.logger.error("Saved display mode unavailable for display \(id)")
                    return nil
                }
                // A reconnected display may assign a different ID to an
                // equivalent mode. Verify the actual mode chosen for this commit.
                applied.selectedModes[id] = mode.ioDisplayModeID
                return CGConfigureDisplayWithDisplayMode(configuration, id, mode, nil)
            case .mirror(let target):
                if target.mirror == 0 && CGDisplayMirrorsDisplay(id) == 0 { return .success }
                return CGConfigureDisplayMirrorOfDisplay(configuration, id, target.mirror)
            case .origin(let target):
                return CGConfigureDisplayOrigin(configuration, id, target.x, target.y)
            case .retire:
                return APConfigureDisplayEnabled(configuration, id, false)
            }
        }, commit: { CGCompleteDisplayConfiguration(configuration, .forSession) },
           cancel: { CGCancelDisplayConfiguration(configuration) })
        return committed ? applied : nil
    }

    func matches(mainID: UInt32, online: Set<UInt32>, active: (UInt32) -> Bool,
                 snapshot: (UInt32) -> BlackoutDisplay?) -> Bool {
        guard primary == mainID else { return false }
        return targets.allSatisfy { target in
            guard online.contains(target.id), active(target.mirror == 0 ? target.id : target.mirror),
                  let actual = snapshot(target.id) else { return false }
            return actual.modeID == (selectedModes[target.id] ?? target.saved.modeID) && target.matches(actual)
        }
    }

    struct Readback {
        private(set) var consecutive = 0
        mutating func observe(_ matches: Bool) -> Bool {
            consecutive = matches ? consecutive + 1 : 0
            return consecutive >= 3
        }
    }
}
