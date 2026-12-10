import AppKit
import ApplicationServices
import Darwin
import Foundation
import RemoteRTC

/// Window references stay in memory and are only used on the accessibility queue.
public struct CompanionWindowLayout: @unchecked Sendable {
    private typealias AXWindowNumber = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    struct VisibleWindow {
        let number: CGWindowID
        let owner: pid_t
        let displayID: CGDirectDisplayID
        let frame: CGRect
        var presentation: CompanionWindowSpaces.Presentation = .windowed
    }

    struct Window {
        let element: AXUIElement
        let number: CGWindowID?
        let displayID: CGDirectDisplayID
        let frame: CGRect
        var alternateLookupOwner: pid_t? = nil
        var presentation: CompanionWindowSpaces.Presentation = .windowed

        func matches(_ other: Self) -> Bool {
            if let number, let otherNumber = other.number { return number == otherNumber }
            return CFEqual(element, other.element)
        }
    }

    private struct Candidate {
        let element: AXUIElement
        let number: CGWindowID?
        let isAlternate: Bool
    }

    private struct WindowLookup {
        var candidates: [Candidate] = []
        var listStatus: AXError?
        var mainStatus: AXError?
        var focusedStatus: AXError?
        var listed = 0

        var diagnostic: String {
            let list = listStatus.map { String($0.rawValue) } ?? "-"
            let main = mainStatus.map { String($0.rawValue) } ?? "-"
            let focused = focusedStatus.map { String($0.rawValue) } ?? "-"
            return "list=\(list),listed=\(listed),main=\(main),focused=\(focused),identified=\(candidates.compactMap(\.number).count)"
        }
    }

    struct PlacementResult {
        let saved: Int
        let resolvedAfterSwitch: Int
        let unresolved: Int
        let placed: Int
        let retryable: Set<CGWindowID>
        let interrupted: Bool
        let placementDetails: String
        let alternateLookupOwners: String
        let unresolvedLookups: String
    }

