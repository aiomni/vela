import AppKit
import RemoteCore
import VelaLocalization

@MainActor
private final class SwitchActionProbe: NSObject {
    var actions = 0
    @objc func changed(_ sender: NSSwitch) { actions += 1 }
    @objc func clicked(_ sender: NSButton) { actions += 1 }
}

/// Isolated UI checks: no visible windows, hotkeys, power assertions, or remote services.
@MainActor
func verifySettingsControls() {
    try! verifyRemoteAddresses()
    let toggle = SettingsStyle.compactSwitch()
    let regular = NSSwitch()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView!.addSubview(toggle)
    window.contentView!.addSubview(regular)
    window.contentView!.layoutSubtreeIfNeeded()
    let size = toggle.intrinsicContentSize
    precondition(toggle.controlSize == .mini)
    precondition(size.width < regular.intrinsicContentSize.width && size.height < regular.intrinsicContentSize.height)
    let probe = SwitchActionProbe()
    toggle.target = probe; toggle.action = #selector(SwitchActionProbe.changed(_:))
    toggle.performClick(nil)
    precondition(toggle.state == .on && probe.actions == 1)
    toggle.performClick(nil)
    precondition(toggle.state == .off && probe.actions == 2)
    print("PASS: native compact switches use \(Int(size.width))x\(Int(size.height)) pt and preserve state/action behavior")
    let scrollReview = VelaScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
    scrollReview.hasVerticalScroller = true
    scrollReview.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 1000))
    scrollReview.scrollerStyle = .legacy
    precondition(scrollReview.scrollerStyle == .overlay)
    scrollReview.layoutSubtreeIfNeeded()
    let scroller = scrollReview.verticalScroller!
    scroller.frame = NSRect(x: 0, y: 0, width: 14, height: 200)
    scroller.isEnabled = true; scroller.knobProportion = 0.25; scroller.doubleValue = 0.4
    scroller.checkSpaceForParts()
    let viewport = scrollReview.contentView.bounds.size
    let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
    let leave = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
    func thumbMetrics() -> (width: Int, alpha: CGFloat) {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 28, pixelsHigh: 400,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = context
        context.cgContext.clear(CGRect(x: 0, y: 0, width: 28, height: 400))
        context.cgContext.scaleBy(x: 2, y: 2)
        scroller.effectiveAppearance.performAsCurrentDrawingAppearance { scroller.drawKnob() }
        context.flushGraphics(); NSGraphicsContext.restoreGraphicsState()
        var columns = Set<Int>(), alpha: CGFloat = 0
        for y in 0..<400 { for x in 0..<28 {
            let value = bitmap.colorAt(x: x, y: y)!.alphaComponent
            if value > 0.05 { columns.insert(x) }
            alpha = max(alpha, value)
        }}
        return (columns.count, alpha)
    }
    for appearance: NSAppearance.Name in [.aqua, .darkAqua] {
        scroller.appearance = NSAppearance(named: appearance)
        scroller.mouseExited(with: leave)
        let rest = thumbMetrics()
        scroller.mouseEntered(with: enter)
        let hover = thumbMetrics()
        precondition(rest.width > 0 && hover.width > rest.width)
        precondition(hover.alpha >= rest.alpha)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            precondition(rest.alpha < 1 && hover.alpha > rest.alpha + 0.1)
        }
        precondition(scrollReview.contentView.bounds.size == viewport && scroller.doubleValue == 0.4)
    }
    print("PASS: thin translucent overlay thumbs expand and strengthen on hover without changing scroll values or viewport")

    let suite = "Vela.controls.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    for source in PrivacyScreenPowerSource.allCases {
        precondition(source.minutes(in: defaults) == (source == .battery ? 5 : 10))
        for minutes in PrivacyScreenPowerSource.minuteOptions {
            defaults.set(minutes, forKey: source.key)
            precondition(source.minutes(in: defaults) == minutes)
            let limit = TimeInterval(minutes * 60)
            for shown in [0, limit - 1, limit, limit + 300] {
                for idle in [0, limit - 1, limit, limit + 300] {
                    precondition(PrivacyScreenPowerSource.expired(minutes: minutes, sincePresentation: shown, sinceInput: idle)
                        == (minutes != 0 && shown >= limit && idle >= limit))
                }
            }
        }
        defaults.set(-1, forKey: source.key)
        precondition(source.minutes(in: defaults) == (source == .battery ? 5 : 10))
        defaults.removeObject(forKey: source.key)
    }
    print("PASS: privacy wake idle limits respect local activity, power source, and Never")
    verifyShortcutRows(defaults: defaults)
    verifyHotCorners(defaults: defaults)
    let pet = try! PetController(defaults: defaults)
    defer { pet.hide(); defaults.removePersistentDomain(forName: suite) }
    pet.resize(to: 24)
    pet.container.setControlsVisible(true)
    precondition(pet.blackoutButton.image != nil && !pet.blackoutButton.helpText.isEmpty)
    precondition(pet.modeButton.frame.maxX < pet.blackoutButton.frame.minX &&
                 pet.blackoutButton.frame.maxX < pet.settingsButton.frame.minX &&
                 pet.controls.frame.maxX <= pet.container.bounds.maxX)
    var requested = false
    pet.onBlackout = { requested = true }
    pet.blackoutButton.performClick(nil)
    precondition(requested && !pet.container.controlsVisible)
    pet.setBlackout(active: false, starting: true)
    precondition(!pet.blackoutButton.isEnabled)
    pet.setBlackout(active: true)
    precondition(!pet.blackoutButton.isEnabled)
    pet.setBlackout(active: false)
    precondition(pet.blackoutButton.isEnabled)
    print("PASS: companion blackout action, help, layout, and busy/active states")

    pet.showIfPreferred()
    precondition(pet.panel.isVisible)
    let animationTime = pet.view.animationTime
    pet.updateFrameTimer(for: [])
    precondition(!pet.frameTimerActive)
    pet.updateFrameTimer(for: .visible)
    precondition(pet.frameTimerActive == !pet.view.reduceMotion && pet.view.animationTime >= animationTime)
    pet.setSleeping(true)
    pet.updateFrameTimer(for: .visible)
    precondition(!pet.frameTimerActive)
    pet.setSleeping(false)
    pet.updateFrameTimer(for: pet.panel.occlusionState)
    print("PASS: synthetic occlusion stops the frame timer and respects sleep and reduced motion on return")
    pet.container.setControlsVisible(true)
    pet.modeButton.mouseEntered(with: enter)
    let initialHelp = pet.modeButton.helpText
    pet.setKeepAwakeMode(.system)
    precondition(pet.modeButton.helpText != initialHelp)
    precondition(pet.modeButton.helpIsPending && !pet.modeButton.helpIsVisible)
    pet.modeButton.mouseExited(with: leave)
    precondition(!pet.modeButton.helpIsPending && !pet.modeButton.helpIsVisible)
    pet.setKeepAwakeMode(.display)
    pet.container.setControlsVisible(false)
    print("PASS: companion help stays pending across a mode change and cancels on pointer exit")

    for position in PetMenuPosition.allCases {
        pet.setMenuPosition(position)
        verifyModePopoverHover(pet)
    }
    pet.setMenuPosition(.below)
    pet.setVisibilityPreference(false)
    precondition(!pet.panel.isVisible)
    let reopened = try! PetController(defaults: UserDefaults(suiteName: suite)!)
    defer { reopened.hide() }
    reopened.showIfPreferred()
    precondition(!reopened.panel.isVisible)
    reopened.setVisibilityPreference(true)
    precondition(reopened.panel.isVisible)
    reopened.hide() // Application termination hides the panel without changing the preference.
    pet.showIfPreferred()
    precondition(pet.panel.isVisible)
    pet.setVisibilityPreference(false)
    pet.resetPreferences()
    reopened.showIfPreferred()
    precondition(reopened.panel.isVisible)
    reopened.hide()
    print("PASS: companion visibility is restored from preferences and reset to visible")
    verifyEdgeDocking()

    var previousOpacity: CGFloat = 0
    for tick in -100...600 {
        let elapsed = Double(tick) / 100
        let frame = BlackoutCountdownFrame(elapsed: elapsed)
        let expected = tick < 500 ? 5 - max(0, tick) / 100 : nil
        precondition(frame.number == expected, "countdown tick \(tick)")
        precondition((previousOpacity...1).contains(frame.backgroundOpacity), "countdown opacity at tick \(tick)")
        precondition(tick <= 0 || tick >= 500 || frame.backgroundOpacity < 1, "early black cover at tick \(tick)")
        previousOpacity = frame.backgroundOpacity
    }
    for key: CGKeyCode in 0..<128 {
        for isDown in [false, true] {
            for pid: Int64 in [0, 123] {
                for marker: Int64 in [0, 0x41575045545243] {
                    let source = CGEventSource(stateID: .privateState)!
                    source.userData = marker
                    let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown)!
                    event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
                    precondition(BlackoutCountdown.isCancelInput(event) == (key == 53 && isDown && pid == 0 && marker == 0),
                                 "countdown input key=\(key) down=\(isDown) pid=\(pid) marker=\(marker)")
                }
            }
        }
    }
    let countdown = BlackoutCountdownView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
    countdown.elapsed = 2.3
    let image = countdown.bitmapImageRepForCachingDisplay(in: countdown.bounds)!
    countdown.cacheDisplay(in: countdown.bounds, to: image)
    precondition(!countdown.isOpaque &&
                 abs(image.colorAt(x: 0, y: 0)!.alphaComponent - BlackoutCountdownFrame(elapsed: 2.3).backgroundOpacity) < 0.02)
    if let path = ProcessInfo.processInfo.environment["VELA_COUNTDOWN_PREVIEW"] {
        try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
    for (elapsed, opacity) in [(0.0, 0.0), (2.5, 0.5), (5.0, 1.0), (6.0, 1.0)] {
        countdown.elapsed = elapsed
        countdown.cacheDisplay(in: countdown.bounds, to: image)
        precondition(abs(image.colorAt(x: 0, y: 0)!.alphaComponent - opacity) < 0.02)
        if elapsed >= 5 {
            let center = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)!
            precondition(center.redComponent < 0.01 && center.greenComponent < 0.01 && center.blueComponent < 0.01)
            precondition(center.alphaComponent > 0.99)
        }
    }
    print("PASS: five-second countdown, physical Escape cancellation, and transparent-to-black background")
    let originalDisplays = [
        NSRect(x: -2560, y: 0, width: 2560, height: 1440),
        NSRect(x: 0, y: 0, width: 2056, height: 1329),
        NSRect(x: 6672, y: 0, width: 1920, height: 1080)
    ]
    let beforeMirror = BlackoutCountdown.transitionCoverFrame(originalDisplays)
    let mirroredSource = NSRect(x: 4616, y: 0, width: 1920, height: 1080)
    precondition(beforeMirror.contains(mirroredSource))
    let physical = BlackoutCountdown.transitionCoverFrame(Array(originalDisplays.prefix(2)))
    let beforeInsertion = BlackoutCountdown.displayInsertionCoverFrame(
        desktop: beforeMirror, physical: physical,
        displaySize: NSSize(width: 1920, height: 1080), primaryTop: 1329)
    precondition(beforeInsertion.contains(originalDisplays[0].offsetBy(dx: -1920, dy: 0)))
    precondition(beforeInsertion.contains(beforeMirror) && beforeInsertion.maxX == beforeMirror.maxX)
    let afterDisconnect = BlackoutCountdown.transitionCoverFrame(
        [NSRect(x: 2056, y: -260, width: 1920, height: 1080)], retaining: beforeMirror)
    precondition(afterDisconnect.contains(beforeMirror) && afterDisconnect.minY == -260)
    for width in [640, 1024, 2056] {
        for offset in [-1200, -320, 0, 400] {
            let screens = [NSRect(x: -width, y: offset, width: width, height: 900),
                           NSRect(x: 0, y: 0, width: 1600, height: 900),
                           NSRect(x: 1600, y: -offset, width: width, height: 900)]
            let panels = screens.map { BlackoutCountdown.makeCountdownPanel(frame: $0) }
            defer { panels.forEach { $0.close() } }
            precondition(panels.map(\.frame) == screens, "countdown panels overlapped for \(screens)")
            precondition(panels.allSatisfy { $0.ignoresMouseEvents && !$0.canBecomeKey })

            let old = BlackoutCountdown.transitionCoverFrame(screens)
            let relocated = screens.map { $0.offsetBy(dx: CGFloat(-width), dy: CGFloat(offset)) }
            let retained = BlackoutCountdown.transitionCoverFrame(relocated, retaining: old)
            precondition(retained.contains(old) && relocated.allSatisfy { retained.contains($0) })
            precondition(retained == BlackoutCountdown.transitionCoverFrame(Array(relocated.reversed()), retaining: old))
            let padded = BlackoutCountdown.displayInsertionCoverFrame(
                desktop: retained, physical: old, displaySize: NSSize(width: width, height: 1600), primaryTop: 900)
            for direction in [-1, 1] {
                precondition(screens.allSatisfy { padded.contains($0.offsetBy(dx: CGFloat(direction * width), dy: 0)) })
            }
            precondition(padded.contains(retained) && padded.minY <= -700)
        }
    }
    print("PASS: the blackout transition cover spans virtual-display insertion and mirroring")

    let privacyPanel = BlackoutPrivacyScreen.Panel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                                   styleMask: [.borderless], backing: .buffered, defer: false)
    privacyPanel.isReleasedWhenClosed = false
    defer { privacyPanel.close() }
    let unlock = NSButton(title: "Unlock", target: probe, action: #selector(SwitchActionProbe.clicked(_:)))
    privacyPanel.contentView?.addSubview(unlock)
    privacyPanel.unlockButton = unlock
    let returnKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: privacyPanel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
        isARepeat: false, keyCode: 36)!
    for mask in 0..<8 {
        for step in 0..<3 {
            let ready = mask & (1 << step) != 0
            privacyPanel.setUnlockReady(ready)
            precondition((privacyPanel.defaultButtonCell === unlock.cell) == ready)
            if ready { precondition(privacyPanel.firstResponder === unlock) }
            let before = probe.actions
            precondition(privacyPanel.performKeyEquivalent(with: returnKey) == ready)
            precondition(probe.actions == before + (ready ? 1 : 0))
        }
    }
    print("PASS: Return activates the focused privacy-screen default button only while it is ready")
}

