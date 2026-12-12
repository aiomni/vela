import AppKit
import CoreText
import QuartzCore
import RemoteCore
import VelaLocalization

struct BlackoutCountdownFrame {
    static let duration: TimeInterval = 5
    let elapsed: TimeInterval

    var number: Int? {
        guard elapsed < Self.duration else { return nil }
        return Int(Self.duration) - Int(max(0, elapsed))
    }

    var phase: CGFloat { CGFloat(max(0, elapsed).truncatingRemainder(dividingBy: 1)) }

    var backgroundOpacity: CGFloat {
        let progress = CGFloat(min(1, max(0, elapsed / Self.duration)))
        return progress * progress * (3 - 2 * progress)
    }
}

@MainActor
final class BlackoutCountdownView: NSView {
    var triggeredByCorner = false
    var elapsed: TimeInterval = 0 {
        didSet {
            guard elapsed != oldValue else { return }
            if BlackoutCountdownFrame(elapsed: elapsed).number != BlackoutCountdownFrame(elapsed: oldValue).number {
                setAccessibilityValue(BlackoutCountdownFrame(elapsed: elapsed).number.map(String.init) ?? "")
            }
            needsDisplay = true
        }
    }

    override var isOpaque: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(L("Display blackout countdown"))
        setAccessibilityValue("5")
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(bounds)
        let frame = BlackoutCountdownFrame(elapsed: elapsed)
        context.setFillColor(NSColor.black.withAlphaComponent(frame.backgroundOpacity).cgColor)
        context.fill(bounds)
        guard let number = frame.number else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) * 0.28
        let ice = NSColor(srgbRed: 0.64, green: 0.84, blue: 1, alpha: 1)

        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        for scale: CGFloat in [0.94, 1, 1.07] {
            context.setLineWidth(scale == 1 ? 1 : 0.5)
            context.setStrokeColor(ice.withAlphaComponent(scale == 1 ? 0.36 : 0.15).cgColor)
            context.strokeEllipse(in: CGRect(x: -radius * scale, y: -radius * scale,
                                            width: radius * scale * 2, height: radius * scale * 2))
        }
        context.saveGState()
        context.rotate(by: reduceMotion ? 0 : -CGFloat(elapsed) * 0.12)
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [1, radius * 0.13])
        context.setStrokeColor(ice.withAlphaComponent(0.42).cgColor)
        context.strokeEllipse(in: CGRect(x: -radius * 1.13, y: -radius * 1.13,
                                        width: radius * 2.26, height: radius * 2.26))
        context.restoreGState()
        if !reduceMotion {
            context.setLineWidth(2)
            context.setStrokeColor(ice.withAlphaComponent(0.8).cgColor)
            context.setShadow(offset: .zero, blur: 12, color: ice.withAlphaComponent(0.65).cgColor)
            context.addArc(center: .zero, radius: radius, startAngle: .pi / 2,
                           endAngle: .pi / 2 - 2 * .pi * (1 - frame.phase), clockwise: true)
            context.strokePath()
            context.setShadow(offset: .zero, blur: 0)
            let pulse = radius * (0.85 + frame.phase * 0.42)
            context.setLineWidth(0.8)
            context.setStrokeColor(ice.withAlphaComponent(0.22 * (1 - frame.phase)).cgColor)
            context.strokeEllipse(in: CGRect(x: -pulse, y: -pulse, width: pulse * 2, height: pulse * 2))
        }
        context.restoreGState()

        let font = NSFontManager.shared.convert(NSFont.systemFont(ofSize: radius * 1.8, weight: .black),
                                               toHaveTrait: .condensedFontMask)
        var character = String(number).utf16.first!
        var glyph = CGGlyph()
        guard CTFontGetGlyphsForCharacters(font as CTFont, &character, &glyph, 1),
              let outline = CTFontCreatePathForGlyph(font as CTFont, glyph, nil) else { return }
        let scale: CGFloat = reduceMotion ? 1 : 1 + 0.18 * pow(1 - min(1, frame.phase * 2.5), 3)
        context.saveGState()
        context.translateBy(x: center.x, y: center.y + radius * 0.02)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -outline.boundingBoxOfPath.midX, y: -outline.boundingBoxOfPath.midY)
        context.setShadow(offset: .zero, blur: 28, color: ice.withAlphaComponent(0.7).cgColor)
        context.setFillColor(ice.withAlphaComponent(0.12).cgColor)
        context.addPath(outline)
        context.fillPath()
        context.setShadow(offset: .zero, blur: 0)
        context.saveGState()
        context.addPath(outline)
        context.clip()
        let numeral = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: [ice.withAlphaComponent(0.30).cgColor,
                                          NSColor.white.withAlphaComponent(0.92).cgColor,
                                          ice.withAlphaComponent(0.55).cgColor] as CFArray,
                                 locations: [0, 0.55, 1])!
        context.drawLinearGradient(numeral, start: CGPoint(x: 0, y: outline.boundingBoxOfPath.minY),
                                   end: CGPoint(x: 0, y: outline.boundingBoxOfPath.maxY), options: [])
        context.restoreGState()
        context.setLineWidth(0.75)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.65).cgColor)
        context.addPath(outline)
        context.strokePath()
        context.restoreGState()

        let hint = triggeredByCorner ? L("Move out of the corner or press Esc to cancel") : L("Esc to cancel")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(12, min(16, radius * 0.06)), weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.72),
            .kern: 1.5
        ]
        let size = (hint as NSString).size(withAttributes: attributes)
        (hint as NSString).draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - radius * 1.35 - size.height),
                                withAttributes: attributes)
    }
}

