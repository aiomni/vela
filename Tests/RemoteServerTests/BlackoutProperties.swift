import ApplicationServices
import Foundation
import XCTest
@testable import RemoteCore
@testable import RemoteRTC
@testable import RemoteServer

final class BlackoutProperties: XCTestCase {
    @MainActor
    func testIdlePrivacyScreenRearmsAcrossWakeCyclesAndKeepsProtectionOnFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let markers = ["authentication-requested", "authentication-presented", "authentication-ready", "authentication-idle"]
        let session = ["layout.json", "lease", "active", "committed"]
        for name in session { try Data().write(to: directory.appendingPathComponent(name)) }
        for delay in [0, 1, 29, 30] {
            for canListen in [false, true] {
                for accepted in [false, true] {
                    for name in markers { try Data().write(to: directory.appendingPathComponent(name)) }
                    var polls = 0, commits = 0
                    let success = canListen && accepted && delay < 30
                    do {
                        try await PhysicalDisplayWatchdog.rearmAfterIdle(in: directory, observeInput: { canListen },
                            disconnect: { commits += 1; return accepted }, isolated: { polls >= delay },
                            pause: { polls += 1 })
                        XCTAssertTrue(success)
                    } catch { XCTAssertFalse(success) }
                    XCTAssertEqual(commits, canListen ? 1 : 0)
                    let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
                    XCTAssertEqual(remaining, Set(success ? session : session + markers))
                }
            }
        }
    }

    func testProtectedRecoveryForEverySessionAndOutputState() {
        let flags = [false, true]
        for (available, console, loggedIn, locked) in flags.flatMap({ a in
            flags.flatMap { b in flags.flatMap { c in flags.map { (a, b, c, $0) } } }
        }) {
            let session = DesktopSessionSnapshot(available: available, onConsole: console, loginDone: loggedIn, locked: locked)
            for offline in flags {
                for layoutOnly in flags {
                    let restored = BlackoutLayout.companionRecoveryAllowsRestore(
                        session, hasOfflineOutputs: offline, visibleLayoutOnly: layoutOnly)
                    let context = "\(session), offline=\(offline), layoutOnly=\(layoutOnly)"
                    if !available {
                        XCTAssertFalse(restored, context)
                    } else if locked || !console {
                        XCTAssertTrue(restored, context)
                    } else {
                        XCTAssertEqual(restored, layoutOnly && !offline, context)
                    }
                }
            }
            for suspended in flags {
                let grace = RemoteHostService.lockScreenDisplayGrace(session, suspended: suspended)
                XCTAssertEqual(grace, available && console && loggedIn && locked && !suspended ? 15 : nil,
                               "\(session), suspended=\(suspended)")
            }
        }
    }

    func testRestorationRespondsOnlyToUnmarkedHardwareAfterCommit() throws {
        let observedTypes: [CGEventType] = [
            .keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .scrollWheel, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        ]
        for type in observedTypes {
            for pid: Int64 in [0, 1, 123] {
                for marker: Int64 in [0, 42, 0x41575045545243] {
                    let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
                    source.userData = marker
                    let event = try XCTUnwrap(CGEvent(source: source))
                    event.type = type
                    event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
                    event.setIntegerValueField(.eventSourceUserData, value: marker)
                    XCTAssertFalse(PhysicalDisplayWatchdog.isRestoreInput(event, isActive: false))
                    XCTAssertEqual(PhysicalDisplayWatchdog.isRestoreInput(event, isActive: true),
                                   pid == 0 && marker != 0x41575045545243, "\(type), pid=\(pid), marker=\(marker)")
                }
            }
        }
    }

    func testPrivacyPresentationHasABoundedPreparationAndRequiresStableTopologyAfterward() {
        for tick in Array(0...100) + [200, 600, 1000] {
            let seconds = Double(tick) / 10
            for expected in [false, true] {
                XCTAssertEqual(PhysicalDisplayWatchdog.authenticationTopologyIsValid(
                    presented: false, expectedTopology: expected, preparationSeconds: seconds), tick < 80, "tick \(tick)")
                XCTAssertEqual(PhysicalDisplayWatchdog.authenticationTopologyIsValid(
                    presented: true, expectedTopology: expected, preparationSeconds: seconds), expected, "tick \(tick)")
            }
        }
    }

    func testRecoveryRecordsPreserveOriginalGeometryAndPrivacyMirrorOwnership() throws {
        for count in 1...6 {
            let displays = (1...count).map { (id: Int) -> [String: Any] in
                let originX = -1440 * (id - 1)
                let originY = -80 * id
                let rotation = id * 90 % 360
                return ["id": UInt32(id), "vendor": 1, "model": 2, "serial": id, "x": originX,
                        "y": originY, "width": 1440, "height": 900, "pixelWidth": 2880, "pixelHeight": 1800,
                        "modeID": id * 2, "mirror": id.isMultiple(of: 2) ? 1 : 0, "rotation": rotation]
            }
            for ordered in [displays, Array(displays.reversed())] {
                for shared in [false, true] {
                    let replacements = Dictionary(uniqueKeysWithValues: (1...count).map { (UInt32($0), UInt32($0 + 100)) })
                    var raw: [String: Any] = ["owner": 123, "virtualID": 101, "mainID": 1, "displays": ordered,
                                              "replacements": replacements.sorted(by: { $0.key < $1.key }).flatMap { [$0.key, $0.value] },
                                              "localAuthentication": true]
                    if shared {
                        raw["authenticationDisplay"] = displays[0].merging(["id": 200]) { _, new in new }
                    } else {
                        raw["authenticationDisplays"] = displays.enumerated().flatMap { index, display -> [Any] in
                            [index + 1, display.merging(["id": 200 + index]) { _, new in new }]
                        }
                    }
                    let layout = try JSONDecoder().decode(BlackoutLayout.self, from: JSONSerialization.data(withJSONObject: raw))
                    let decoded = try JSONDecoder().decode(BlackoutLayout.self, from: JSONEncoder().encode(layout))
                    let context = "\(count) outputs, shared=\(shared)"
                    XCTAssertNil(decoded.hotCorner, context)
                    let region = CGRect(x: -1440, y: -80, width: 24, height: 24)
                    raw["hotCorner"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(region))
                    let cornerLayout = try JSONDecoder().decode(BlackoutLayout.self, from: JSONSerialization.data(withJSONObject: raw))
                    XCTAssertEqual(cornerLayout.hotCorner, region, context)
                    XCTAssertEqual(decoded.mainID, 1, context)
                    XCTAssertEqual(decoded.replacements, replacements, context)
                    XCTAssertEqual(Set(decoded.authenticationMirrors.keys), Set(replacements.keys), context)
                    XCTAssertTrue(Set(decoded.authenticationMirrors.values).isDisjoint(with: replacements.values), context)
                    XCTAssertTrue(decoded.requiresCompanionLock(showDesktop: false), context)
                    XCTAssertFalse(decoded.requiresCompanionLock(showDesktop: true), context)
                    for display in decoded.displays {
                        let id = Int(display.id)
                        XCTAssertEqual(display.x, Int32(-1440 * (id - 1)), context)
                        XCTAssertEqual(display.y, Int32(-80 * id), context)
                        XCTAssertEqual(display.rotation, Double(id * 90 % 360), context)
                        XCTAssertEqual(display.mirror, id.isMultiple(of: 2) ? 1 : 0, context)
                        XCTAssertEqual(display.modeID, Int32(id * 2), context)
                        XCTAssertEqual(decoded.authenticationMirrors[display.id], UInt32(shared ? 200 : 199 + id), context)
                    }
                }
            }
        }
    }

    func testConcurrentRecoveryMakesOneLockClaimPerSession() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for contenders in [2, 3, 8, 16, 32] {
            let directory = root.appendingPathComponent(String(contenders))
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let accepted = await withTaskGroup(of: Bool.self, returning: Int.self) { group in
                for _ in 0..<contenders {
                    group.addTask { BlackoutLayout.claimSystemLockRequest(in: directory) }
                }
                return await group.reduce(0) { total, claimed in total + (claimed ? 1 : 0) }
            }
            XCTAssertEqual(accepted, 1, "\(contenders) contenders")
            XCTAssertFalse(BlackoutLayout.claimSystemLockRequest(in: directory))
        }
    }

    func testPhysicalModesPreserveScaleAndPrivacyModesStayWithinRemoteBudget() throws {
        let widths = [640, 962, 1080, 1440, 1920, 1922, 2056, 2560, 3840, 5120, 7680]
        let heights = [640, 900, 1080, 1328, 1440, 2160, 3840, 5120]
        for width in widths {
            for height in heights {
                for scale in [1, 2] {
                    let mode = PhysicalDisplaySnapshot.replacementMode(
                        width: width, height: height, pixelWidth: width * scale, pixelHeight: height * scale)
                    let context = "\(width)x\(height) at \(scale)x"
                    XCTAssertEqual(mode.logicalWidth, width, context)
                    XCTAssertEqual(mode.logicalHeight, height, context)
                    XCTAssertEqual(mode.width, width * scale, context)
                    XCTAssertEqual(mode.height, height * scale, context)
                    XCTAssertEqual(mode.hiDPI, scale == 2, context)
                    if max(mode.width, mode.height) > 3840 || mode.width * mode.height > 3840 * 2160 {
                        XCTAssertThrowsError(try mode.validate(), context)
                    }
                }
                let privacy = PhysicalDisplaySnapshot.privacyMode(width: width, height: height)
                let rotated = PhysicalDisplaySnapshot.privacyMode(width: height, height: width)
                XCTAssertNoThrow(try privacy.validate(), "privacy \(width)x\(height)")
                XCTAssertTrue(privacy.hiDPI)
                XCTAssertEqual(privacy.width, rotated.height)
                XCTAssertEqual(privacy.height, rotated.width)
                XCTAssertLessThanOrEqual(privacy.logicalWidth, width)
                XCTAssertLessThanOrEqual(privacy.logicalHeight, height)
                if max(width, height) <= 1920 && width * height <= 1920 * 1080 {
                    XCTAssertEqual(privacy.logicalWidth, width)
                    XCTAssertEqual(privacy.logicalHeight, height)
                }
            }
        }
    }

    func testWindowGeometryIsInvariantUnderDesktopTranslationAndRoundtripsAtOriginalSize() {
        for width: CGFloat in [640, 1024, 2056, 5120] {
            let left = CGRect(x: -width, y: -80, width: width, height: 900)
            let main = CGRect(x: 0, y: 0, width: width, height: 900)
            let screens: [UInt32: CGRect] = [10: left, 40: main]
            for (id, source) in screens {
                for inset: CGFloat in [10, 50, width / 4] {
                    let window = CGRect(x: source.minX + inset, y: source.minY + 50, width: width / 2, height: 600)
                    XCTAssertEqual(CompanionWindowLayout.screen(for: window, in: screens), id)
                    for shift: CGFloat in [-17_000, -13, 0, 3000] {
                        let target = source.offsetBy(dx: shift, dy: -shift)
                        let placed = CompanionWindowLayout.translatedFrame(window, from: source, to: target)
                        XCTAssertEqual(placed, window.offsetBy(dx: shift, dy: -shift))
                        XCTAssertEqual(CompanionWindowLayout.translatedFrame(placed, from: target, to: source), window)
                        XCTAssertEqual(CompanionWindowLayout.screen(for: placed, in: screens.mapValues {
                            $0.offsetBy(dx: shift, dy: -shift)
                        }), id)
                    }
                    let narrow = CGRect(x: 110, y: -100, width: width / 4, height: 900)
                    let placed = CompanionWindowLayout.translatedFrame(window, from: source, to: narrow)
                    XCTAssertEqual(placed.minX, narrow.minX)
                    XCTAssertEqual(placed.maxX, narrow.maxX, accuracy: 0.00001)
                    XCTAssertEqual(placed.minY - narrow.minY, 50)
                    XCTAssertEqual(placed.height, window.height)
                }
            }
        }
    }

    func testInventoryUsesWindowIDsForIdenticalFramesAcrossSpacesAndOwners() {
        let sameFrame = CGRect(x: 20, y: 40, width: 480, height: 300)
        let left = CGRect(x: -1024, y: -80, width: 1024, height: 768)
        let main = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let screens: [UInt32: CGRect] = [10: left, 20: main]
        let owners = [getpid() + 1, getpid() + 2]
        for count: UInt32 in [4, 8, 16, 32] {
            let eligible = Set((1...count).filter { !$0.isMultiple(of: 5) || $0.isMultiple(of: 3) })
            let rows = (1...count).map { id in
                [kCGWindowNumber as String: id,
                 kCGWindowOwnerPID as String: owners[Int(id) % owners.count],
                 kCGWindowBounds as String: sameFrame.dictionaryRepresentation,
                 kCGWindowLayer as String: 0,
                 kCGWindowIsOnscreen as String: id.isMultiple(of: 3)] as [String: Any]
            }
            for order in [rows, Array(rows.reversed())] {
                let (saved, visible) = CompanionWindowLayout.inventory(order, screens: screens, regular: Set(owners),
                                                                        presentations: [:]) { id in
                    (!id.isMultiple(of: 5), id.isMultiple(of: 2) ? 10 : 20)
                }
                XCTAssertEqual(saved.count, eligible.count)
                XCTAssertEqual(Set(saved.map(\.number)), eligible)
                XCTAssertEqual(visible, eligible.filter { $0.isMultiple(of: 3) }.count)
                for window in saved {
                    let id: UInt32 = window.number.isMultiple(of: 2) ? 10 : 20
                    XCTAssertEqual(window.displayID, id)
                    let display = screens[id]!
                    XCTAssertEqual(window.frame, sameFrame.offsetBy(dx: display.minX, dy: display.minY))
                }
            }
        }
    }

    func testCountdownRefreshPreservesEachWindowAcrossPartialCaptures() async {
        enum Observation: CaseIterable { case absent, row, handle }
        let observations = Observation.allCases
        let triples = observations.flatMap { a in observations.flatMap { b in observations.map { [a, b, $0] } } }
        let element = AXUIElementCreateApplication(getpid())
        let screens: [UInt32: CGRect] = [1: CGRect(x: -1024, y: 0, width: 1024, height: 768),
                                          2: CGRect(x: 0, y: 0, width: 1024, height: 768)]
        func snapshot(_ states: [Observation], display: UInt32) -> CompanionWindowLayout {
            let screen = screens[display]!
            let frame = CGRect(x: screen.minX + 20, y: 40, width: 500, height: display == 1 ? 400 : 320)
            var rows: [CompanionWindowLayout.VisibleWindow] = []
            var handles: [CompanionWindowLayout.Window] = []
            for (index, state) in states.enumerated() where state != .absent {
                let id = UInt32(index + 1)
                rows.append(.init(number: id, owner: getpid(), displayID: display, frame: frame))
                if state == .handle { handles.append(.init(element: element, number: id, displayID: display, frame: frame)) }
            }
            return .init(screens: screens, windows: handles, visibleWindows: rows, visibleCount: rows.count,
                         captureTimedOut: false, initialWindowCount: rows.count)
        }
        for early in triples {
            let first = snapshot(early, display: 1)
            for late in triples {
                let last = snapshot(late, display: 2)
                let merged = await first.refreshed(with: last)
                let context = "early=\(early), late=\(late)"
                XCTAssertEqual(merged.initialWindowCount, first.visibleWindows.count, context)
                let pending = merged.pendingVisibleWindows().map(\.number)
                for index in early.indices {
                    let id = UInt32(index + 1)
                    let expected = (late[index] == .absent ? first : last).visibleWindows.first { $0.number == id }
                    let rows = merged.visibleWindows.filter { $0.number == id }
                    let handles = merged.windows.filter { $0.number == id }
                    let hasHandle = [early[index], late[index]].contains(.handle)
                    XCTAssertEqual(rows.count, expected == nil ? 0 : 1, context)
                    XCTAssertEqual(rows.first?.frame, expected?.frame, context)
                    XCTAssertEqual(rows.first?.displayID, expected?.displayID, context)
                    XCTAssertEqual(handles.count, hasHandle ? 1 : 0, context)
                    XCTAssertEqual(handles.first?.frame, hasHandle ? expected?.frame : nil, context)
                    XCTAssertEqual(handles.first?.displayID, hasHandle ? expected?.displayID : nil, context)
                    XCTAssertEqual(pending.contains(id), expected != nil && !hasHandle, context)
                }
            }
        }
    }

    func testInactiveSpacesKeepFullscreenAndTiledWindowsOnTheirOwnDisplay() {
        for count in 1...5 {
            var byUUID: [String: UInt32] = [:]
            var entries: [[String: Any]] = []
            for display in 1...count {
                let uuid = "display-\(display)"
                byUUID[uuid] = UInt32(display)
                let spaces = (0...3).map { tileCount -> [String: Any] in
                    let space = display * 10 + tileCount
                    let tiles = (0..<tileCount).map { ["fs_wid": UInt32(space * 10 + $0)] }
                    return ["ManagedSpaceID": UInt64(space), "TileLayoutManager": ["TileSpaces": tiles]]
                }
                entries.append(["Display Identifier": uuid, "Spaces": spaces])
            }
            for order in [entries, Array(entries.reversed())] {
                let snapshot = CompanionWindowSpaces(entries: order, byUUID: byUUID)
                XCTAssertFalse(snapshot.membership(in: []).hasSpace)
                for display in 1...count {
                    let first = UInt64(display * 10)
                    for tiles in 0...3 {
                        let space = first + UInt64(tiles)
                        XCTAssertEqual(snapshot.membership(in: [space, first]).display, UInt32(display))
                        if count > 1 {
                            let other = UInt64((display % count + 1) * 10)
                            XCTAssertNil(snapshot.membership(in: [space, other]).display)
                        }
                        for index in 0..<tiles {
                            let id = UInt32(space * 10) + UInt32(index)
                            XCTAssertEqual(snapshot.presentations[id], tiles == 1 ? .fullscreen : .tiled,
                                           "display=\(display), space=\(space), window=\(id)")
                        }
                    }
                }
            }
        }
    }

    func testMissionControlThumbnailCoordinatesAndBlankDropArea() throws {
        let strip = CGRect(x: -2560, y: 0, width: 2560, height: 146)
        let centered = [-1472, -1280, -1088].map { CGRect(x: CGFloat($0), y: 77.5, width: 190, height: 129) }
        let expected = centered.map { $0.offsetBy(dx: -95, dy: -64.5) }
        for reported in [centered, expected] {
            let frames = try XCTUnwrap(CompanionMissionControl.thumbnailFrames(reported, strip: strip))
            XCTAssertEqual(frames, expected)
            let drop = CGPoint(x: try XCTUnwrap(frames.last).maxX + 35, y: 77.5)
            XCTAssertTrue(strip.contains(drop))
            XCTAssertFalse(frames.contains { $0.contains(drop) })
        }
        XCTAssertNil(CompanionMissionControl.thumbnailFrames(Array(centered.reversed()), strip: strip))
        XCTAssertNil(CompanionMissionControl.thumbnailFrames([centered[0]], strip: strip))
    }

    @MainActor
    func testPhysicalReturnAcceptsRetiredDisplayIDsMissingFromWindowServer() throws {
        let online = try XCTUnwrap(BlackoutLayout.onlineDisplays())
        guard !online.isEmpty else { throw XCTSkip("Requires an attached display.") }
        let snapshot = try PhysicalDisplaySnapshot()
        let sources = Set(snapshot.desktopBounds.keys)
        let retired = UInt32.max - 1
        XCTAssertFalse(online.contains(retired))
        XCTAssertNotNil(snapshot.restoredPhysicalTargets(for: sources, afterRetiring: [retired]))
        XCTAssertNil(snapshot.restoredPhysicalTargets(for: sources, afterRetiring: Set(online)))
    }

    func testPhysicalReturnKeepsWindowedAndStandaloneFullscreenWindowsOnTheirOriginalScreens() throws {
        for count in 2...4 {
            let sources = (1...count).map(UInt32.init)
            let screens = Dictionary(uniqueKeysWithValues: sources.map { id in
                (id, CGRect(x: -1200 * Int(id - 1), y: 0, width: 1200, height: 900))
            })
            let targets = Dictionary(uniqueKeysWithValues: sources.map { ($0, $0 + 30) })
            let retired = Set(sources.map { $0 + 100 })
            let byUUID = Dictionary(uniqueKeysWithValues: sources.map { ("display-\($0)", $0) })
            // Inactive fullscreen bounds can point at the primary or fall outside all displays.
            let entries: [[String: Any]] = sources.map { id in
                let spaces: [[String: Any]] = (0..<4).map { index in
                    let number = id * 10 + UInt32(index)
                    return ["ManagedSpaceID": UInt64(number), "TileLayoutManager": ["TileSpaces": [["fs_wid": number]]]]
                }
                return ["Display Identifier": "display-\(id)", "Spaces": spaces]
            }
            let owner = getpid() + 1
            for order in [entries, Array(entries.reversed())] {
                let spaces = CompanionWindowSpaces(entries: order, byUUID: byUUID)
                let ids = spaces.presentations.keys.sorted()
                let rows: [[String: Any]] = ids.map { number in
                    let frame = number.isMultiple(of: 2) ? screens[1]! : screens[1]!.offsetBy(dx: 10000, dy: 0)
                    return [kCGWindowNumber as String: number, kCGWindowOwnerPID as String: owner, kCGWindowLayer as String: 0,
                     kCGWindowBounds as String: frame.dictionaryRepresentation, kCGWindowIsOnscreen as String: false]
                }
                let (saved, visible) = CompanionWindowLayout.inventory(rows, screens: screens, regular: [owner],
                    presentations: spaces.presentations, membershipForWindow: spaces.membership)
                let extra = CompanionWindowLayout.VisibleWindow(number: 1000, owner: owner, displayID: 1,
                                                                frame: screens[1]!, presentation: .tiled)
                let windowed = CompanionWindowLayout.VisibleWindow(number: 1001, owner: owner, displayID: 2,
                                                                   frame: screens[2]!)
                let capture = CompanionWindowLayout(screens: screens, windows: [], visibleWindows: saved + [extra, windowed],
                    visibleCount: visible, captureTimedOut: true, initialWindowCount: saved.count + 2)
                let plan = try XCTUnwrap(capture.recoverableWindows(on: Set(sources)))
                XCTAssertEqual(plan.visibleWindows.count, count * 4 + 1)
                XCTAssertEqual(plan.visibleWindows.first { $0.number == 1001 }?.displayID, 2)
                XCTAssertFalse(plan.visibleWindows.contains { $0.number == 1000 })
                for window in plan.visibleWindows where window.presentation == .fullscreen {
                    XCTAssertEqual(targets[window.displayID], window.number / 10 + 30)
                    XCTAssertEqual(window.frame, screens[window.number / 10])
                }
                let active = Dictionary(uniqueKeysWithValues: sources.map { (targets[$0]!, screens[$0]!) })
                for online in [Set(active.keys), Set(active.keys).union([retired.first!])] {
                    XCTAssertEqual(plan.physicalReturnReady(targets: targets, retired: retired,
                        isOnline: online.contains, activeBounds: { active[$0] }), online.isDisjoint(with: retired))
                }
                XCTAssertFalse(plan.physicalReturnReady(targets: targets, retired: retired, isOnline: { _ in false },
                    activeBounds: { active[$0]?.offsetBy(dx: 1, dy: 0) }))
                let retry = try XCTUnwrap(plan.selecting([12, 22]))
                XCTAssertEqual(Set(retry.visibleWindows.map(\.number)), [12, 22])
                XCTAssertEqual(Set(retry.visibleWindows.map(\.displayID)), [1, 2])
            }
        }
    }
}
