import AppKit
import RemoteCore
import VelaLocalization

@MainActor
protocol ImmersivePresenter: AnyObject {
    var healthy: Bool { get }
    var onKey: ((UInt16, CGEventType, NSEvent.ModifierFlags) -> Bool)? { get set }
    var onPointer: ((NSEvent, CGSize) -> Void)? { get set }
    var onInterrupt: (() -> Void)? { get set }
    var onExit: (() -> Void)? { get set }
    var onSettings: (() -> Void)? { get set }
    var onResume: (() -> Void)? { get set }
    func showSettings()
    func setResumeEnabled(_ enabled: Bool)
    func refreshLanguage()
    var onSwipe: ((RemoteTrackpadSwipe, NSEvent.ModifierFlags) -> Void)? { get set }
    func handleShelf(_ event: NSEvent, position: CGPoint) -> Bool
    func start(computer: String) throws
    func stop()
}

/// One instance per explicit request. Neither a reconnect nor an old receipt can
/// re-arm the keyboard, even when the user stays on the same display.
@MainActor
final class ImmersiveControl: NSObject {
    private enum Phase { case idle, requesting, presenting, controlling, settings, stopped }
    private var phase: Phase = .idle
    private var lease: ImmersiveLease
    private var input = ImmersiveInput(position: .zero)
    private let computer: String
    private let presentation: ImmersivePresenter
    private let sessionReady: () -> Bool
    private let send: (RemoteInput) -> Bool
    private let didEnd: (String?) -> Void
    private var timer: Timer?
    private var pendingMonitor: Any?
    private var pendingMove: RemoteInput?
    private var lastMove = -TimeInterval.infinity
    private var moveScheduled = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private(set) var didEnter = false
    var inSettings: Bool { phase == .settings }
    func refreshLanguage() { presentation.refreshLanguage() }
    var requesting: Bool { phase == .requesting }
    var displayID: UInt32 { lease.displayID }

    init(displayID: UInt32, computer: String, presentation: ImmersivePresenter,
         sessionReady: @escaping () -> Bool, send: @escaping (RemoteInput) -> Bool,
         didEnd: @escaping (String?) -> Void) {
        self.lease = ImmersiveLease(displayID: displayID, now: ProcessInfo.processInfo.systemUptime)
        self.computer = computer
        self.presentation = presentation
        self.sessionReady = sessionReady
        self.send = send
        self.didEnd = didEnd
        super.init()
    }