@MainActor
private func verifyModePopoverHover(_ pet: PetController) {
    pet.container.stopMonitoring()
    pet.modePopover.animates = false
    defer {
        pet.container.setControlsVisible(false)
        pet.container.startMonitoring()
        pet.modePopover.animates = true
        pet.onModeSelect = nil
    }

    let popoverView = pet.modePopover.contentViewController!.view as! NSGlassEffectView
    let options = popoverView.contentView!.subviews.compactMap { $0 as? NSButton }
    precondition(options.count == KeepAwakeMode.allCases.count)
    let outside = NSPoint(x: -10_000, y: -10_000)
    var selected: KeepAwakeMode?
    pet.onModeSelect = { selected = $0 }
    for option in options {
        pet.container.setControlsVisible(true)
        pet.modeButton.performClick(nil)
        precondition(pet.modePopover.isShown)

        let popoverWindow = popoverView.window!
        let optionPoints = [option.bounds.midX, option.bounds.minX + 20, option.bounds.maxX - 20].map { x in
            let local = NSPoint(x: x, y: option.bounds.midY)
            let screen = popoverWindow.convertPoint(toScreen: option.convert(local, to: nil))
            return pet.container.convert(pet.panel.convertPoint(fromScreen: screen), from: nil)
        }
        let point = optionPoints.first { !pet.container.bounds.contains($0) }!
        // Cross the window boundary, then remain over an option past the dismissal delay.
        pet.container.refreshHover(point: outside, now: 0, visible: true)
        pet.container.refreshHover(point: point, now: 0.1, visible: true)
        pet.container.refreshHover(point: point, now: 1, visible: true)
        precondition(pet.container.controlsVisible && pet.modePopover.isShown)
        option.performClick(nil)
        precondition(selected?.rawValue == pet.modeMenu.items[option.tag].representedObject as? String)
        precondition(!pet.modePopover.isShown)
    }

    pet.container.setControlsVisible(true)
    pet.modeButton.performClick(nil)
    precondition(pet.modePopover.isShown)
    pet.container.refreshHover(point: outside, now: 2, visible: true)
    precondition(pet.modePopover.isShown)
    pet.container.refreshHover(point: outside, now: 3, visible: true)
    precondition(!pet.container.controlsVisible && !pet.modePopover.isShown)
    print("PASS: hovering the keep-awake mode popover preserves its options and leaving both views dismisses it")
}

