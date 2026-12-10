import AppKit
import Darwin
import Foundation

/// WindowServer bounds on an inactive desktop can be expressed on a different
/// display. Read Space ownership and ordering independently of apparent window geometry.
struct CompanionWindowSpaces {
    enum Presentation { case windowed, fullscreen, tiled }
    private typealias Connection = @convention(c) () -> Int32
    private typealias Displays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias Membership = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private struct API {
        let connection: Connection
        let displays: Displays
        let membership: Membership
    }
    private static let api: API? = {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        guard let framework = dlopen(path, RTLD_LAZY),
              let connection = dlsym(framework, "SLSMainConnectionID"),
              let displays = dlsym(framework, "SLSCopyManagedDisplaySpaces"),
              let membership = dlsym(framework, "SLSCopySpacesForWindows") else { return nil }
        return API(connection: unsafeBitCast(connection, to: Connection.self),
                   displays: unsafeBitCast(displays, to: Displays.self),
                   membership: unsafeBitCast(membership, to: Membership.self))
    }()

    private var displays: [UInt64: CGDirectDisplayID] = [:]
    private(set) var orderedSpaces: [CGDirectDisplayID: [UInt64]] = [:]
    private(set) var tileSpaces: [CGWindowID: UInt64] = [:]
    private var tileDisplays: [CGWindowID: CGDirectDisplayID] = [:]
    private(set) var presentations: [CGWindowID: Presentation] = [:]
    init(ids: [CGDirectDisplayID]) {
        guard let api = Self.api, let entries = api.displays(api.connection())?.takeRetainedValue() as? [[String: Any]] else {
            self.init(entries: [], byUUID: [:])
            return
        }
        var byUUID: [String: CGDirectDisplayID] = [:]
        for id in ids {
            if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
                byUUID[CFUUIDCreateString(nil, uuid) as String] = id
            }
        }
        self.init(entries: entries, byUUID: byUUID)
    }

    init(entries: [[String: Any]], byUUID: [String: CGDirectDisplayID]) {
        for entry in entries {
            guard let spaces = entry["Spaces"] as? [[String: Any]] else { continue }
            for space in spaces {
                if let key = space["ManagedSpaceID"] as? UInt64, let uuid = entry["Display Identifier"] as? String {
                    if let display = byUUID[uuid] {
                        displays[key] = display
                        orderedSpaces[display, default: []].append(key)
                    }
                }
                guard let layout = space["TileLayoutManager"] as? [String: Any],
                      let tiles = layout["TileSpaces"] as? [[String: Any]] else { continue }
                for tile in tiles {
                    if let id = tile["fs_wid"] as? CGWindowID {
                        tileSpaces[id] = space["ManagedSpaceID"] as? UInt64
                        if let uuid = entry["Display Identifier"] as? String { tileDisplays[id] = byUUID[uuid] }
                        presentations[id] = tiles.count == 1 ? .fullscreen : .tiled
                    }
                }
            }
        }
    }

    func fullscreenDisplay(_ number: CGWindowID) -> CGDirectDisplayID? {
        presentations[number] == .fullscreen ? tileDisplays[number] : nil
    }

    func membership(_ number: CGWindowID) -> (hasSpace: Bool, display: CGDirectDisplayID?)? {
        // A fullscreen tile explicitly names its window even on an inactive desktop.
        if let display = tileDisplays[number] { return (true, display) }
        guard let api = Self.api, let spaces = api.membership(api.connection(), 7, [number] as CFArray)?
            .takeRetainedValue() as? [UInt64] else { return nil }
        return membership(in: spaces)
    }

    func membership(in spaces: [UInt64]) -> (hasSpace: Bool, display: CGDirectDisplayID?) {
        let mapped = Set(spaces.compactMap { displays[$0] })
        return (!spaces.isEmpty, mapped.count == 1 ? mapped.first : nil)
    }
}
