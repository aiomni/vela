import AppKit
import Carbon
import RemoteCore
import RemoteRTC
import VelaLocalization

/// A separate window can cover either the normal viewer or its native full-screen
/// Space. The existing renderer moves with its surface and keeps its video track.
@MainActor
final class ImmersiveWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    var pointer: ((NSEvent) -> Void)?
    let videoContainer = NSView()

    convenience init(frame: NSRect, safeAreaTop: CGFloat) {
        self.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = L("Immersive control")
        backgroundColor = .black
        hasShadow = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let root = NSView(frame: NSRect(origin: .zero, size: frame.size))
        contentView = root
        var content = root.bounds
        content.size.height -= safeAreaTop
        videoContainer.frame = content
        videoContainer.autoresizingMask = [.width, .height]
        root.addSubview(videoContainer)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // The video container handles the notch inset. The background covers the entire display.
        frameRect
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
             .rightMouseDown, .rightMouseUp, .rightMouseDragged,
             .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel:
            if let pointer { pointer(event) } else { super.sendEvent(event) }
        default: super.sendEvent(event)
        }
    }

    @discardableResult
    func showHint(computer: String) -> NSView {
        let view = videoContainer
        let hint = NSVisualEffectView()
        hint.material = .hudWindow
        hint.appearance = NSAppearance(named: .darkAqua)
        hint.blendingMode = .withinWindow
        hint.state = .active
        hint.wantsLayer = true
        hint.layer?.cornerRadius = 14
        hint.layer?.masksToBounds = true
        let title = NSTextField(labelWithString: L("Controlling {0}", computer))
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.maximumNumberOfLines = 1
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let shortcut = NSTextField(labelWithString: L("Hover at the top center for settings or exit. Press ⌃⌥Esc to return to this Mac."))
        shortcut.font = .systemFont(ofSize: 13)
        let stack = NSStackView(views: [title, shortcut])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.addSubview(stack)
        view.addSubview(hint)
        NSLayoutConstraint.activate([
            hint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hint.topAnchor.constraint(equalTo: view.topAnchor, constant: 30),
            hint.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
            title.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: hint.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: hint.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: hint.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: hint.bottomAnchor, constant: -14)
        ])
        guard isVisible else { return hint }
        NSAccessibility.post(element: hint, notification: .announcementRequested, userInfo: [
            .announcement: title.stringValue + ". " + shortcut.stringValue,
            .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak hint] in hint?.removeFromSuperview() }
        return hint
    }
}

@MainActor
final class ImmersivePresentation: NSObject, NSWindowDelegate, ImmersivePresenter {
    private let viewport: RemoteDesktopViewport
    private let owner: NSWindow
    private var window: ImmersiveWindow?
    private var displayID: CGDirectDisplayID?
    private var originalOptions: NSApplication.PresentationOptions?
    private var originalCursor: CGPoint?
    private var cursorHidden = false
    private var mouseDetached = false
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var observer: Any?
    var onKey: ((UInt16, CGEventType, NSEvent.ModifierFlags) -> Bool)?
    var onPointer: ((NSEvent, CGSize) -> Void)?
    var onInterrupt: (() -> Void)?
    var onExit: (() -> Void)?
    var onSettings: (() -> Void)?
    var onResume: (() -> Void)?
    var onSwipe: ((RemoteTrackpadSwipe, NSEvent.ModifierFlags) -> Void)?
    private let sessionUI: ViewerSessionView
    private let forwardsSwipes: Bool
    private var swipeCapture = ImmersiveSwipeCapture()
    private let shelf = ImmersiveShelf()
    private weak var hint: NSView?

    func handleShelf(_ event: NSEvent, position: CGPoint) -> Bool {
        let button = event.type == .scrollWheel ? 0 : event.buttonNumber
        let consumed = shelf.route(event.type, button: button, position: position, video: viewport.videoFrame)
        if shelf.expanded { hint?.removeFromSuperview() }
        return consumed
    }

    init(owner: NSWindow, viewport: RemoteDesktopViewport, sessionUI: ViewerSessionView) {
        self.sessionUI = sessionUI
        self.forwardsSwipes = sessionUI.supportsSwipes
        self.owner = owner
        self.viewport = viewport
    }

    static var hasPermissions: Bool { CGPreflightListenEventAccess() && CGPreflightPostEventAccess() }
    static var controlPermission: String {
        if #available(macOS 27.0, *) { return L("Device Control and Data Access") }
        return L("Accessibility")
    }