@MainActor
private func verifyHotCorners(defaults: UserDefaults) {
    let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let left = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
    for frames in [[primary, left], [left, primary]] {
        for frame in frames {
            for (corner, point) in [(ScreenCorner.topLeft, CGPoint(x: frame.minX, y: frame.maxY - 1)),
                                    (.topRight, CGPoint(x: frame.maxX - 1, y: frame.maxY - 1)),
                                    (.bottomLeft, frame.origin),
                                    (.bottomRight, CGPoint(x: frame.maxX - 1, y: frame.minY))] {
                let hit = CornerHit.at(point, screens: frames)
                precondition(hit == CornerHit(screen: frame, corner: corner))
                var dwell = CornerDwell()
                precondition(!dwell.triggered(at: hit, now: 0, allowed: true))
                precondition(!dwell.triggered(at: hit, now: 0.6, allowed: true))
                for i in 1...3 {
                    let start = Double(i) * 2
                    precondition(!dwell.triggered(at: nil, now: start, allowed: true))
                    precondition(!dwell.triggered(at: hit, now: start + 0.1, allowed: true))
                    precondition(!dwell.triggered(at: hit, now: start + 0.5, allowed: true))
                    precondition(dwell.triggered(at: hit, now: start + 0.7, allowed: true))
                    precondition(!dwell.triggered(at: hit, now: start + 0.8, allowed: true))
                }
                precondition(!dwell.triggered(at: nil, now: 7, allowed: true))
                precondition(!dwell.triggered(at: hit, now: 7.2, allowed: false))
                precondition(!dwell.triggered(at: hit, now: 7.9, allowed: true))
            }
        }
        precondition(CornerHit.at(CGPoint(x: 200, y: 899), screens: frames) == nil)
        precondition(CornerHit.at(CGPoint(x: 1440, y: 900), screens: frames)?.corner == .topRight)
    }
    for action in ShortcutAction.allCases {
        defaults.set([ScreenCorner.topLeft.rawValue: action.rawValue], forKey: HotCorners.preferenceKey)
        let restored = HotCorners(defaults: defaults)
        precondition(restored.isEnabled(.topLeft) == (action == .disconnectDisplays))
    }
    defaults.removeObject(forKey: HotCorners.preferenceKey)
    let settings = ShortcutSettingsController(hotKey: HotKey(defaults: defaults), defaults: defaults)
    for corner in ScreenCorner.allCases {
        let button = settings.cornerButtons[corner]!
        precondition(button.itemTitles == [L("None"), ShortcutAction.disconnectDisplays.title])
        precondition(!settings.hotCorners.isEnabled(corner))
        button.selectItem(at: 1)
        _ = button.sendAction(button.action, to: button.target)
        settings.refresh()
        precondition(button.indexOfSelectedItem == 1 && HotCorners(defaults: defaults).isEnabled(corner))
        button.selectItem(at: 0)
        _ = button.sendAction(button.action, to: button.target)
        precondition(!HotCorners(defaults: defaults).isEnabled(corner))
    }
    let corners = settings.hotCorners
    var fired: [CornerHit] = []
    corners.setEnabled(true, for: .topLeft)
    corners.onTrigger = { fired.append($0) }
    for (i, occupied) in [true, false].enumerated() {
        let start = Double(i)
        corners.sample(point: CGPoint(x: 300, y: 300), screens: [primary], now: start, dragging: false, reserved: { _ in occupied })
        for offset in [0.1, 0.7, 0.9] {
            corners.sample(point: CGPoint(x: 0, y: 899), screens: [primary], now: start + offset, dragging: false, reserved: { _ in occupied })
        }
        precondition(fired == (occupied ? [] : [CornerHit(screen: primary, corner: .topLeft)]))
    }
    corners.onTrigger = nil
    corners.reset()
    precondition(defaults.object(forKey: HotCorners.preferenceKey) == nil)

    for (corner, origin) in [(ScreenCorner.topLeft, CGPoint(x: -1920, y: 20)),
                             (.topRight, CGPoint(x: -24, y: 20)),
                             (.bottomLeft, CGPoint(x: -1920, y: 1076)),
                             (.bottomRight, CGPoint(x: -24, y: 1076))] {
        let region = CornerHit(screen: left, corner: corner).holdRegion(mainDisplayHeight: primary.height)
        precondition(region == CGRect(origin: origin, size: CGSize(width: 24, height: 24)))
        let motion = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                             mouseCursorPosition: CGPoint(x: region.midX, y: region.midY), mouseButton: .left)!
        motion.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        precondition(!BlackoutCountdown.leftCorner(motion, region: region))
        motion.location = CGPoint(x: region.maxX, y: region.midY)
        precondition(BlackoutCountdown.leftCorner(motion, region: region))
        precondition(!BlackoutCountdown.leftCorner(motion, region: nil))
        motion.setIntegerValueField(.eventSourceUserData, value: 0x41575045545243)
        precondition(!BlackoutCountdown.leftCorner(motion, region: region))
    }
    print("PASS: hot corners only disconnect displays, respect reserved corners, and cancel on local exit")
}

