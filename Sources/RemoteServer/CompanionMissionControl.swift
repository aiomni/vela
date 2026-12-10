// Runs on the companion's serial window-placement queue.
import AppKit
import ApplicationServices

final class CompanionMissionControl {
    private var opened = false
    private var previousPointer: CGPoint?
    private var lastPointer: CGPoint?
    private let system = AXUIElementCreateSystemWide()
    private let managers = ["com.apple.WindowManager", "com.apple.dock"].compactMap { id in
        NSRunningApplication.runningApplications(withBundleIdentifier: id).first.map {
            AXUIElementCreateApplication($0.processIdentifier)
        }
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func identifier(_ element: AXUIElement) -> String? {
        attribute(element, kAXIdentifierAttribute) as? String
    }

    private func lists() -> [AXUIElement] {
        func visit(_ element: AXUIElement) -> [AXUIElement] {
            if identifier(element) == "mc.spaces.list" { return [element] }
            guard identifier(element)?.hasPrefix("mc.") == true else { return [] }
            return children(element).flatMap(visit)
        }
        return managers.flatMap { children($0).flatMap(visit) }
    }

    private func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = attribute(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    // Some WindowManager versions expose each thumbnail's center as AXPosition.
    // Select the convention whose row is centered inside the independently reported strip.
    static func thumbnailFrames(_ items: [CGRect], strip: CGRect) -> [CGRect]? {
        guard let first = items.first, let last = items.last,
              items.allSatisfy({ $0.width > 20 && $0.height > 20 }) else { return nil }
        let centers = abs((first.minX + last.minX) / 2 - strip.midX) < 4
        let origins = abs((first.minX + last.maxX) / 2 - strip.midX) < 4
        guard centers != origins else { return nil }
        let result = centers ? items.map { $0.offsetBy(dx: -$0.width/2, dy: -$0.height/2) } : items
        guard zip(result, result.dropFirst()).allSatisfy({ $0.maxX <= $1.minX + 1 }),
              result.allSatisfy({ strip.insetBy(dx: -2, dy: -2).contains($0) }) else { return nil }
        return result
    }

    private func mouse(_ type: CGEventType, _ point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        lastPointer = point
    }

    private func escape() {
        for down in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.08)
        }
    }

    func close() {
        guard opened else { return }
        if !lists().isEmpty { escape() }
        if let previousPointer, let lastPointer, let current = CGEvent(source: nil)?.location,
           hypot(current.x - lastPointer.x, current.y - lastPointer.y) < 3 {
            CGWarpMouseCursorPosition(previousPointer)
        }
        opened = false
    }

    private func open(ready: () -> Bool) -> Bool {
        if opened { return !lists().isEmpty }
        guard lists().isEmpty, ready(), !CGEventSource.buttonState(.combinedSessionState, button: .left) else { return false }
        let opener = Process()
        opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        opener.arguments = ["-b", "com.apple.exposelauncher"]
        previousPointer = CGEvent(source: nil)?.location
        do { try opener.run(); opener.waitUntilExit() } catch { return false }
        guard opener.terminationStatus == 0 else { return false }
        opened = true
        for _ in 0..<25 {
            guard ready() else { return false }
            if lists().count >= 2 { Thread.sleep(forTimeInterval: 0.85); return ready() }
            Thread.sleep(forTimeInterval: 0.06)
        }
        return false
    }

    func move(window: CGWindowID, owner: pid_t, space: UInt64, source: CGDirectDisplayID,
              target: CGDirectDisplayID, ids: [CGDirectDisplayID], ready: () -> Bool) -> String {
        guard let app = NSRunningApplication(processIdentifier: owner), !app.isHidden,
              let name = app.localizedName, !name.isEmpty else { return "application-hidden" }
        guard open(ready: ready) else { return "mission-control-unavailable" }
        let snapshot = CompanionWindowSpaces(ids: ids)
        guard snapshot.tileSpaces[window] == space, snapshot.fullscreenDisplay(window) == source,
              let order = snapshot.orderedSpaces[source], let index = order.firstIndex(of: space) else { return "space-changed" }

        let bars = lists()
        func bar(on id: CGDirectDisplayID) -> AXUIElement? {
            let matches = bars.filter { list in
                guard let bounds = frame(list) else { return false }
                return CGDisplayBounds(id).contains(CGPoint(x: bounds.midX, y: bounds.midY))
            }
            return matches.count == 1 ? matches[0] : nil
        }
        guard let from = bar(on: source), let to = bar(on: target) else { return "space-bar-unavailable" }
        let tiles = children(from)
        guard tiles.count == order.count else { return "space-order-unavailable" }
        let tile = tiles[index]
        let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attribute(tile, $0) as? String }
        func thumbnails(_ list: AXUIElement) -> [CGRect]? {
            let items = children(list)
            let raw = items.compactMap(frame)
            guard raw.count == items.count, let strip = frame(list) else { return nil }
            return Self.thumbnailFrames(raw, strip: strip)
        }
        guard labels.contains(where: { $0.localizedCaseInsensitiveContains(name) }),
              let fromFrames = thumbnails(from), fromFrames.count == order.count,
              let destinations = thumbnails(to), let last = destinations.last, let strip = frame(to) else {
            return "space-thumbnail-unconfirmed"
        }
        let start = CGPoint(x: fromFrames[index].midX + 8, y: fromFrames[index].midY + 6)
        let end = CGPoint(x: last.maxX + 35, y: last.midY)
        guard strip.insetBy(dx: 60, dy: 4).contains(end),
              ready(), !CGEventSource.buttonState(.combinedSessionState, button: .left) else { return "space-drop-unavailable" }
        mouse(.mouseMoved, start)
        Thread.sleep(forTimeInterval: 0.2)
        guard ready(), thumbnails(from) == fromFrames, thumbnails(to) == destinations,
              CompanionWindowSpaces(ids: ids).orderedSpaces[source] == order else { return "space-thumbnail-changed" }
        mouse(.leftMouseDown, start)
        var point = start
        var released = false
        defer {
            if !released {
                if !lists().isEmpty { escape() }
                mouse(.leftMouseUp, point)
            }
        }
        Thread.sleep(forTimeInterval: 0.45)
        for step in 1...60 {
            guard ready() else { return "space-drag-interrupted" }
            let t = CGFloat(step) / 60
            point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            mouse(.leftMouseDragged, point)
            Thread.sleep(forTimeInterval: 0.02)
        }
        Thread.sleep(forTimeInterval: 0.45)
        guard ready(), !lists().isEmpty else { return "space-drag-interrupted" }
        mouse(.leftMouseUp, end)
        released = true
        for _ in 0..<24 {
            let after = CompanionWindowSpaces(ids: ids)
            if after.tileSpaces[window] == space, after.fullscreenDisplay(window) == target { return "fullscreen-space-moved" }
            guard ready() else { break }
            Thread.sleep(forTimeInterval: 0.06)
        }
        return "space-move-unconfirmed"
    }
}