    static func checkPermissions(in window: NSWindow) -> Bool {
        let needsMonitoring = !CGPreflightListenEventAccess()
        guard needsMonitoring || !CGPreflightPostEventAccess() else { return true }
        let alert = NSAlert()
        alert.messageText = L("Allow Vela Connect to capture input")
        let permission = needsMonitoring ? L("Input Monitoring") : controlPermission
        alert.informativeText = L("Allow Vela Connect in System Settings → Privacy & Security → {0}. Immersive control sends input to the remote Mac only while its window is active. Reopen Vela Connect if needed, then try again.", permission)
        alert.addButton(withTitle: L("Open System Settings"))
        alert.addButton(withTitle: L("Cancel"))
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            if needsMonitoring { _ = CGRequestListenEventAccess() }
            else { _ = CGRequestPostEventAccess() }
            let pane = needsMonitoring ? "Privacy_ListenEvent" : "Privacy_Accessibility"
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                NSWorkspace.shared.open(url)
            }
        }
        return false
    }

    private var focused: Bool {
        guard NSApp.isActive, NSApp.modalWindow == nil, !IsSecureEventInputEnabled() else { return false }
        let target = window ?? owner
        return target.isKeyWindow && target.isVisible && target.attachedSheet == nil
    }

    var healthy: Bool {
        let local = DesktopSessionSnapshot.current()
        guard Self.hasPermissions, local.state == "local", local.loginDone else { return false }
        guard let window else { return focused }
        guard window.occlusionState.contains(.visible), let screen = window.screen,
              screen.frame == window.frame,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              number.uint32Value == displayID else { return false }
        if shelf.paused {
            return NSApp.isActive && window.isVisible && (window.isKeyWindow || sessionUI.options.isShown)
        }
        guard focused, let tap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    func start(computer: String) throws {
        if let window, shelf.paused, let displayID, healthy, focused {
            releaseCapture()
            shelf.setPaused(false)
            try capture(in: window, display: displayID)
            return
        }
        guard window == nil, healthy, let screen = owner.screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let cursor = CGEvent(source: nil)?.location else {
            throw RemoteError.message(L("Keep Vela Connect in front and close any secure input fields before trying again."))
        }
        let display = number.uint32Value
        displayID = display
        let bounds = CGDisplayBounds(display)
        guard !bounds.isEmpty else { throw RemoteError.message(L("The display is no longer available.")) }
        let stage = ImmersiveWindow(frame: screen.frame, safeAreaTop: screen.safeAreaInsets.top)
        window = stage
        stage.delegate = self
        originalOptions = NSApp.presentationOptions
        stage.setFrame(screen.frame, display: false)
        viewport.presentVideo(in: stage.videoContainer)
        stage.makeKeyAndOrderFront(nil)
        originalCursor = cursor
        try capture(in: stage, display: display)
        hint = stage.showHint(computer: computer)
        shelf.onExit = { [weak self] in self?.onExit?() }
        shelf.onSettings = { [weak self] in
            guard let self else { return }
            if self.shelf.paused { self.toggleSettings() } else { self.onSettings?() }
        }
        shelf.onResume = { [weak self] in self?.requestResume() }
        viewport.onImmersiveLayout = { [weak shelf] frame in shelf?.position(in: frame) }
        shelf.position(in: viewport.videoFrame)
        stage.videoContainer.addSubview(shelf)
    }

    private func capture(in stage: ImmersiveWindow, display: CGDirectDisplayID) throws {
        let bounds = CGDisplayBounds(display)
        NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableProcessSwitching, .disableCursorLocationAssistance]
        stage.pointer = { [weak self] event in
            guard let self else { return }
            guard self.focused, event.cgEvent?.getIntegerValueField(.eventSourceUserData) != DesktopInput.generatedEventTag else {
                self.onInterrupt?()
                return
            }
            self.onPointer?(event, self.viewport.videoSize)
        }
        guard window === stage, focused, viewport.videoSize.width > 0, viewport.videoSize.height > 0, installInputTap() else {
            throw RemoteError.message(L("Keyboard capture failed. Check Vela Connect permissions and try again."))
        }
        let pointerFailure = RemoteError.message(L("The pointer could not be confined to the remote desktop."))
        guard CGDisplayHideCursor(display) == .success else { throw pointerFailure }
        cursorHidden = true
        guard CGAssociateMouseAndMouseCursorPosition(0) == .success else { throw pointerFailure }
        mouseDetached = true
        guard CGWarpMouseCursorPosition(CGPoint(x: bounds.midX, y: bounds.midY)) == .success else { throw pointerFailure }
    }

    func refreshLanguage() { shelf.refreshLanguage() }

    func setResumeEnabled(_ enabled: Bool) {
        shelf.resume.isEnabled = enabled
        sessionUI.resume.isEnabled = enabled
    }

    func showSettings() {
        guard let stage = window, focused, let displayID else { onInterrupt?(); return }
        stage.pointer = nil
        shelf.setPaused(true)
        let local = shelf.settings.convert(NSPoint(x: shelf.settings.bounds.midX, y: shelf.settings.bounds.midY), to: nil)
        let bounds = CGDisplayBounds(displayID)
        let cursor = CGPoint(x: bounds.minX + local.x, y: bounds.minY + stage.frame.height - local.y)
        releaseCapture(cursor: cursor)
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        observer = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.shelf.paused, event.keyCode == kVK_Escape,
                  event.modifierFlags.intersection([.control, .option, .command, .shift]) == [.control, .option] else {
                return event
            }
            self.onExit?()
            return nil
        }
        toggleSettings()
    }

    private func toggleSettings() {
        sessionUI.toggleOptions(from: shelf.settings, context: .immersive) { [weak self] in self?.requestResume() }
    }

    private func requestResume() {
        guard shelf.paused, NSApp.isActive, let window else { return }
        sessionUI.options.close()
        window.makeKey()
        guard focused else { onInterrupt?(); return }
        onResume?()
    }

    private func installInputTap() -> Bool {
        // Never disable system emergency shortcuts. Only filter keystrokes while
        // this viewer owns the foreground, before menu shortcuts are evaluated.
        var events: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        if forwardsSwipes { events += [DesktopTrackpad.swipeType, DesktopTrackpad.markerType] }
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let capture = Unmanaged<ImmersivePresentation>.fromOpaque(context).takeUnretainedValue()
                let consume = MainActor.assumeIsolated { capture.handle(type, event: event) }
                return consume ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return false }
        tapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        // A physical key reaching the AppKit menu path means the filter stopped
        // working. Fail locally instead of forwarding it twice or quitting the app.
        observer = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true else { return event }
            self.onInterrupt?()
            return ImmersiveInput.isSystemShortcut(event.keyCode, flags: event.modifierFlags) ? event : nil
        }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    private func handle(_ type: CGEventType, event: CGEvent) -> Bool {
        guard type != .tapDisabledByTimeout, type != .tapDisabledByUserInput, window != nil, focused,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
              event.getIntegerValueField(.eventSourceUserData) != DesktopInput.generatedEventTag else {
            onInterrupt?()
            return false
        }
        let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
        if type == DesktopTrackpad.swipeType || type == DesktopTrackpad.markerType {
            guard forwardsSwipes else { return false }
            switch swipeCapture.accept(event) {
            case .local: return false
            case .marker: return true
            case .forward(let swipe): onSwipe?(swipe, flags); return true
            }
        }
        guard let code = UInt16(exactly: event.getIntegerValueField(.keyboardEventKeycode)) else { return false }
        return onKey?(code, type, flags) ?? false
    }

    func windowDidResignKey(_ notification: Notification) {
        if !shelf.paused { onInterrupt?() }
    }
    func windowWillClose(_ notification: Notification) { onInterrupt?() }

    private func releaseCapture(cursor: CGPoint? = nil) {
        swipeCapture = ImmersiveSwipeCapture()
        if let observer { NSEvent.removeMonitor(observer); self.observer = nil }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes); self.tapSource = nil }
        if let tap { CFMachPortInvalidate(tap); self.tap = nil }
        if mouseDetached {
            if let target = cursor ?? originalCursor, NSApp.isActive { CGWarpMouseCursorPosition(target) }
            CGAssociateMouseAndMouseCursorPosition(1)
            mouseDetached = false
        }
        if cursorHidden { CGDisplayShowCursor(displayID ?? CGMainDisplayID()); cursorHidden = false }
    }

    func stop() {
        let stage = window
        stage?.delegate = nil
        stage?.pointer = nil
        if shelf.paused { sessionUI.options.close() }
        shelf.removeFromSuperview()
        releaseCapture()
        displayID = nil
        if let originalOptions { NSApp.presentationOptions = originalOptions; self.originalOptions = nil }
        viewport.restoreVideo()
        let returnFocus = stage?.isKeyWindow == true && NSApp.isActive
        stage?.orderOut(nil)
        window = nil
        if returnFocus { owner.makeKeyAndOrderFront(nil) }
    }
}