@MainActor
private func verifyShortcutRows(defaults: UserDefaults) {
    let actions = ShortcutAction.allCases
    defer { defaults.removeObject(forKey: HotKey.preferenceKey) }
    for mask in 0..<(1 << actions.count) {
        var saved: [String: Shortcut] = [:]
        for (index, action) in actions.enumerated() where mask & (1 << index) != 0 {
            saved[action.rawValue] = Shortcut(keyCode: UInt32(index), modifiers: Shortcut.initial.modifiers, keyLabel: "Key \(index)")
        }
        defaults.set(try! JSONEncoder().encode(saved), forKey: HotKey.preferenceKey)
        let settings = ShortcutSettingsController(hotKey: HotKey(defaults: defaults), defaults: defaults)
        for action in actions {
            let record = settings.recordButtons[action]!
            let clear = settings.clearButtons[action]!
            let shortcut = saved[action.rawValue]
            precondition(record.title == (shortcut?.display ?? L("Set shortcut…")), "shortcut \(action), mask \(mask)")
            precondition(clear.title.isEmpty && clear.image != nil && clear.imagePosition == .imageOnly)
            precondition(clear.isHidden == (shortcut == nil) && clear.isEnabled == (shortcut != nil),
                         "clear action \(action), mask \(mask)")
        }
    }
    print("PASS: shortcut rows keep text and clear glyph separate for every binding combination")
}

