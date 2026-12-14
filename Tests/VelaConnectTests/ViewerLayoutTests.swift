import AppKit
import RemoteCore
import VelaLocalization
@testable import VelaConnect
import Testing

/// Exercise the actual window and toolbar, without ordering a window on screen,
/// opening a connection, loading credentials, or capturing a real desktop.
struct ViewerLayoutTests {
    @MainActor
    private func snapshot(_ view: NSView, _ name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["VELA_VIEWER_PREVIEWS"] else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url.appendingPathComponent(name + ".png"))
    }

    @MainActor
    @Test(arguments: VelaLanguage.allCases, [false, true])
    func viewerLayouts(language: VelaLanguage, dark: Bool) throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        let appearance: NSAppearance.Name = dark ? .darkAqua : .aqua
        defaults.setVolatileDomain([Localization.preferenceKey: language.rawValue], forName: UserDefaults.argumentDomain)
        let welcome = ViewerWelcome()
        let window = ViewerWindow(welcome: welcome)
        window.appearance = NSAppearance(named: appearance)
        let frame = try #require(welcome.superview)
        frame.layoutSubtreeIfNeeded()
        #expect(welcome.address.frame.width > 280)
        #expect(welcome.connect.frame.width > 330)
        #expect(welcome.cancel.isHidden)
        let suffix = "-" + language.rawValue + (dark ? "-dark" : "-light")
        try snapshot(frame, "welcome" + suffix)
        #expect(welcome.remember.state == .off)
        let expiry = Date().addingTimeInterval(3600)
        let recent = [
            ViewerDevice(address: "192.0.2.10:8443", name: "MacBook Pro", expires: expiry),
            ViewerDevice(address: "[2001:db8::25]:8443", name: "Mac Studio", expires: expiry),
            ViewerDevice(address: "192.0.2.12:8443", name: "Mac mini")
        ]
        welcome.showRecent(recent)
        frame.layoutSubtreeIfNeeded()
        #expect(welcome.showingRecent)
        #expect(!welcome.devices.isHidden)
        #expect(welcome.devices.rows.count == 3)
        #expect(welcome.devices.rows[0].open.frame.width > 280)
        #expect(welcome.devices.rows[0].more.bounds.width >= 28)
        #expect(welcome.devices.rows[0].open.frame.maxX <= welcome.devices.rows[0].more.frame.minX)
        try snapshot(frame, "devices" + suffix)
        var selection: (String, Bool)?
        welcome.devices.onSelect = { selection = ($0.address, $1) }
        welcome.devices.rows[0].open.performClick(nil)
        #expect(selection?.0 == recent[0].address && selection?.1 == true)
        welcome.devices.rows[2].open.performClick(nil)
        #expect(selection?.0 == recent[2].address && selection?.1 == false)
        let multiple = recent + (20...25).map { ViewerDevice(address: "192.0.2.\($0):8443", name: String(repeating: "Studio", count: 40)) }
        welcome.showRecent(multiple)
        frame.layoutSubtreeIfNeeded()
        let last = try #require(welcome.devices.rows.last)
        #expect(last.open.frame.width > 280)
        #expect(welcome.devices.bounds.height <= 180)
        #expect(last.scrollToVisible(last.bounds))
        #expect(last.visibleRect.height >= last.bounds.height - 1)
        #expect(last.open.frame.maxX <= last.more.frame.minX)
        welcome.showForm(address: recent[0].address, remembered: true)
        #expect(welcome.remember.state == .on)
        #expect(welcome.password.stringValue.isEmpty)
        #expect(!welcome.showingRecent)
        welcome.password.stringValue = "fixture"
        welcome.address.stringValue = recent[2].address
        welcome.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: welcome.address))
        #expect(welcome.remember.state == .off && welcome.password.stringValue.isEmpty)
        welcome.showForm(address: recent[0].address, remembered: true)
        welcome.setConnecting(true)
        welcome.paired.title = L("Connect to {0}", "Studio")
        welcome.paired.isHidden = false
        welcome.presence.stringValue = L("Cloud service online")
        welcome.presence.isHidden = false
        frame.layoutSubtreeIfNeeded()
        #expect(!welcome.cancel.isHidden)
        #expect(!welcome.connect.isEnabled)
        #expect(!welcome.devices.rows[0].open.isEnabled)
        #expect(!welcome.devices.rows[0].more.isEnabled)
        #expect(!welcome.remember.isEnabled)
        #expect(welcome.cancel.frame.width > 56)
        try snapshot(frame, "busy" + suffix)
        welcome.setConnecting(false)
        let video = PreviewDesktop()
        let session = ViewerSessionView(viewport: video)
        var displays = ViewerDisplayMenu()
        displays.update(session.display, displays: [RemoteDisplay(id: 1, name: "Main Display", width: 3420, height: 2214)], selected: 1)
        session.status.stringValue = L("Click the screen to control")
        session.metrics.stringValue = "H264 · " + L("Adaptive streaming")
        window.showSession(session, computer: "MacBook Pro")
        let root = try #require(session.superview)
        window.subtitle = "192.0.2.10"
        session.supportsSwipes = true
        session.setConnected(true)
        root.layoutSubtreeIfNeeded()
        #expect(session.toolbar.items.count == 9)
        #expect(video.bounds.height > session.bounds.height - 48)
        #expect(abs(video.bounds.width - session.bounds.width) <= 1)
        window.setFrame(NSRect(x: 0, y: 0, width: 1464, height: 879), display: false)
        root.layoutSubtreeIfNeeded()
        #expect(video.bounds.height >= 780)
        try snapshot(root, "session" + suffix)
        let options = try #require(session.options.contentViewController?.view)
        options.setFrameSize(options.fittingSize)
        options.layoutSubtreeIfNeeded()
        #expect(options.bounds.height > 150)
        #expect(options.bounds.width < 375)
        let panel = NSWindow(contentRect: options.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        panel.appearance = window.appearance
        panel.isReleasedWhenClosed = false
        panel.contentView = options
        options.layoutSubtreeIfNeeded()
        try snapshot(try #require(options.superview), "options" + suffix)
        let sessionHeight = options.bounds.height
        for (context, key) in [(ViewerSessionView.SettingsContext.welcome, "connection-options"),
                               (ViewerSessionView.SettingsContext.immersive, "shelf-options")] {
            session.prepareOptions(context)
            panel.setContentSize(options.fittingSize)
            options.layoutSubtreeIfNeeded()
            #expect(options.bounds.height > 120)
            #expect(session.pair.isHidden)
            if context == .welcome { #expect(options.bounds.height < sessionHeight) }
            try snapshot(try #require(options.superview), key + suffix)
        }
        session.prepareOptions(.session)
        #expect(!session.pair.isHidden)
        panel.contentView = nil
        panel.close()
        window.setContentSize(window.contentMinSize)
        session.toggleEditor()
        session.restore.isHidden = false
        root.layoutSubtreeIfNeeded()
        #expect(session.text.bounds.width > 420)
        #expect(video.bounds.height > 320)
        try snapshot(root, "compact" + suffix)
        let visible = session.toolbar.visibleItems?.map { $0.itemIdentifier.rawValue } ?? []
        #expect(visible.contains("settings"))
        #expect(visible.contains("disconnect"))
        #expect(visible.contains("immersive"))
        let picker = try #require(session.toolbar.items.first { $0.itemIdentifier.rawValue == "display" })
        let choices = try #require(picker.menuFormRepresentation?.submenu)
        let screens = [RemoteDisplay(id: 1, name: "Main Display", width: 3420, height: 2214),
                       RemoteDisplay(id: 2, name: "Studio", width: 1920, height: 1080)]
        displays.update(session.display, displays: screens, selected: 1)
        session.menuNeedsUpdate(choices)
        #expect(choices.numberOfItems == 2)
        choices.performActionForItem(at: 1)
        #expect(ViewerDisplayMenu.selectedID(in: session.display) == 2)
        let replacement = RemoteDisplay(id: 3, name: "Studio", width: 1920, height: 1080)
        displays.update(session.display, displays: [screens[0], replacement], selected: 1)
        choices.performActionForItem(at: 1)
        #expect(ViewerDisplayMenu.selectedID(in: session.display) == 1)
        let next: VelaLanguage = language == .english ? .simplifiedChinese : .english
        let before = session.immersive.title
        welcome.password.stringValue = "temporary"
        session.text.isHidden = true
        session.secureText.isHidden = false
        session.secureText.stringValue = "test"
        session.zoom.selectItem(at: 2)
        defaults.setVolatileDomain([Localization.preferenceKey: next.rawValue], forName: UserDefaults.argumentDomain)
        welcome.refreshLanguage()
        session.refreshLanguage()
        #expect(session.immersive.title != before)
        #expect(session.immersive.title == L("Immersive control"))
        #expect(session.secureText.stringValue == "test")
        #expect(welcome.password.stringValue == "temporary")
        #expect(session.zoom.selectedItem?.representedObject as? String == "1.5")
        #expect(welcome.cancel.title == L("Cancel"))
        #expect(session.send.title == L("Send text"))
        let zoomItem = try #require(session.toolbar.items.first { $0.itemIdentifier.rawValue == "zoom" })
        let zoomChoices = try #require(zoomItem.menuFormRepresentation?.submenu)
        session.menuNeedsUpdate(zoomChoices)
        #expect(zoomChoices.numberOfItems == 5)
        #expect(zoomChoices.item(at: 2)?.state == .on)
        defaults.setVolatileDomain([Localization.preferenceKey: language.rawValue], forName: UserDefaults.argumentDomain)
        welcome.password.stringValue = ""
        session.closeEditor()
        #expect(session.secureText.stringValue.isEmpty)
        window.showWelcome(welcome)
        #expect(welcome.address.stringValue == "192.0.2.10:8443")
        #expect(window.toolbar == nil)
        window.showSession(session, computer: "MacBook Pro")
        #expect(window.toolbar === session.toolbar)
        window.close()
        let stage = ImmersiveWindow(frame: NSRect(x: 0, y: 0, width: 760, height: 440), safeAreaTop: 0)
        let desktop = PreviewDesktop(frame: stage.videoContainer.bounds)
        stage.videoContainer.addSubview(desktop)
        let shelf = ImmersiveShelf()
        let videoFrame = NSRect(x: 40, y: 0, width: 680, height: 440)
        shelf.position(in: videoFrame)
        stage.videoContainer.addSubview(shelf)
        _ = shelf.route(.mouseMoved, button: 0, position: .init(x: 0.5, y: 0), video: videoFrame)
        stage.videoContainer.layoutSubtreeIfNeeded()
        #expect(shelf.expanded)
        try snapshot(stage.videoContainer, "shelf" + suffix)
        shelf.setPaused(true)
        #expect(!shelf.resume.isHidden && !shelf.settings.isHidden)
        #expect(!shelf.settings.frame.intersects(shelf.resume.frame))
        try snapshot(stage.videoContainer, "paused" + suffix)
        shelf.setPaused(false)
        #expect(!shelf.expanded && shelf.resume.isHidden)
        stage.close()
    }
}

private final class PreviewDesktop: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        let width = min(bounds.width, bounds.height * 3420 / 2214)
        let height = width * 2214 / 3420
        let screen = NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        NSGradient(colors: [.systemCyan, .systemBlue, .systemIndigo])?.draw(in: screen, angle: -55)
        // A generated wallpaper makes letterboxing and the top-center hover target visible.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: screen).addClip()
        for (index, color) in [NSColor.systemMint, .systemBlue, .systemPurple, .systemIndigo].enumerated() {
            let wave = NSBezierPath()
            let y = screen.midY - CGFloat(index) * height * 0.12
            wave.move(to: NSPoint(x: screen.minX, y: y + height * 0.20))
            wave.curve(to: NSPoint(x: screen.maxX, y: y + height * 0.32),
                       controlPoint1: NSPoint(x: screen.minX + width * 0.36, y: y - height * 0.76),
                       controlPoint2: NSPoint(x: screen.maxX - width * 0.34, y: y + height * 0.48))
            wave.line(to: NSPoint(x: screen.maxX, y: screen.minY))
            wave.line(to: screen.origin)
            wave.close()
            NSGradient(colors: [.systemIndigo, color, .systemBlue])?.draw(in: wave, angle: 20)
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

extension ViewerLayoutTests {
    /// Opt-in, synchronous AppKit check. Show the real popover with animations
    /// disabled and no activation, event synthesis or desktop capture.
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VELA_TEST_VIEWER_POPOVER"] == "1"))
    func settingsPresentation() throws {
        _ = NSApplication.shared
        let welcome = ViewerWelcome()
        let window = ViewerWindow(welcome: welcome)
        let session = ViewerSessionView(viewport: NSView())
        window.alphaValue = 0
        window.orderBack(nil)
        let stage = ImmersiveWindow(frame: window.frame, safeAreaTop: 0)
        stage.alphaValue = 0
        session.options.animates = false
        defer {
            session.options.close()
            stage.close()
            window.close()
        }
        #expect(window.isVisible)
        welcome.password.stringValue = "fixture"
        session.toggleOptions(from: welcome.settings, context: .welcome)
        #expect(session.options.isShown)
        #expect(session.pair.isHidden && session.resume.isHidden)
        session.toggleOptions(from: welcome.settings, context: .welcome)
        #expect(!session.options.isShown)
        #expect(welcome.password.stringValue == "fixture")
        window.showSession(session, computer: "Fixture")
        session.layoutSubtreeIfNeeded()
        let button = try #require(session.toolbar.items.first { $0.itemIdentifier.rawValue == "settings" }?.view as? NSButton)
        button.sendAction(button.action, to: button.target)
        #expect(session.options.isShown)
        #expect(!session.pair.isHidden && session.resume.isHidden)
        session.options.close()
        let shelf = ImmersiveShelf()
        stage.videoContainer.addSubview(shelf)
        shelf.position(in: stage.videoContainer.bounds)
        shelf.setPaused(true)
        stage.orderBack(nil)
        var resumed = 0
        session.toggleOptions(from: shelf.settings, context: .immersive) {
            resumed += 1
            session.options.close()
        }
        #expect(session.options.isShown)
        #expect(session.pair.isHidden && !session.resume.isHidden)
        session.resume.sendAction(session.resume.action, to: session.resume.target)
        #expect(resumed == 1)
        #expect(!session.options.isShown)
    }
}