    private static let queue = DispatchQueue(label: "app.aiomni.awakepet.companion-window-layout", qos: .userInitiated)
    // Accessibility does not publish a window-number attribute. Keep a
    // geometry fallback for systems without this optional identity lookup.
    private static let windowNumber: AXWindowNumber? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
        guard let framework = dlopen(path, RTLD_LAZY), let symbol = dlsym(framework, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: AXWindowNumber.self)
    }()
    let screens: [CGDirectDisplayID: CGRect]
    let windows: [Window]
    let visibleWindows: [VisibleWindow]
    let visibleCount: Int
    let captureTimedOut: Bool
    let initialWindowCount: Int

    static func capture(screens: [CGDirectDisplayID: CGRect]) async -> Self? {
        guard AXIsProcessTrusted() else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: captureVisibleWindows(screens: screens)) }
        }
    }

    private static func captureVisibleWindows(screens: [CGDirectDisplayID: CGRect]) -> Self? {
        guard desktopIsAvailable,
              let allWindows = CGWindowListCopyWindowInfo(.excludeDesktopElements,
                                                       kCGNullWindowID) as? [[String: Any]] else { return nil }
        let spaces = CompanionWindowSpaces(ids: Array(screens.keys))
        let regular = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
        let (rows, visibleCount) = inventory(allWindows, screens: screens, regular: regular,
                                             presentations: spaces.presentations, membershipForWindow: spaces.membership)

        // Save all identities and geometry before making any synchronous AX calls.
        // An app can expose a handle only after the display transition.
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        let byOwner = Dictionary(grouping: rows, by: \.owner)
        var windows: [Window] = []
        for (pid, records) in byOwner.sorted(by: { $0.key < $1.key }) {
            let mayRead = { ProcessInfo.processInfo.systemUptime < deadline && desktopIsAvailable }
            guard mayRead() else { break }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
            let byNumber = Dictionary(uniqueKeysWithValues: records.map { ($0.number, $0) })
            let lookup = lookupWindows(app, expected: Set(byNumber.keys), timeout: 0.12, mayRead: mayRead)
            // Only infer a missing AX number from an unambiguous pair within one owner.
            let unidentified = lookup.candidates.filter { $0.number == nil }.compactMap { candidate in
                frame(of: candidate.element).map { (candidate, $0) }
            }
            var matched = Set<CGWindowID>()
            for candidate in lookup.candidates {
                guard mayRead() else { break }
                let record: VisibleWindow?
                if let number = candidate.number {
                    record = byNumber[number]
                } else if let candidateFrame = unidentified.first(where: { CFEqual($0.0.element, candidate.element) })?.1,
                          unidentified.filter({ framesMatch($0.1, candidateFrame) }).count == 1 {
                    let possible = records.filter { framesMatch($0.frame, candidateFrame) }
                    record = possible.count == 1 ? possible[0] : nil
                } else { record = nil }
                guard let record, matched.insert(record.number).inserted else { continue }
                windows.append(.init(element: candidate.element, number: record.number, displayID: record.displayID,
                                     frame: record.frame, alternateLookupOwner: candidate.isAlternate ? pid : nil,
                                     presentation: record.presentation))
            }
        }
        return Self(screens: screens, windows: windows, visibleWindows: rows, visibleCount: visibleCount,
                    captureTimedOut: ProcessInfo.processInfo.systemUptime >= deadline, initialWindowCount: rows.count)
    }

    static func inventory(_ allWindows: [[String: Any]], screens: [CGDirectDisplayID: CGRect], regular: Set<pid_t>,
                          presentations: [CGWindowID: CompanionWindowSpaces.Presentation],
                          membershipForWindow: (CGWindowID) -> (hasSpace: Bool, display: CGDirectDisplayID?)?)
        -> ([VisibleWindow], Int) {
        var rows: [VisibleWindow] = []
        var visibleCount = 0
        for info in allWindows {
            guard let owner = info[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
                  info[kCGWindowLayer as String] as? Int == 0,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), !frame.isEmpty else { continue }
            let visible = info[kCGWindowIsOnscreen as String] as? Bool == true
            guard visible || regular.contains(owner) else { continue }
            let membership = membershipForWindow(number)
            // Offscreen backing surfaces that belong to no desktop are not app windows.
            guard visible || membership?.hasSpace != false else { continue }
            let geometric = screen(for: frame, in: screens)
            guard geometric != nil || presentations[number] == .fullscreen else { continue }
            guard let display = membership?.display ?? geometric, let source = screens[display] else { continue }
            var original = frame
            if geometric == nil {
                original = source
            } else if !source.intersects(frame), let geometric, let other = screens[geometric] {
                original = frame.offsetBy(dx: source.minX - other.minX, dy: source.minY - other.minY)
            }
            rows.append(.init(number: number, owner: owner, displayID: display, frame: original,
                              presentation: presentations[number] ?? .windowed))
            if visible { visibleCount += 1 }
        }

        return (rows, visibleCount)
    }

    public func refreshed(with latest: Self?) async -> Self {
        guard let latest else { return self }
        guard latest.screens == screens else { return latest }
        return await withCheckedContinuation { continuation in
            Self.queue.async {
                // The late snapshot updates moved windows. Keep early
                // references for windows omitted by the dimmed desktop.
                let latestVisible = Dictionary(uniqueKeysWithValues: latest.visibleWindows.map { ($0.number, $0) })
                let earlyOnly = windows.compactMap { early -> Window? in
                    guard !latest.windows.contains(where: early.matches) else { return nil }
                    guard let number = early.number, let observed = latestVisible[number] else { return early }
                    return Window(element: early.element, number: number, displayID: observed.displayID,
                                  frame: observed.frame, alternateLookupOwner: early.alternateLookupOwner, presentation: observed.presentation)
                }
                let earlyVisible = visibleWindows.filter { latestVisible[$0.number] == nil }
                continuation.resume(returning: Self(screens: screens, windows: latest.windows + earlyOnly,
                    visibleWindows: latest.visibleWindows + earlyVisible,
                    visibleCount: max(visibleCount, latest.visibleCount),
                    captureTimedOut: captureTimedOut || latest.captureTimedOut, initialWindowCount: initialWindowCount))
            }
        }
    }

    static func matchingVisibleFrame(number: CGWindowID?, frame: CGRect, visibleFrames: [CGWindowID: CGRect]) -> CGRect? {
        if let number { return visibleFrames[number] }
        let matches = visibleFrames.values.filter { framesMatch($0, frame) }
        return matches.count == 1 ? matches[0] : nil
    }

    private struct Outcome {
        var position: [Int32] = []
        var size: [Int32] = []
        var fullscreen: [Int32] = []
        var select: [Int32] = []
        var reason = "not-processed"
        var lookup = ""
        var attemptedFullscreen = false
        var triedWindowMenu = false
    }

    func moveToReplacements(_ replacements: [CGDirectDisplayID: CGDirectDisplayID]) async -> PlacementResult {
        await placeWindows(on: replacements, retiredDisplays: Set(replacements.keys), physicalReturn: false,
                           cancellation: Progress(totalUnitCount: 1))
    }

    func recoverableWindows(on physical: Set<CGDirectDisplayID>) -> Self? {
        let rows = visibleWindows.filter { physical.contains($0.displayID) && $0.presentation != .tiled }
        return selecting(Set(rows.map(\.number)))
    }

    func selecting(_ numbers: Set<CGWindowID>) -> Self? {
        let rows = visibleWindows.filter { numbers.contains($0.number) }
        guard !rows.isEmpty else { return nil }
        return Self(screens: screens, windows: windows.filter { $0.number.map(numbers.contains) == true },
                    visibleWindows: rows, visibleCount: rows.count, captureTimedOut: captureTimedOut,
                    initialWindowCount: rows.count)
    }

    func physicalReturnReady(targets: [CGDirectDisplayID: CGDirectDisplayID], retired: Set<CGDirectDisplayID>,
                             isOnline: (CGDirectDisplayID) -> Bool, activeBounds: (CGDirectDisplayID) -> CGRect?) -> Bool {
        !retired.contains(where: isOnline) && targets.allSatisfy { source, target in
            guard let original = screens[source], let current = activeBounds(target) else { return false }
            return current == original
        }
    }

    func placeWindows(on targets: [CGDirectDisplayID: CGDirectDisplayID], retiredDisplays: Set<CGDirectDisplayID>,
                      physicalReturn: Bool, cancellation: Progress) async -> PlacementResult {
        await withCheckedContinuation { continuation in
            Self.queue.async {
                let ready = {
                    guard !cancellation.isCancelled, Self.desktopIsAvailable else { return false }
                    guard let online = BlackoutLayout.onlineDisplays(), !online.isEmpty else { return false }
                    if physicalReturn {
                        return physicalReturnReady(targets: targets, retired: retiredDisplays, isOnline: online.contains) { id in
                            guard CGDisplayIsActive(id) != 0, CGDisplayMirrorsDisplay(id) == 0 else { return nil }
                            return CGDisplayBounds(id)
                        }
                    }
                    return retiredDisplays.isDisjoint(with: online)
                }
                continuation.resume(returning: placeWindows(targets, physicalReturn: physicalReturn, ready: ready))
            }
        }
    }

    private func placeWindows(_ replacements: [CGDirectDisplayID: CGDirectDisplayID], physicalReturn: Bool,
                              ready: @escaping () -> Bool) -> PlacementResult {
        let records = visibleWindows.filter { replacements[$0.displayID] != nil }
        var handles = Dictionary(uniqueKeysWithValues: windows.compactMap { window in
            window.number.map { ($0, window) }
        })
        let captured = Set(handles.keys)
        var outcomes = Dictionary(uniqueKeysWithValues: records.map { ($0.number, Outcome()) })
        for delay in [0.0, 0.2, 0.55] {
            guard ready() else { break }
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let missing = records.filter { handles[$0.number] == nil }
            for (owner, rows) in Dictionary(grouping: missing, by: \.owner) {
                guard ready() else { break }
                let app = AXUIElementCreateApplication(owner)
                AXUIElementSetMessagingTimeout(app, 0.2)
                let expected = Set(rows.map(\.number))
                let deadline = ProcessInfo.processInfo.systemUptime + 0.8
                let lookup = Self.lookupWindows(app, expected: expected, timeout: 0.2, mayRead: {
                    ready() && ProcessInfo.processInfo.systemUptime < deadline
                })
                let candidates = Dictionary(uniqueKeysWithValues: lookup.candidates.compactMap { c in c.number.map { ($0, c) } })
                for row in rows {
                    if let c = candidates[row.number] {
                        handles[row.number] = Window(element: c.element, number: row.number, displayID: row.displayID,
                                                     frame: row.frame, alternateLookupOwner: c.isAlternate ? owner : nil,
                                                     presentation: row.presentation)
                    } else {
                        if outcomes[row.number]?.triedWindowMenu != true { outcomes[row.number]?.reason = "no-accessibility-window" }
                        outcomes[row.number]?.lookup = lookup.diagnostic
                    }
                }
            }
            let active = Self.activeScreens()
            for record in records {
                guard ready() else { break }
                let number = record.number
                guard let target = replacements[record.displayID], let source = screens[record.displayID],
                      let bounds = active[target] else {
                    outcomes[number]?.reason = "target-offline"
                    continue
                }
                let spaces = CompanionWindowSpaces(ids: Array(active.keys))
                // An inactive fullscreen Space can still name its owning display when
                // the single-window query temporarily omits the window's bounds.
                guard var outcome = outcomes[number], let observed = Self.windowServerFrame(number) ??
                    spaces.fullscreenDisplay(number).flatMap({ active[$0] }) else {
                    outcomes[number]?.reason = "window-closed"
                    continue
                }
                let actual = spaces.membership(number)?.display ?? Self.screen(for: observed, in: active)
                let desired = Self.translatedFrame(record.frame, from: source, to: bounds)
                let mayMove = { ready() && CGDisplayIsActive(target) != 0 && CGDisplayBounds(target) == bounds }
                if handles[number] == nil, actual != target || !Self.framesMatch(observed, desired) ||
                    (record.presentation == .fullscreen && spaces.presentations[number] == nil),
                   record.presentation != .tiled, !outcome.triedWindowMenu {
                    outcome.triedWindowMenu = true
                    let sameOwner = Set(records.lazy.filter { $0.owner == record.owner }.map(\.number))
                    if let element = Self.resolveFromWindowMenu(record, tracked: sameOwner, outcome: &outcome, maySelect: mayMove) {
                        handles[number] = Window(element: element, number: number, displayID: record.displayID,
                                                 frame: record.frame, alternateLookupOwner: record.owner, presentation: record.presentation)
                    }
                }
                guard let window = handles[number] else {
                    outcomes[number] = outcome
                    continue
                }
                let element = window.element
                var owner: pid_t = 0
                guard AXUIElementGetPid(element, &owner) == .success, owner == record.owner else {
                    handles.removeValue(forKey: number)
                    outcomes[number]?.reason = "window-unavailable"
                    continue
                }
                if let currentID = Self.identity(of: element), currentID != number {
                    handles.removeValue(forKey: number)
                    outcomes[number]?.reason = "window-identity-changed"
                    continue
                }
                let role = Self.attribute(element, kAXRoleAttribute) as? String
                guard role == kAXWindowRole else {
                    handles.removeValue(forKey: number)
                    outcomes[number]?.reason = role == nil ? "window-unavailable" : "non-window-element"
                    continue
                }
                let full = Self.attribute(element, "AXFullScreen") as? Bool == true
                let presentation = spaces.presentations[number] ?? record.presentation
                if NSRunningApplication(processIdentifier: owner)?.isHidden == true {
                    outcome.reason = "application-hidden"
                } else if Self.attribute(element, kAXMinimizedAttribute) as? Bool == true {
                    outcome.reason = "minimized"
                } else if record.presentation == .tiled || presentation == .tiled {
                    outcome.reason = "split-view"
                } else if full {
                    switch Self.fullscreenPlacement(actual: actual, target: target, presentation: presentation,
                                                    attempted: outcome.attemptedFullscreen) {
                    case .move:
                        outcome.attemptedFullscreen = true
                        Self.placeFullscreen(window, target: target, bounds: bounds, active: active,
                                             physicalReturn: physicalReturn, outcome: &outcome, mayMove: mayMove)
                    case .alreadyPlaced: outcome.reason = "fullscreen-on-target"
                    case .unknownSpace: outcome.reason = "unidentified-fullscreen-space"
                    case .alreadyAttempted: break
                    }
                } else if outcome.attemptedFullscreen {
                    outcomes[number] = outcome
                    continue
                } else if record.presentation == .fullscreen, Self.isSettable(element, "AXFullScreen"), mayMove() {
                    // WindowServer sometimes exits fullscreen while removing the physical display.
                    // Move its windowed frame first so re-entry creates the Space on the intended display.
                    let from = Self.screen(for: observed, in: active).flatMap { active[$0] } ?? bounds
                    let windowed = Self.translatedFrame(observed, from: from, to: bounds)
                    Self.place(element, at: windowed, current: observed, forcePosition: actual != target, outcome: &outcome, mayMove: mayMove)
                    if mayMove(), Self.waitFor(1.5, whileAllowed: mayMove, until: {
                        Self.windowIsOnDisplay(number, target: target, active: active)
                    }) {
                        outcome.fullscreen.append(AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, kCFBooleanTrue).rawValue)
                        outcome.reason = "fullscreen-reentry"
                    }
                } else if actual != target || !Self.framesMatch(observed, desired) {
                    Self.place(element, at: desired, current: observed, forcePosition: actual != target,
                               outcome: &outcome, mayMove: mayMove)
                } else if outcome.position.isEmpty && outcome.size.isEmpty { outcome.reason = "already-in-place" }
                outcomes[number] = outcome
            }
        }
        Thread.sleep(forTimeInterval: 0.2)
        var details: [String] = []
        var unresolvedLookups: [String] = []
        var retryable = Set<CGWindowID>()
        let interrupted = !ready()
        var placed = 0
        let active = Self.activeScreens()
        let spaces = CompanionWindowSpaces(ids: Array(active.keys))
        for record in records {
            let number = record.number
            guard let target = replacements[record.displayID], let outcome = outcomes[number] else { continue }
            let observed = Self.windowServerFrame(number)
            let actual = spaces.membership(number)?.display ?? observed.flatMap { Self.screen(for: $0, in: active) }
            let fullscreenRequired = record.presentation == .fullscreen || outcome.attemptedFullscreen
            let modeMatches = !fullscreenRequired || spaces.presentations[number] == .fullscreen ||
                (spaces.presentations[number] == nil && handles[number].flatMap { Self.attribute($0.element, "AXFullScreen") as? Bool } == true)
            var positionMatches = false
            var sizeMatches = false
            if let observed, let bounds = active[target], let source = screens[record.displayID] {
                let desired = Self.translatedFrame(record.frame, from: source, to: bounds)
                positionMatches = abs(observed.minX - desired.minX) < 1 && abs(observed.minY - desired.minY) < 1
                sizeMatches = abs(observed.width - desired.width) < 1 && abs(observed.height - desired.height) < 1
            }
            let exact = actual == target && modeMatches && positionMatches && sizeMatches
            if exact { placed += 1 }
            else if interrupted || (observed != nil || spaces.presentations[number] != nil) &&
                !["application-hidden", "minimized", "split-view"].contains(outcome.reason) {
                retryable.insert(number)
            }
            var reason = outcome.reason
            if exact && outcome.position.isEmpty && outcome.fullscreen.isEmpty && outcome.size.isEmpty { reason = "already-in-place" }
            if !exact && !ready() { reason = "transition-ended/\(reason)" }
            let detail = "\(Self.ownerLabel(record.owner)),window=\(number),source=\(record.displayID),target=\(target)," +
                "actual=\(actual.map(String.init) ?? "unknown"),position=\(Self.codes(outcome.position)),size=\(Self.codes(outcome.size))," +
                "positionMatches=\(positionMatches),sizeMatches=\(sizeMatches)," +
                "select=\(Self.codes(outcome.select)),fullscreen=\(Self.codes(outcome.fullscreen)),modeMatches=\(modeMatches),reason=\(reason),exact=\(exact)"
            details.append(detail)
            if handles[number] == nil { unresolvedLookups.append("window=\(number),\(outcome.lookup)") }
        }
        let alternateOwners = Set(handles.values.compactMap(\.alternateLookupOwner))
        return PlacementResult(saved: records.count, resolvedAfterSwitch: Set(handles.keys).subtracting(captured).count,
                               unresolved: unresolvedLookups.count, placed: placed, retryable: retryable, interrupted: interrupted, placementDetails: details.joined(separator: " | "),
                               alternateLookupOwners: alternateOwners.sorted().map(String.init).joined(separator: ","),
                               unresolvedLookups: unresolvedLookups.joined(separator: " | "))
    }

    func pendingVisibleWindows() -> [VisibleWindow] {
        visibleWindows.filter { visible in
            !windows.contains { window in
                if let number = window.number { return visible.number == number }
                return window.displayID == visible.displayID && Self.framesMatch(window.frame, visible.frame)
            }
        }
    }

    private static func identity(of element: AXUIElement) -> CGWindowID? {
        var number: CGWindowID = kCGNullWindowID
        guard windowNumber?(element, &number) == .success, number != kCGNullWindowID else { return nil }
        return number
    }

    private static func lookupWindows(_ app: AXUIElement, expected: Set<CGWindowID>, timeout: Float,
                                      mayRead: () -> Bool) -> WindowLookup {
        var lookup = WindowLookup()
        guard mayRead(), attribute(app, kAXHiddenAttribute) as? Bool != true, mayRead() else { return lookup }
        var ids: Set<CGWindowID> = []
        func add(_ window: AXUIElement, requireIdentity: Bool) -> Bool {
            AXUIElementSetMessagingTimeout(window, timeout)
            let number = identity(of: window)
            if let number {
                guard (!requireIdentity || expected.contains(number)), ids.insert(number).inserted else { return false }
            } else {
                guard !requireIdentity else { return false }
            }
            lookup.candidates.append(Candidate(element: window, number: number, isAlternate: requireIdentity))
            return true
        }

        var value: CFTypeRef?
        lookup.listStatus = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        let windows = value as? [AXUIElement] ?? []
        lookup.listed = windows.count
        for window in windows {
            guard mayRead() else { break }
            _ = add(window, requireIdentity: false)
        }
        // Some apps expose their main or focused window even when the general
        // list is empty. Always match an alternate result by WindowServer ID.
        for key in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            guard !expected.isSubset(of: ids), mayRead() else { break }
            value = nil
            let status = AXUIElementCopyAttributeValue(app, key as CFString, &value)
            if key == kAXMainWindowAttribute { lookup.mainStatus = status }
            else { lookup.focusedStatus = status }
            guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { continue }
            _ = add(value as! AXUIElement, requireIdentity: true)
        }
        if !expected.isSubset(of: ids), mayRead(), let children = attribute(app, kAXChildrenAttribute) as? [AXUIElement] {
            for child in children {
                guard mayRead() else { break }
                if attribute(child, kAXRoleAttribute) as? String == kAXWindowRole { _ = add(child, requireIdentity: true) }
            }
        }
        return lookup
    }

    private static var desktopIsAvailable: Bool {
        let session = DesktopSessionSnapshot.current()
        return session.available && session.loginDone && session.onConsole && !session.locked
    }

    static func screen(for frame: CGRect, in screens: [CGDirectDisplayID: CGRect]) -> CGDirectDisplayID? {
        var selected: CGDirectDisplayID?
        var area: CGFloat = 0
        for (id, bounds) in screens.sorted(by: { $0.key < $1.key }) {
            let overlap = bounds.intersection(frame)
            guard !overlap.isEmpty, overlap.width * overlap.height > area else { continue }
            selected = id
            area = overlap.width * overlap.height
        }
        return selected
    }

    static func translatedFrame(_ frame: CGRect, from source: CGRect, to target: CGRect) -> CGRect {
        var result = frame.offsetBy(dx: target.minX - source.minX, dy: target.minY - source.minY)
        // Preserve straddling windows on equally sized displays. Fit a window
        // on a smaller replacement only along the axis that lost room.
        if target.width < source.width && result.maxX > target.maxX {
            result.size.width = min(result.width, target.width)
            result.origin.x = max(target.minX, target.maxX - result.width)
        }
        if target.height < source.height && result.maxY > target.maxY {
            result.size.height = min(result.height, target.height)
            result.origin.y = max(target.minY, target.maxY - result.height)
        }
        return result
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var allowed = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &allowed) == .success && allowed.boolValue
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }

    private static func framesMatch(_ first: CGRect, _ second: CGRect) -> Bool {
        abs(first.minX - second.minX) < 1 && abs(first.minY - second.minY) < 1 &&
            abs(first.width - second.width) < 1 && abs(first.height - second.height) < 1
    }

    private static func ownerLabel(_ pid: pid_t) -> String {
        switch NSRunningApplication(processIdentifier: pid)?.bundleIdentifier {
        case "com.tencent.xinWeChat": return "WeChat"
        case "dev.soi.macos.rebuild": return "Soi"
        case "com.openai.codex": return "Codex"
        default: return "pid=\(pid)"
        }
    }

    private static func codes(_ values: [Int32]) -> String {
        values.isEmpty ? "not-attempted" : values.map(String.init).joined(separator: "/")
    }

    private static func windowIsOnDisplay(_ number: CGWindowID, target: CGDirectDisplayID,
                                          active: [CGDirectDisplayID: CGRect]) -> Bool {
        let spaces = CompanionWindowSpaces(ids: Array(active.keys))
        let display = spaces.membership(number)?.display ?? windowServerFrame(number).flatMap { screen(for: $0, in: active) }
        return display == target
    }

    private static func windowServerFrame(_ number: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]],
              let item = list.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == number }),
              let bounds = item[kCGWindowBounds as String] as? [String: Any] else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    private static func activeScreens() -> [CGDirectDisplayID: CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [:] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [:] }
        return Dictionary(uniqueKeysWithValues: ids.prefix(Int(count)).map { ($0, CGDisplayBounds($0)) })
    }

    private static func place(_ element: AXUIElement, at desired: CGRect, current: CGRect, forcePosition: Bool,
                              outcome: inout Outcome, mayMove: () -> Bool) {
        var position = desired.origin
        var size = desired.size
        guard mayMove(), let point = AXValueCreate(.cgPoint, &position) else { outcome.reason = "transition-ended"; return }
        outcome.reason = "frame-write"
        if forcePosition || current.origin != desired.origin {
            outcome.position.append(AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, point).rawValue)
        }
        if current.size != desired.size, let dimensions = AXValueCreate(.cgSize, &size), mayMove() {
            let status = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dimensions)
            outcome.size.append(status.rawValue)
            if status == .success, mayMove() {
                outcome.position.append(AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, point).rawValue)
            }
        }
    }

    /// Some apps expose only the main AX window on inactive desktops. Select
    /// the native window-list item only when it uniquely identifies the intended
    /// window, then verify its WindowServer number before accepting the AX handle.
    private static func resolveFromWindowMenu(_ row: VisibleWindow, tracked: Set<CGWindowID>, outcome: inout Outcome,
                                              maySelect: () -> Bool) -> AXUIElement? {
        guard maySelect(), let owner = NSRunningApplication(processIdentifier: row.owner), !owner.isHidden,
              let info = CGWindowListCopyWindowInfo(.excludeDesktopElements, 0) as? [[String: Any]] else { return nil }
        let windows = info.filter { $0[kCGWindowOwnerPID as String] as? pid_t == row.owner && $0[kCGWindowLayer as String] as? Int == 0 }
        guard let window = windows.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == row.number }),
              let name = window[kCGWindowName as String] as? String, !name.isEmpty else { return nil }
        let namedWindows = windows.filter {
            guard let number = $0[kCGWindowNumber as String] as? CGWindowID else { return false }
            return tracked.contains(number) && $0[kCGWindowName as String] as? String == name
        }
        guard namedWindows.count == 1 else { outcome.reason = "ambiguous-window-menu-title"; return nil }
        let app = AXUIElementCreateApplication(row.owner)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        let menuBar = bar as! AXUIElement
        var matches: [AXUIElement] = []
        for top in attribute(menuBar, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            guard maySelect() else { return nil }
            // The identifier is an AppKit action, independent of the menu language.
            for group in attribute(top, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                for item in attribute(group, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                    guard maySelect() else { return nil }
                    guard attribute(item, kAXIdentifierAttribute) as? String == "makeKeyAndOrderFront:",
                          attribute(item, kAXTitleAttribute) as? String == name,
                          attribute(item, kAXEnabledAttribute) as? Bool == true else { continue }
                    matches.append(item)
                }
            }
        }
        guard matches.count == 1, maySelect() else { outcome.reason = "no-unique-window-menu-item"; return nil }
        // A diamond in the native Window menu denotes a minimized window.
        if ["♦", "◆"].contains(attribute(matches[0], kAXMenuItemMarkCharAttribute) as? String ?? "") {
            outcome.reason = "minimized"
            return nil
        }
        let status = AXUIElementPerformAction(matches[0], kAXPressAction as CFString)
        outcome.select.append(status.rawValue)
        guard status == .success || status == .cannotComplete else { outcome.reason = "window-menu-refused"; return nil }
        var found: AXUIElement?
        _ = waitFor(1, whileAllowed: maySelect) {
            for key in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
                guard let value = attribute(app, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { continue }
                let element = value as! AXUIElement
                if identity(of: element) == row.number {
                    AXUIElementSetMessagingTimeout(element, 0.2)
                    found = element
                    return true
                }
            }
            return false
        }
        if found == nil { outcome.reason = "window-menu-identity-unconfirmed" }
        return found
    }

    private static func waitFor(_ seconds: TimeInterval, whileAllowed: () -> Bool, until: () -> Bool) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while whileAllowed(), ProcessInfo.processInfo.systemUptime < end {
            if until() { return true }
            Thread.sleep(forTimeInterval: 0.06)
        }
        return false
    }

    enum FullscreenPlacement { case move, alreadyPlaced, unknownSpace, alreadyAttempted }

    static func fullscreenPlacement(actual: CGDirectDisplayID?, target: CGDirectDisplayID,
                                    presentation: CompanionWindowSpaces.Presentation, attempted: Bool) -> FullscreenPlacement {
        if actual == target { return attempted ? .alreadyAttempted : .alreadyPlaced }
        guard presentation == .fullscreen else { return .unknownSpace }
        return attempted ? .alreadyAttempted : .move
    }

    private static func placeFullscreen(_ window: Window, target: CGDirectDisplayID, bounds: CGRect,
                                        active: [CGDirectDisplayID: CGRect], physicalReturn: Bool, outcome: inout Outcome, mayMove: () -> Bool) {
        let element = window.element
        guard let number = window.number, identity(of: element) == number, mayMove(), isSettable(element, "AXFullScreen") else {
            outcome.reason = "fullscreen-read-only"
            return
        }
        func setFullscreen(_ enabled: Bool) -> AXError {
            AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, enabled ? kCFBooleanTrue : kCFBooleanFalse)
        }
        let exit = setFullscreen(false)
        outcome.fullscreen.append(exit.rawValue)
        guard exit == .success || exit == .cannotComplete else { outcome.reason = "fullscreen-exit-refused"; return }
        // Restore the user's mode on every path after requesting an exit, including a rejected move.
        defer {
            if mayMove(), identity(of: element) == number {
                let enter = setFullscreen(true)
                outcome.fullscreen.append(enter.rawValue)
                let restored = waitFor(2, whileAllowed: mayMove, until: {
                    attribute(element, "AXFullScreen") as? Bool == true
                })
                if !restored {
                    outcome.reason += "/fullscreen-reentry-pending"
                    if !physicalReturn { finishFullscreenAfterRecovery(element, number: number, physical: window.displayID, replacement: target) }
                }
            } else {
                outcome.reason += "/fullscreen-reentry-pending"
                if !physicalReturn { finishFullscreenAfterRecovery(element, number: number, physical: window.displayID, replacement: target) }
            }
        }
        var previous: CGRect?
        let exited = waitFor(2.5, whileAllowed: mayMove) {
            guard identity(of: element) == number, attribute(element, "AXFullScreen") as? Bool == false, isSettable(element, kAXPositionAttribute),
                  let frame = windowServerFrame(number) else { return false }
            defer { previous = frame }
            return previous == frame
        }
        guard exited, let current = previous, let source = screen(for: current, in: active).flatMap({ active[$0] }) else {
            outcome.reason = "fullscreen-exit-incomplete"
            return
        }
        let desired = translatedFrame(current, from: source, to: bounds)
        place(element, at: desired, current: current, forcePosition: true, outcome: &outcome, mayMove: mayMove)
        let moved = waitFor(1.5, whileAllowed: mayMove) {
            windowIsOnDisplay(number, target: target, active: active)
        }
        outcome.reason = moved ? "fullscreen-moved" : "fullscreen-windowed-move-incomplete"
    }

    /// A hardware recovery or lock can interrupt the native fullscreen animation.
    /// Restore only the original mode on that same window in the unlocked user session.
    private static func finishFullscreenAfterRecovery(_ element: AXUIElement, number: CGWindowID,
                                                      physical: CGDirectDisplayID, replacement: CGDirectDisplayID,
                                                      attempts: Int = 0) {
        queue.asyncAfter(deadline: .now() + 1) {
            guard windowServerFrame(number) != nil else { return }
            if desktopIsAvailable, attribute(element, "AXFullScreen") as? Bool == true { return }
            // The replacements remain online throughout Vela's authentication
            // screen, even though the local console can appear unlocked.
            guard let online = BlackoutLayout.onlineDisplays(), !online.contains(replacement), online.contains(physical), desktopIsAvailable else {
                finishFullscreenAfterRecovery(element, number: number, physical: physical, replacement: replacement, attempts: attempts)
                return
            }
            guard identity(of: element) == number, attribute(element, "AXFullScreen") as? Bool == false, attempts < 3 else { return }
            _ = AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, kCFBooleanTrue)
            finishFullscreenAfterRecovery(element, number: number, physical: physical, replacement: replacement, attempts: attempts + 1)
        }
    }
}