@MainActor
private func verifyControlIconStyles(_ settings: SettingsController, pet: PetController, defaults: UserDefaults) {
    let picker = settings.controlIconStylePopup
    precondition(pet.controlIconStyle == .line &&
                 picker.selectedItem?.representedObject as? String == pet.controlIconStyle.rawValue)
    defaults.set("unknown-style", forKey: PetControlIconStyle.preferenceKey)
    precondition(PetControlIconStyle.load(from: defaults) == .line)
    defaults.removeObject(forKey: PetControlIconStyle.preferenceKey)
    let surface = pet.modePopover.contentViewController!.view as! NSGlassEffectView
    let options = surface.contentView!.subviews.compactMap { $0 as? NSImageView }.filter { $0.frame.width == 18 }
    let modes: [PetControlIcon] = [.display, .system, .lid]
    let buttons = [pet.powerButton, pet.agentButton, pet.modeButton, pet.blackoutButton, pet.settingsButton]
    precondition(pet.modeMenu.items.count == modes.count && options.count == modes.count)
    pet.setKeepAwakeMode(.system)
    for (index, style) in PetControlIconStyle.allCases.enumerated() {
        let manual = index.isMultiple(of: 2)
        pet.setKeepAwakeState(manual: manual, holdingAssertion: true)
        pet.setAgentWatchEnabled(!manual)
        picker.selectItem(at: picker.indexOfItem(withRepresentedObject: style.rawValue))
        precondition(picker.sendAction(picker.action, to: picker.target))
        precondition(pet.controlIconStyle == style && pet.view.isAwake && pet.modeMenu.items[1].state == .on)
        precondition(pet.powerButton.state == (manual ? .on : .off) && pet.agentButton.state == (manual ? .off : .on))
        precondition(PetControlIconStyle.load(from: defaults) == style)
        let icons: [PetControlIcon] = [manual ? .power : .powerOff, manual ? .agentOff : .agent,
                                      .system, .blackout, .settings]
        for (button, icon) in zip(buttons, icons) {
            precondition(button.image === style.image(icon) && button.image?.size == NSSize(width: 24, height: 24))
            precondition(button.image?.isTemplate == (style == .line || icon == .powerOff || icon == .agentOff))
        }
        for (index, icon) in modes.enumerated() {
            let image = style.image(icon, size: 18)
            precondition(image.size == NSSize(width: 18, height: 18) && image.isTemplate == (style == .line))
            precondition(pet.modeMenu.items[index].image === image && options[index].image === image)
        }
        let previews = settings.controlIconPreview.arrangedSubviews.compactMap { $0 as? NSImageView }
        precondition(previews.count == 7)
        for (preview, icon) in zip(previews, PetControlIcon.previewIcons) {
            precondition(preview.image === style.image(icon, size: 20))
        }
    }
    pet.setKeepAwakeState(manual: false, holdingAssertion: false)
    pet.setAgentWatchEnabled(false)
    pet.setKeepAwakeMode(.display)
    print("PASS: companion icon styles update the preview, toolbar and mode picker without changing active states")
}

