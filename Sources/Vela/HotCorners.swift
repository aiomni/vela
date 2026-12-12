import AppKit
import VelaLocalization

enum ScreenCorner: String, CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight

    var title: String {
        switch self {
        case .topLeft: L("Top left")
        case .topRight: L("Top right")
        case .bottomLeft: L("Bottom left")
        case .bottomRight: L("Bottom right")
        }
    }

    var usedByDock: Bool {
        let key: String
        switch self {
        case .topLeft: key = "wvous-tl-corner"
        case .topRight: key = "wvous-tr-corner"
        case .bottomLeft: key = "wvous-bl-corner"
        case .bottomRight: key = "wvous-br-corner"
        }
        let value = CFPreferencesCopyAppValue(key as CFString, "com.apple.dock" as CFString) as? NSNumber
        // With no stored override, macOS assigns Quick Note to the bottom-right corner.
        return value.map { $0.intValue > 1 } ?? (self == .bottomRight)
    }
}

struct CornerHit: Equatable {
    let screen: CGRect
    let corner: ScreenCorner

    // Quartz events use the top of the main display as their vertical origin.
    func holdRegion(mainDisplayHeight: CGFloat) -> CGRect {
        let side: CGFloat = 24
        let left = corner == .topLeft || corner == .bottomLeft
        let top = corner == .topLeft || corner == .topRight
        return CGRect(x: left ? screen.minX : screen.maxX - side,
                      y: mainDisplayHeight - (top ? screen.maxY : screen.minY + side),
                      width: side, height: side)
    }

    static func at(_ p: CGPoint, screens: [CGRect]) -> Self? {
        // Resolve the screen first so adjacent displays at a shared edge cannot both fire.
        guard let screen = screens.first(where: { p.x >= $0.minX && p.x < $0.maxX && p.y >= $0.minY && p.y < $0.maxY }) ?? screens.first(where: {
            p.x >= $0.minX && p.x <= $0.maxX && p.y >= $0.minY && p.y <= $0.maxY
        }) else { return nil }
        let left = p.x - screen.minX < 4, right = screen.maxX - p.x <= 4
        let bottom = p.y - screen.minY < 4, top = screen.maxY - p.y <= 4
        if top && left { return Self(screen: screen, corner: .topLeft) }
        if top && right { return Self(screen: screen, corner: .topRight) }
        if bottom && left { return Self(screen: screen, corner: .bottomLeft) }
        if bottom && right { return Self(screen: screen, corner: .bottomRight) }
        return nil
    }
}

struct CornerDwell {
    private var previous: CornerHit?
    private var lastSample: TimeInterval?
    private var entered: TimeInterval?

    mutating func triggered(at hit: CornerHit?, now: TimeInterval, allowed: Bool) -> Bool {
        defer { previous = hit; lastSample = now }
        guard allowed, hit != nil, let lastSample, now - lastSample < 1 else {
            entered = nil
            return false
        }
        if hit != previous { entered = now }
        guard let entered, now - entered >= 0.5 else { return false }
        self.entered = nil
        return true
    }
}

@MainActor
final class HotCorners {
    static let preferenceKey = "velaHotCorners"
    private let defaults: UserDefaults
    private var bindings: [String: String]
    private var timer: Timer?
    private var dwell = CornerDwell()
    private var lastPoint: CGPoint?
    private var hit: CornerHit?
    var onTrigger: ((CornerHit) -> Void)? { didSet { updateTimer() } }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: Self.preferenceKey) as? [String: String] ?? [:]
        bindings = saved.filter { ScreenCorner(rawValue: $0.key) != nil && $0.value == ShortcutAction.disconnectDisplays.rawValue }
    }

    func isEnabled(_ corner: ScreenCorner) -> Bool {
        bindings[corner.rawValue] != nil
    }

    func setEnabled(_ enabled: Bool, for corner: ScreenCorner) {
        bindings[corner.rawValue] = enabled ? ShortcutAction.disconnectDisplays.rawValue : nil
        defaults.set(bindings, forKey: Self.preferenceKey)
        updateTimer()
    }

    func reset() {
        bindings.removeAll()
        defaults.removeObject(forKey: Self.preferenceKey)
        updateTimer()
    }

    func resetPointer() {
        dwell = CornerDwell()
        lastPoint = nil
        hit = nil
    }

    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        resetPointer()
        guard onTrigger != nil, !bindings.isEmpty else { return }
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sample(point: NSEvent.mouseLocation, screens: NSScreen.screens.map(\.frame),
                             now: ProcessInfo.processInfo.systemUptime, dragging: NSEvent.pressedMouseButtons != 0,
                             reserved: { $0.usedByDock })
            }
        }
        timer.tolerance = 0.03
        self.timer = timer
        RunLoop.main.add(timer, forMode: .default)
    }

    func sample(point: CGPoint, screens: @autoclosure () -> [CGRect], now: TimeInterval,
                dragging: Bool, reserved: (ScreenCorner) -> Bool) {
        if point != lastPoint {
            hit = CornerHit.at(point, screens: screens())
            lastPoint = point
        }
        guard dwell.triggered(at: hit, now: now, allowed: !dragging),
              let hit, isEnabled(hit.corner), !reserved(hit.corner) else { return }
        onTrigger?(hit)
    }
}
