import AppKit
import LocalAuthentication
import IOKit
import LocalAuthenticationEmbeddedUI
import QuartzCore
import RemoteCore
import RemoteRTC
import VelaLocalization

@MainActor
final class BlackoutPrivacyScreen: NSObject {
    final class Panel: NSPanel {
        var controls: NSStackView?
        var unlockButton: NSButton?
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }

        func setUnlockReady(_ ready: Bool) {
            guard let unlockButton else { return }
            unlockButton.isEnabled = ready
            defaultButtonCell = ready ? unlockButton.cell as? NSButtonCell : nil
            if ready { makeFirstResponder(unlockButton) }
        }
    }

    private var presentation: (displayID: UInt32, panel: Panel)?
    private var messages: [NSTextField] = []
    private var screenObserver: NSObjectProtocol?
    private var right: LARight?
    private var closed = false
    private let originalScreenFrame = BlackoutCountdown.transitionCoverFrame(NSScreen.screens.map(\.frame))
    private let defaults: UserDefaults
    private let idleDisconnect: () throws -> Void
    private var idleTimer: Task<Void, Never>?
    private var showing = false
    private let restore: (Bool, String?) async -> Bool

    init(defaults: UserDefaults, idleDisconnect: @escaping () throws -> Void, restore: @escaping (Bool, String?) async -> Bool) {
        self.defaults = defaults
        self.idleDisconnect = idleDisconnect
        self.restore = restore
    }

    static var canAuthenticate: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    func prepare(on displayID: UInt32) async throws {
        for _ in 0..<50 {
            guard !closed else { throw CancellationError() }
            if let screen = Self.currentScreens()[displayID] {
                let panel = makePanel(screen: screen)
                panel.controls?.isHidden = true
                presentation = (displayID, panel)
                panel.orderFrontRegardless()
                panel.displayIfNeeded()
                screenObserver = NotificationCenter.default.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.screenParametersChanged() }
                }
                CATransaction.flush()
                try await Task.sleep(for: .milliseconds(100))
                guard !closed, panel.isVisible, Self.currentScreens()[displayID]?.frame == panel.frame else { break }
                return
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw RemoteError.message("The physical display privacy screen could not be opened.")
    }

    func show(reconnect: () async throws -> Void, didPresent: () throws -> Void) async {
        guard !showing else { return }
        showing = true
        defer { showing = false }
        guard !closed, let (id, panel) = presentation, panel.controls?.isHidden == true,
              panel.isVisible, Self.currentScreens()[id]?.frame == panel.frame else {
            if !closed { _ = await restore(false, "privacy-window-unavailable") }
            return
        }
        let transition = BlackoutCountdown()
        defer { transition.stop() }
        var failure = "display-reconnect"
        do {
            try transition.coverDisplayTransition(retaining: originalScreenFrame)
            try await reconnect()
            guard !closed else { return }
            failure = "privacy-window-unavailable"
            guard let screen = Self.currentScreens()[id] else {
                throw RemoteError.message("The physical display privacy screen could not be opened.")
            }
            panel.setFrame(screen.frame, display: true)
            panel.controls?.isHidden = false
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
            panel.displayIfNeeded()
            let bounds = CGDisplayBounds(id)
            CGWarpMouseCursorPosition(CGPoint(x: bounds.midX, y: bounds.midY))
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(100))
            guard !closed else { return }
            try didPresent()
            panel.setUnlockReady(true)
            startIdleTimer()
        } catch {
            guard !closed else { return }
            _ = await restore(false, failure)
        }
    }

    private static func localIdleSeconds() -> TimeInterval {
        // IOHIDSystem also observes physical input while the system password field has secure keyboard focus.
        let hid = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        if hid != 0 {
            defer { IOObjectRelease(hid) }
            if let ns = IORegistryEntryCreateCFProperty(hid, "HIDIdleTime" as CFString,
                                                        kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber {
                return ns.doubleValue / 1_000_000_000
            }
        }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: UInt32.max)!)
    }

    private func startIdleTimer() {
        idleTimer?.cancel()
        let presentedAt = ProcessInfo.processInfo.systemUptime
        idleTimer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, !closed, let panel = presentation?.panel else { return }
                let source: PrivacyScreenPowerSource = PowerSafetyMonitor.battery()?.onBattery == true ? .battery : .adapter
                guard PrivacyScreenPowerSource.expired(minutes: source.minutes(in: defaults),
                    sincePresentation: ProcessInfo.processInfo.systemUptime - presentedAt, sinceInput: Self.localIdleSeconds()) else { continue }
                let pending = right
                right = nil
                if let pending { Task { await pending.deauthorize() } }
                panel.setUnlockReady(false)
                panel.controls?.isHidden = true
                messages.forEach { $0.stringValue = "" }
                panel.displayIfNeeded()
                CATransaction.flush()
                do { try idleDisconnect() }
                catch { _ = await restore(false, "privacy-idle-disconnect-unavailable") }
                return
            }
        }
    }

    private static func currentScreens() -> [UInt32: NSScreen] {
        var screens: [UInt32: NSScreen] = [:]
        for screen in NSScreen.screens {
            if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                screens[id.uint32Value] = screen
            }
        }
        return screens
    }

    private func makePanel(screen: NSScreen) -> Panel {
        let panel = Panel(contentRect: NSRect(origin: .zero, size: screen.frame.size), styleMask: [.borderless],
                          backing: .buffered, defer: false, screen: screen)
        panel.setFrame(screen.frame, display: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.isOpaque = true
        panel.backgroundColor = .black
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.title = L("Vela Privacy Screen")
        let content = NSView()
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.cgColor
        panel.contentView = content
        let icon = NSImageView(image: NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 48, weight: .light)
        icon.contentTintColor = .secondaryLabelColor
        let heading = NSTextField(labelWithString: L("Vela Privacy Screen"))
        heading.font = .systemFont(ofSize: 30, weight: .semibold)
        let hint = NSTextField(labelWithString: L("Use Touch ID or your Mac password to restore these displays."))
        hint.textColor = .secondaryLabelColor
        let button = NSButton(title: L("Unlock Physical Displays…"), target: self, action: #selector(unlock(_:)))
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.isEnabled = false
        panel.unlockButton = button
        let message = NSTextField(labelWithString: "")
        message.textColor = .secondaryLabelColor
        messages.append(message)
        let stack = NSStackView(views: [icon, heading, hint, button, message])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        panel.controls = stack
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
        return panel
    }

    @objc private func unlock(_ sender: NSButton) {
        guard !closed, right == nil, sender.isEnabled, let panel = sender.window as? Panel else { return }
        let authorization = LARight()
        right = authorization
        panel.setUnlockReady(false)
        messages.forEach { $0.stringValue = "" }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        Task { [weak self, weak panel] in
            guard let self, let panel, !closed, right === authorization else { return }
            do {
                try await authorization.authorize(localizedReason: L("Unlock this Mac’s physical displays."), in: panel)
                guard !closed, right === authorization else { return }
                if authorization.state == .authorized {
                    idleTimer?.cancel()
                    if await restore(true, nil) { return }
                }
            } catch {
                // Cancellation and authentication failures leave the privacy screen up.
            }
            guard !closed, right === authorization else { return }
            startIdleTimer()
            right = nil
            messages.forEach { $0.stringValue = L("Displays are still protected. Try again.") }
            panel.setUnlockReady(true)
        }
    }

    private func screenParametersChanged() {
        if let (id, panel) = presentation, let screen = Self.currentScreens()[id] {
            panel.setFrame(screen.frame, display: true)
        }
    }

    func close() {
        closed = true
        idleTimer?.cancel()
        idleTimer = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        presentation?.panel.close()
        presentation = nil
        messages.removeAll()
        right = nil
    }
}