@MainActor
private func verifyEdgeDocking() {
    let suite = "Vela.edgeDock.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let pet = try! PetController(defaults: defaults)
    defer { pet.hide(); defaults.removePersistentDomain(forName: suite) }

    precondition(pet.edgeSnapEnabled && !pet.isDocked && pet.dockCollapseProgress == 0)
    let area = NSRect(x: 0, y: 100, width: 1512, height: 846)
    precondition(PetController.detectedSnapEdge(bodyMinX: 20, bodyMaxX: 62, in: area) == .left)
    precondition(PetController.detectedSnapEdge(bodyMinX: 1440, bodyMaxX: 1482, in: area) == .right)
    precondition(PetController.detectedSnapEdge(bodyMinX: 400, bodyMaxX: 442, in: area) == nil)

    if let screen = NSScreen.main {
        let oldX = screen.visibleFrame.maxX - pet.panel.frame.width - 6
        defaults.set(oldX, forKey: "petX")
        let legacy = try! PetController(defaults: defaults)
        precondition(!legacy.isDocked && abs(legacy.panel.frame.minX - oldX) < 0.5,
                     "An existing free-floating location must survive the upgrade")
        legacy.hide()
    }

    func visibleBody() -> (rect: NSRect, expectedWidth: CGFloat) {
        let artSize = pet.view.frame.width - pet.view.drawingPadding
        let span = PetController.bodyHorizontalSpan(size: Double(artSize), bodyBounds: pet.view.body.bounds,
                                                    drawingPadding: pet.view.drawingPadding)
        let bodyInContainer = NSRect(x: pet.view.frame.minX + span.minOffset, y: pet.view.frame.minY,
                                     width: span.width, height: pet.view.frame.height)
        return (bodyInContainer.intersection(pet.container.bounds), PetController.peekWidth(forBodyWidth: span.width))
    }

    for size in [24.0, 48.0, 96.0, 256.0, 512.0] {
        pet.resize(to: size)
        for edge in PetDockEdge.allCases {
            pet.dock(to: edge, collapse: true, suppressHoverAt: nil)
            pet.completeDockTransition()
            precondition(pet.dockedEdge == edge && pet.dockCollapseProgress == 1 && pet.controls.isHidden)
            let peek = visibleBody()
            precondition(abs(peek.rect.width - peek.expectedWidth) < 0.5,
                         "Unexpected peek width \(peek.rect.width) vs \(peek.expectedWidth) at size \(size)")
            let peekPoint = NSPoint(x: peek.rect.midX, y: pet.view.frame.midY)
            precondition(pet.container.hitTest(peekPoint) === pet.view)
            if size <= 96 {
                let desktopPoint = NSPoint(x: edge == .right ? 6 : pet.container.bounds.maxX - 6, y: pet.view.frame.midY)
                precondition(pet.container.hitTest(desktopPoint) == nil)
            }
            let clippedPoint = NSPoint(x: edge == .right ? pet.container.bounds.maxX + 4 : -4, y: pet.view.frame.midY)
            precondition(pet.container.hitTest(clippedPoint) == nil)
        }
    }

    for edge in PetDockEdge.allCases {
        pet.hide()
        pet.setShape(.blob)
        pet.show()
        pet.container.stopMonitoring()
        pet.dock(to: edge, suppressHoverAt: nil)
        pet.completeDockTransition()
        pet.setShape(.capsule)
        RunLoop.current.run(until: Date().addingTimeInterval(0.75))
        let peek = visibleBody()
        precondition(!pet.view.isMorphing && abs(peek.rect.width - peek.expectedWidth) < 0.5,
                     "The docked capsule must remain visible after the shape morph")
        for size in [NSSize(width: 480, height: 640), NSSize(width: 640, height: 480)] {
            let smallArea = NSRect(origin: pet.panel.frame.origin, size: size)
            pet.fitDockedPanel(in: smallArea)
            precondition(smallArea.contains(pet.panel.frame) && pet.petSize == 512 &&
                         pet.container.bounds.contains(pet.controls.frame))
            precondition(edge == .left ? pet.panel.frame.minX == smallArea.minX : pet.panel.frame.maxX == smallArea.maxX)
        }
    }
    pet.hide()
    pet.setShape(.blob)
    pet.resize(to: 48)
    pet.show()
    pet.container.stopMonitoring()
    pet.dock(to: .right, collapse: true, suppressHoverAt: nil)
    pet.completeDockTransition()
    let edgePoint = NSPoint(x: pet.container.bounds.maxX - 1, y: pet.view.frame.midY)
    pet.container.refreshHover(point: edgePoint, now: 1.0, visible: true)
    precondition(pet.container.controlsVisible)
    pet.completeDockTransition()
    precondition(pet.dockCollapseProgress == 0 && !pet.controls.isHidden)
    pet.container.refreshHover(point: edgePoint, now: 2.0, visible: true)
    precondition(pet.container.controlsVisible && pet.dockCollapseProgress == 0)
    let outside = NSPoint(x: -80, y: -80)
    pet.container.refreshHover(point: outside, now: 3.0, visible: true)
    pet.container.refreshHover(point: outside, now: 3.3, visible: true)
    pet.completeDockTransition()
    precondition(!pet.container.controlsVisible && pet.dockCollapseProgress == 1)

    let reopened = try! PetController(defaults: UserDefaults(suiteName: suite)!)
    defer { reopened.hide() }
    precondition(reopened.dockedEdge == .right && reopened.dockCollapseProgress == 1)

    pet.dock(to: .right)
    pet.completeDockTransition()
    pet.container.setControlsVisible(true)
    precondition(!pet.container.controlsVisible, "A dock snap must wait for pointer movement")
    pet.undockFromEdge()
    pet.container.setControlsVisible(true)
    precondition(pet.container.controlsVisible, "Undocking must clear the dock hover suppression")

    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        pet.dock(to: .left, collapse: true, suppressHoverAt: nil)
        pet.completeDockTransition()
        pet.container.setControlsVisible(true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        precondition(pet.dockCollapseProgress < 1 && pet.view.dockHop > 0,
                     "Pop-out animation should lift and advance the companion")
        RunLoop.current.run(until: Date().addingTimeInterval(0.28))
        precondition(pet.dockCollapseProgress == 0 && pet.view.dockHop == 0)
    }

    let remoteDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("vela-edge-settings-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: remoteDirectory) }
    let settings = SettingsController(hotKey: HotKey(defaults: defaults), pet: pet,
                                      watchSettings: WatchSettingsController(defaults: defaults),
                                      remoteSettings: RemoteSettingsController(files: .init(directory: remoteDirectory)),
                                      appearanceDefaults: defaults)
    defer { settings.window.close() }
    verifyControlIconStyles(settings, pet: pet, defaults: defaults)
    let selectedStyle = pet.controlIconStyle
    let savedLanguage = Localization.language
    let previewLanguage = PreviewLanguage()
    let color = LocalizationUI.label("Color")
    let colors = SettingsStyle.heading("Colors")
    for language in [VelaLanguage.english, .simplifiedChinese, .english] {
        previewLanguage.select(language)
        precondition(Localization.language == language)
        LocalizationUI.refresh(color)
        LocalizationUI.refresh(colors)
        precondition(color.stringValue == L("Color"))
        precondition((colors.subviews.first as? NSTextField)?.stringValue == L("Colors"))
        settings.refreshLocalizedState()
        precondition(settings.controlIconStylePopup.accessibilityLabel() == L("Icon theme"))
        precondition(settings.controlIconStylePopup.itemTitles == PetControlIconStyle.allCases.map(\.title))
        precondition(settings.controlIconStylePopup.selectedItem?.representedObject as? String == selectedStyle.rawValue)
        settings.window.setContentSize(NSSize(width: 740, height: 540))
        settings.navigationController.select(.appearance)
        settings.window.contentView!.layoutSubtreeIfNeeded()
        let content = settings.navigationController.pages[.appearance]!
        let document = content.scroll.documentView!
        let groups = content.stack.frame
        let frame = settings.edgeSnapSwitch.convert(settings.edgeSnapSwitch.bounds, to: document)
        precondition(frame.width > 0 && frame.minX >= groups.minX && frame.maxX <= groups.maxX + 1)
    }
    previewLanguage.restore()
    precondition(Localization.language == savedLanguage)
    settings.refreshLocalizedState()
    print("PASS: process-only language changes preserve both color labels and restore the initial language")
    pet.undockFromEdge()
    func verifySideGap(menuOnLeft: Bool) {
        let body = visibleBody().rect
        let measured = menuOnLeft ? body.minX - pet.controls.frame.maxX : pet.controls.frame.minX - body.maxX
        precondition(abs(measured - 8) < 0.01, "Unexpected side menu gap: \(measured)")
    }
    for position in [PetMenuPosition.left, .right] {
        let item = settings.menuPositionPicker.itemArray.first { $0.representedObject as? String == position.rawValue }!
        settings.menuPositionPicker.select(item)
        _ = settings.menuPositionPicker.sendAction(settings.menuPositionPicker.action, to: settings.menuPositionPicker.target)
        precondition(pet.menuPosition == position && defaults.string(forKey: "petMenuPosition") == position.rawValue)
        if let screen = NSScreen.main {
            pet.panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - pet.view.frame.midX,
                                             y: screen.visibleFrame.midY - pet.view.frame.midY))
        }
        for size in [24.0, 48.0, 96.0, 512.0] {
            pet.resize(to: size)
            verifySideGap(menuOnLeft: position == .left)
            let buttons = [pet.powerButton, pet.agentButton, pet.modeButton, pet.blackoutButton, pet.settingsButton]
            precondition(zip(buttons, buttons.dropFirst()).allSatisfy { $0.frame.minY > $1.frame.maxY })
            precondition(buttons.allSatisfy { pet.controls.contentView!.bounds.contains($0.frame) })
        }
        for edge in PetDockEdge.allCases {
            pet.dock(to: edge, collapse: false, suppressHoverAt: nil)
            pet.container.setControlsVisible(true)
            pet.completeDockTransition()
            verifySideGap(menuOnLeft: edge == .right)
            precondition(pet.container.bounds.contains(pet.controls.frame))
            pet.undockFromEdge()
        }
    }
    let restored = try! PetController(defaults: defaults)
    precondition(restored.menuPosition == .right)
    precondition(restored.controlIconStyle == selectedStyle && restored.modeButton.image === selectedStyle.image(.display))
    restored.hide()
    precondition(settings.edgeSnapSwitch.state == .on)
    pet.dock(to: .left, suppressHoverAt: nil)
    settings.edgeSnapSwitch.performClick(nil)
    precondition(!pet.edgeSnapEnabled && !pet.isDocked && settings.edgeSnapSwitch.state == .off)
    pet.toggleDockedEdge()
    let disabled = try! PetController(defaults: UserDefaults(suiteName: suite)!)
    defer { disabled.hide() }
    precondition(!pet.edgeSnapEnabled && !pet.isDocked && !disabled.edgeSnapEnabled && !disabled.isDocked)
    pet.resize(to: 64)
    func bodyOnScreen(_ pet: PetController) -> NSRect {
        let bounds = pet.view.shapeBounds
        let scale = CGFloat(pet.petSize) / 259
        return NSRect(x: pet.panel.frame.minX + pet.view.frame.midX + (bounds.minX - 114.27) * scale,
                      y: pet.panel.frame.minY + pet.view.frame.midY - (bounds.maxY - 114.27) * scale,
                      width: bounds.width * scale, height: bounds.height * scale)
    }
    for screen in NSScreen.screens {
        let area = screen.visibleFrame
        for position in [PetMenuPosition.below, .left, .right] {
            pet.setMenuPosition(position)
            for right in [false, true] {
                for top in [false, true] {
                    let body = bodyOnScreen(pet)
                    let x = right ? area.maxX - body.width + 3 : area.minX - 3
                    let y = top ? area.maxY - body.height + 3 : area.minY - 3
                    pet.panel.setFrameOrigin(NSPoint(x: pet.panel.frame.minX + x - body.minX,
                                                     y: pet.panel.frame.minY + y - body.minY))
                    pet.view.onDragEnd?()
                    let fitted = bodyOnScreen(pet)
                    precondition(abs(right ? fitted.maxX - area.maxX : fitted.minX - area.minX) < 1 &&
                                 abs(top ? fitted.maxY - area.maxY : fitted.minY - area.minY) < 1,
                                 "Companion contour missed the screen corner: \(fitted) in \(area)")
                    let menu = pet.controls.frame.offsetBy(dx: pet.panel.frame.minX, dy: pet.panel.frame.minY)
                    precondition(area.insetBy(dx: -1, dy: -1).contains(menu) && !menu.intersects(fitted))
                    let restored = try! PetController(defaults: defaults)
                    let reopenedBody = bodyOnScreen(restored)
                    precondition(abs(reopenedBody.minX - fitted.minX) < 1 && abs(reopenedBody.minY - fitted.minY) < 1)
                    restored.hide()
                }
            }
        }
    }
    pet.resetPreferences()
    settings.refresh()
    precondition(pet.menuPosition == .below && settings.menuPositionPicker.selectedItem?.representedObject as? String == "below")
    precondition(pet.edgeSnapEnabled && !pet.isDocked && pet.dockCollapseProgress == 0 &&
                 settings.edgeSnapSwitch.state == .on)
    print("PASS: screen-edge companion docking, clipped peek hit-testing, hover pop-out, persistence, and reset")
}