@MainActor
final class BlackoutCountdown {
    private final class DisplayPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }

        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
            // Keep explicit display coordinates, even when an output moves or the cover spans screens.
            frameRect
        }
    }

    private var windows: [(displayID: UInt32, panel: NSPanel)] = []
    private var transitionCover: DisplayPanel?
    private var timer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var began: TimeInterval = 0
    private var monitoringFailed = false
    private var cancelled = false
    private var hotCorner: CGRect?
    private var onCancel: (() -> Void)?

    nonisolated static func isCancelInput(_ event: CGEvent) -> Bool {
        event.type == .keyDown && event.getIntegerValueField(.keyboardEventKeycode) == 53 &&
            PhysicalInputMonitor.isPhysical(event) &&
            event.getIntegerValueField(.eventSourceUserData) != 0x41575045545243
    }

    func stopTrackingCorner() {
        hotCorner = nil
    }

    nonisolated static func leftCorner(_ event: CGEvent, region: CGRect?) -> Bool {
        guard let region, event.type == .mouseMoved || event.type == .leftMouseDragged ||
                event.type == .rightMouseDragged || event.type == .otherMouseDragged else { return false }
        return PhysicalInputMonitor.isPhysical(event) &&
            event.getIntegerValueField(.eventSourceUserData) != 0x41575045545243 &&
            !region.contains(event.location)
    }

    func start(hotCorner: CGRect? = nil, onCancel: @escaping () -> Void) throws {
        self.onCancel = onCancel
        self.hotCorner = hotCorner
        var types: [CGEventType] = [.keyDown]
        if hotCorner != nil {
            types += [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        }
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: mask,
                                          callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let countdown = Unmanaged<BlackoutCountdown>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    countdown.monitoringFailed = true
                    countdown.onCancel?()
                } else if BlackoutCountdown.isCancelInput(event) || BlackoutCountdown.leftCorner(event, region: countdown.hotCorner) {
                    countdown.cancelled = true
                    countdown.onCancel?()
                }
            }
            // All keyboard and pointer events keep flowing.
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            throw RemoteError.message("Local input recovery monitoring could not start. Check Input Monitoring access.")
        }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        // Permission prompts may have moved the pointer before the tap was installed.
        if let hotCorner {
            guard let point = CGEvent(source: nil)?.location, hotCorner.contains(point) else {
                throw CancellationError()
            }
        }
        began = ProcessInfo.processInfo.systemUptime
        for screen in NSScreen.screens {
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let panel = Self.makeCountdownPanel(frame: screen.frame)
            if hotCorner != nil, let view = panel.contentView as? BlackoutCountdownView {
                view.triggeredByCorner = true
                view.setAccessibilityHelp(L("Move out of the corner or press Esc to cancel"))
            }
            panel.orderFrontRegardless()
            windows.append((displayID.uint32Value, panel))
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    static func makeCountdownPanel(frame: NSRect) -> NSPanel {
        let panel = DisplayPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.title = L("Display blackout countdown")
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = BlackoutCountdownView(frame: NSRect(origin: .zero, size: frame.size))
        panel.contentView?.autoresizingMask = [.width, .height]
        panel.setFrame(frame, display: false)
        return panel
    }

    private func update() {
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        if (cancelled || monitoringFailed) && transitionCover == nil {
            dismissWindows()
            return
        }
        let frames = Dictionary(uniqueKeysWithValues: NSScreen.screens.compactMap { screen -> (UInt32, NSRect)? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return (id.uint32Value, screen.frame)
        })
        for (displayID, panel) in windows {
            // Preparing virtual displays can move windows. Keep each cover on
            // its original output until the physical display transaction finishes.
            if let frame = frames[displayID], panel.frame != frame { panel.setFrame(frame, display: true) }
            (panel.contentView as? BlackoutCountdownView)?.elapsed = min(elapsed, BlackoutCountdownFrame.duration)
        }
        if let transitionCover {
            let frame = Self.transitionCoverFrame(Array(frames.values), retaining: transitionCover.frame)
            if frame != transitionCover.frame { transitionCover.setFrame(frame, display: true) }
        }
    }

    func waitForCompletion(beforeCover: () -> Void) async throws {
        var prepared = false
        while true {
            try Task.checkCancellation()
            if cancelled { throw CancellationError() }
            guard !monitoringFailed, let tap, CGEvent.tapIsEnabled(tap: tap) else {
                throw RemoteError.message("Local input recovery monitoring could not start. Check Input Monitoring access.")
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - began
            if !prepared, elapsed >= BlackoutCountdownFrame.duration - 0.75 {
                prepared = true
                beforeCover()
            }
            if elapsed >= BlackoutCountdownFrame.duration {
                update()
                for (_, panel) in windows {
                    panel.backgroundColor = .black
                    panel.isOpaque = true
                    panel.displayIfNeeded()
                }
                CATransaction.flush()
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    static func transitionCoverFrame(_ screenFrames: [NSRect], retaining previous: NSRect = .null) -> NSRect {
        screenFrames.reduce(previous) { $0.union($1) }
    }

    static func displayInsertionCoverFrame(desktop: NSRect, physical: NSRect, displaySize: NSSize,
                                           primaryTop: CGFloat) -> NSRect {
        // WindowServer can insert a new virtual display to either side of the
        // primary display before Vela has a chance to place it.
        let padded = physical.insetBy(dx: -displaySize.width, dy: 0)
        let displayRow = NSRect(x: padded.minX, y: primaryTop - displaySize.height,
                                width: padded.width, height: displaySize.height)
        return desktop.union(padded).union(displayRow)
    }

    func prepareDisplayTransition(for configuration: VirtualDisplayConfiguration?) async throws {
        let size = configuration.map { NSSize(width: $0.logicalWidth, height: $0.logicalHeight) }
        try coverDisplayTransition(preparing: size)
        // Give WindowServer time to present the expanded cover before creating
        // a display changes the arrangement.
        try await Task.sleep(for: .milliseconds(50))
    }

    func coverDisplayTransition(retaining previous: NSRect = .null, preparing displaySize: NSSize? = nil) throws {
        try Task.checkCancellation()
        let screens = NSScreen.screens
        let desktop = Self.transitionCoverFrame(screens.map(\.frame))
        let error = RemoteError.message("The display layout changed. Try connecting again.")
        guard !desktop.isNull, !desktop.isEmpty, let primary = screens.first else { throw error }
        let physical = Self.transitionCoverFrame(screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  windows.contains(where: { $0.displayID == id.uint32Value }) else { return nil }
            return screen.frame
        })
        let upcoming = displaySize.map {
            Self.displayInsertionCoverFrame(desktop: desktop, physical: physical.isNull ? desktop : physical,
                                            displaySize: $0, primaryTop: primary.frame.maxY)
        } ?? desktop
        let frame = upcoming.union(previous).union(transitionCover?.frame ?? .null)
        let panel = transitionCover ?? makeTransitionCover(frame: frame)
        panel.setFrame(frame, display: true)
        transitionCover = panel
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        CATransaction.flush()
        guard panel.isVisible, panel.frame.contains(frame) else { throw error }
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
    }

    private func makeTransitionCover(frame: NSRect) -> DisplayPanel {
        let panel = DisplayPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
        panel.backgroundColor = .black
        panel.isOpaque = true
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.title = L("Display blackout countdown")
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }

    private func dismissWindows() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        timer?.invalidate()
        timer = nil
        for (_, panel) in windows { panel.close() }
        windows.removeAll()
        transitionCover?.close()
        transitionCover = nil
    }

    func stop() {
        dismissWindows()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        onCancel = nil
    }
}
