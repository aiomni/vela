import AppKit
import VelaLocalization

/// Keep the window and first responder chain stable across connection changes.
@MainActor
final class ViewerWindow: NSWindow {
    private var welcomeFrame: NSRect?
    private var sessionFrame: NSRect?
    private var sessionActive = false

    init(welcome: ViewerWelcome) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 620, height: 560),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        toolbarStyle = .unified
        showWelcome(welcome)
        center()
    }

    func showWelcome(_ welcome: ViewerWelcome) {
        guard contentView !== welcome else { return }
        makeFirstResponder(nil)
        if sessionActive && !styleMask.contains(.fullScreen) { sessionFrame = frame }
        sessionActive = false
        contentView = nil
        toolbar = nil
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        title = L("Vela Connect")
        subtitle = ""
        styleMask.insert(.fullSizeContentView)
        contentMinSize = NSSize(width: 460, height: 540)
        if let welcomeFrame { resize(to: welcomeFrame.size) }
        contentView = welcome
        initialFirstResponder = welcome.showingRecent ? nil : (welcome.address.stringValue.isEmpty ? welcome.address : welcome.password)
        makeFirstResponder(initialFirstResponder)
    }

    func showSession(_ session: ViewerSessionView, computer: String) {
        guard !sessionActive else { return }
        makeFirstResponder(nil)
        initialFirstResponder = nil
        if !styleMask.contains(.fullScreen) { welcomeFrame = frame }
        sessionActive = true
        contentView = nil
        contentMinSize = NSSize(width: 760, height: 440)
        styleMask.remove(.fullSizeContentView)
        titlebarAppearsTransparent = false
        titleVisibility = .visible
        title = computer
        toolbar = session.toolbar
        resize(to: sessionFrame?.size ?? NSSize(width: 1160, height: 800))
        contentView = session
        session.showWaiting(true)
        session.layoutSubtreeIfNeeded()
    }

    private func resize(to size: NSSize) {
        guard !styleMask.contains(.fullScreen), let screen = screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let width = min(size.width, visible.width), height = min(size.height, visible.height)
        let x = max(visible.minX, min(visible.maxX - width, frame.midX - width / 2))
        let y = max(visible.minY, min(visible.maxY - height, frame.midY - height / 2))
        setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}