@MainActor
private func verifyRemoteAddresses() throws {
    let files = RemoteFiles(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: files.directory) }
    let controller = RemoteSettingsController(files: files)
    for page in SettingsPage.allCases {
        for visible in [false, true] {
            for minimized in [false, true] {
                let active = SettingsController.shouldPollRemote(page: page, visible: visible, miniaturized: minimized)
                controller.setPollingActive(active)
                precondition(controller.pollingActive == (page == .remote && visible && !minimized))
            }
        }
    }
    controller.setPollingActive(false)
    precondition(!controller.copyButton.isEnabled && !controller.browserButton.isEnabled)
    var config = RemoteConfiguration()
    config.password = try PasswordVerifier(password: UUID().uuidString)
    config.enabled = true
    try files.save(config)
    var status = RemoteHostStatus()
    status.state = "listening"
    let first = "https://192.0.2.1:8443", second = "https://[2001:db8::1]:8443"
    status.addresses = [first, second]
    try files.writeStatus(status)
    controller.refresh()
    controller.addressPicker.selectItem(at: 1)
    precondition(controller.currentAddress() == second)
    status.addresses.reverse()
    try files.writeStatus(status)
    precondition(controller.currentAddress() == second && controller.addressPicker.indexOfSelectedItem == 0)
    status.addresses = [first]
    try files.writeStatus(status)
    precondition(controller.currentAddress() == nil)
    precondition(controller.currentAddress() == first)
    config.enabled = false
    try files.save(config)
    precondition(controller.currentAddress() == nil)
    precondition(!controller.copyButton.isEnabled && !controller.browserButton.isEnabled)
    print("PASS: remote address selection, reordering, removal and disabled host")
}