    func start() {
        guard phase == .idle else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(interrupted(_:)), name: event, object: nil)
        }
        for event in [NSApplication.willResignActiveNotification, NSApplication.willTerminateNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(interrupted(_:)), name: event, object: nil)
        }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkConnection() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        requestControl()
    }

    private func requestControl() {
        phase = .requesting
        // A user who has moved on while waiting for the host must never be pulled into capture.
        pendingMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.stop()
            return event
        }
        checkConnection()
    }

    /// The popover is ordinary local AppKit UI. Release the current lease in
    /// full. Closing it, or receiving a delayed receipt, cannot resume input.
    private func showSettings() {
        guard phase == .controlling else { return }
        phase = .settings
        pendingMove = nil
        guard send(lease.tag(RemoteInput(type: "release"))) else { channelFailed(); return }
        presentation.setResumeEnabled(sessionReady())
        presentation.showSettings()
    }

    private func resume() {
        guard inSettings, sessionReady(), presentation.healthy else { return }
        lease = ImmersiveLease(displayID: displayID, now: now)
        requestControl()
    }

    func checkConnection() {
        if inSettings {
            guard presentation.healthy else { interrupt(); return }
            presentation.setResumeEnabled(sessionReady())
            return
        }
        guard phase == .requesting || phase == .controlling else { return }
        guard sessionReady(), presentation.healthy else { interrupt(); return }
        guard !lease.expired(at: now) else { channelFailed(); return }
        if let heartbeat = lease.heartbeat(at: now), !send(heartbeat) { channelFailed() }
    }

    func receive(_ receipt: RemoteInputReceipt) {
        guard phase == .requesting || phase == .controlling, lease.confirm(receipt, at: now) else { return }
        guard requesting else { return }
        guard let x = receipt.x, let y = receipt.y, (0...1).contains(x), (0...1).contains(y),
              sessionReady(), presentation.healthy else { interrupt(); return }
        removePendingMonitor()
        phase = .presenting
        input = ImmersiveInput(position: CGPoint(x: x, y: y))
        presentation.onExit = { [weak self] in self?.stop() }
        presentation.onSettings = { [weak self] in self?.showSettings() }
        presentation.onResume = { [weak self] in self?.resume() }
        presentation.onInterrupt = { [weak self] in self?.interrupt() }
        presentation.onKey = { [weak self] code, type, flags in self?.key(code, type, flags) ?? false }
        presentation.onSwipe = { [weak self] swipe, flags in
            guard let self, self.phase == .controlling else { return }
            self.flushMove()
            var packet = RemoteInput(type: "swipe")
            packet.swipe = swipe
            packet.modifiers = ImmersiveInput.modifiers(flags, includeCapsLock: true)
            self.forward(packet)
        }
        presentation.onPointer = { [weak self] event, size in self?.pointer(event, size) }
        do {
            try presentation.start(computer: computer)
            guard phase == .presenting else { return }
            phase = .controlling
            didEnter = true
            // The host may have had its cursor on a different display. Align it only
            // once the viewer has successfully confined its own pointer.
            forward(input.pointerMove())
            // WindowServer reports the new window's occlusion asynchronously.
            // Check it on the next timer tick after AppKit finishes ordering the window.
        } catch { stop(reason: error.localizedDescription) }
    }

    private func key(_ code: UInt16, _ type: CGEventType, _ flags: NSEvent.ModifierFlags) -> Bool {
        guard phase == .controlling else { return false }
        switch input.key(code, type: type, flags: flags) {
        case .system: stop(); return false
        case .exit: stop()
        case .consume: break
        case .send(let action): forward(action)
        }
        return true
    }

    private func pointer(_ event: NSEvent, _ size: CGSize) {
        guard phase == .controlling, let action = input.pointer(event, videoSize: size) else { return }
        if presentation.handleShelf(event, position: input.position) {
            pendingMove = nil
            return
        }
        if action.action == "move" {
            pendingMove = action
            let delay = 0.008 - (now - lastMove)
            if delay <= 0 { flushMove() }
            else if !moveScheduled {
                moveScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.moveScheduled = false
                    self?.flushMove()
                }
            }
        } else {
            // Button packets already carry the latest absolute position.
            if action.type == "scroll" { flushMove() } else { pendingMove = nil }
            forward(action)
        }
    }

    private func flushMove() {
        guard let move = pendingMove else { return }
        pendingMove = nil
        lastMove = now
        forward(move)
    }

    private func forward(_ action: RemoteInput) {
        guard phase == .controlling else { return }
        guard !lease.expired(at: now), sessionReady(), send(lease.tag(action)) else { channelFailed(); return }
    }

    private func removePendingMonitor() {
        if let pendingMonitor { NSEvent.removeMonitor(pendingMonitor); self.pendingMonitor = nil }
    }

    @objc private func interrupted(_ notification: Notification) { interrupt() }

    func interrupt() {
        stop(reason: L("Immersive control stopped. Check the active window, input permissions and live video."))
    }

    func channelFailed() {
        stop(reason: L("The remote Mac did not confirm input. Check the connection and try again."))
    }

    func stop(reason: String? = nil) {
        guard phase != .stopped else { return }
        let released = inSettings
        phase = .stopped
        timer?.invalidate(); timer = nil
        pendingMove = nil
        removePendingMonitor()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        // Restore the user's machine before even attempting to send the release.
        presentation.stop()
        if !released { _ = send(lease.tag(RemoteInput(type: "release"))) }
        didEnd(reason)
    }
}
