import AppKit
import VelaLocalization

/// The hardware pointer is detached in immersive mode. Use the same normalized
/// position as the remote pointer and keep each press with its original owner.
@MainActor
final class ImmersiveShelf: NSVisualEffectView {
    var onExit: (() -> Void)?
    var onSettings: (() -> Void)?
    var onResume: (() -> Void)?
    private enum Target { case settings, exit }
    let settings = NSButton()
    let resume = NSButton()
    private let divider = NSBox()
    private let handle = NSView()
    private let exitButton = NSButton()
    private let marker = NSView()
    private let shortcut = NSTextField(labelWithString: "⌃⌥Esc")
    private var currentVideo: NSRect = .zero
    private var armed: Target?
    private(set) var paused = false
    private var localButtons = Set<Int>()
    private var remoteButtons = Set<Int>()
    private(set) var expanded = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        appearance = NSAppearance(named: .darkAqua)
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        layer?.borderWidth = 0.5
        handle.wantsLayer = true
        handle.layer?.cornerRadius = 1.5
        handle.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.88).cgColor
        settings.title = ""
        settings.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        settings.target = self
        settings.action = #selector(toggleSettings)
        resume.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
        resume.imagePosition = .imageLeading
        resume.target = self
        resume.action = #selector(resumeControl)
        resume.font = .systemFont(ofSize: 13, weight: .semibold)
        divider.boxType = .separator
        for button in [settings, resume] {
            button.isBordered = false
            button.contentTintColor = .white
        }
        exitButton.image = NSImage(systemSymbolName: "rectangle.portrait.and.arrow.right", accessibilityDescription: nil)
        exitButton.imagePosition = .imageLeft
        exitButton.contentTintColor = .white
        exitButton.font = .systemFont(ofSize: 13, weight: .semibold)
        exitButton.isBordered = false
        exitButton.target = self
        exitButton.action = #selector(exitControl)
        shortcut.font = .systemFont(ofSize: 11, weight: .medium)
        shortcut.textColor = .white
        shortcut.alignment = .center
        shortcut.setAccessibilityElement(false)
        shortcut.wantsLayer = true
        shortcut.layer?.cornerRadius = 4
        shortcut.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        marker.wantsLayer = true
        marker.layer?.backgroundColor = NSColor.white.cgColor
        marker.layer?.cornerRadius = 3
        marker.layer?.borderWidth = 1
        marker.layer?.borderColor = NSColor.black.withAlphaComponent(0.5).cgColor
        for view in [handle, settings, resume, divider, exitButton, shortcut, marker] { addSubview(view) }
        refreshLanguage()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func exitControl() { onExit?() }
    @objc private func toggleSettings() { onSettings?() }
    @objc private func resumeControl() { onResume?() }

    func refreshLanguage() {
        settings.toolTip = L("Session settings")
        settings.setAccessibilityLabel(settings.toolTip)
        resume.title = L("Resume immersive control")
        exitButton.title = L("Exit immersive control")
        exitButton.setAccessibilityLabel(exitButton.title)
        if !currentVideo.isEmpty { position(in: currentVideo) }
    }

    func setPaused(_ paused: Bool) {
        self.paused = paused
        expanded = paused
        armed = nil
        localButtons.removeAll()
        remoteButtons.removeAll()
        settings.highlight(false)
        exitButton.highlight(false)
        position(in: currentVideo)
    }

    func position(in video: NSRect) {
        currentVideo = video
        let extra = paused ? resume.fittingSize.width + 16 : 0
        let width = min(video.width, expanded ? exitButton.fittingSize.width + 132 + extra : 66)
        let height: CGFloat = expanded ? 40 : 12
        frame = NSRect(x: video.midX - width / 2, y: video.maxY - height, width: width, height: height)
        layer?.cornerRadius = expanded ? 13 : 6
        handle.frame = NSRect(x: bounds.midX - 17, y: 4, width: 34, height: 3)
        handle.isHidden = expanded
        settings.isHidden = !expanded
        settings.frame = NSRect(x: 5, y: 0, width: 38, height: height)
        resume.isHidden = !paused
        resume.frame = NSRect(x: 43, y: 0, width: extra, height: height)
        divider.isHidden = !expanded
        divider.frame = NSRect(x: 43 + extra, y: 10, width: 5, height: 20)
        exitButton.frame = NSRect(x: 54 + extra, y: 0, width: max(0, width - 126 - extra), height: height)
        shortcut.frame = NSRect(x: width - 65, y: (height - 16) / 2, width: 52, height: 16)
        shortcut.isHidden = !expanded
        exitButton.isHidden = !expanded
        marker.isHidden = !expanded || paused
    }

    func route(_ type: NSEvent.EventType, button: Int, position point: CGPoint, video: NSRect) -> Bool {
        guard !paused else { return true }
        if currentVideo != video { position(in: video) }
        let wasExpanded = expanded
        let pointer = CGPoint(x: video.minX + point.x * video.width, y: video.maxY - point.y * video.height)
        // Include the top pixel even when the normalized pointer is clamped to zero.
        let inside = pointer.x >= frame.minX && pointer.x <= frame.maxX &&
                     pointer.y >= frame.minY && pointer.y <= frame.maxY
        let hover = inside && remoteButtons.isEmpty
        let target: Target = pointer.x - frame.minX < divider.frame.midX ? .settings : .exit
        switch type {
        case .mouseMoved:
            expanded = hover
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard hover else {
                remoteButtons.insert(button)
                return false
            }
            if type == .leftMouseDown { armed = expanded ? target : nil }
            expanded = true
            localButtons.insert(button)
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            guard localButtons.contains(button) else { return false }
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            remoteButtons.remove(button)
            guard localButtons.remove(button) != nil else { return false }
            expanded = hover
            if type == .leftMouseUp {
                let pressed = armed
                armed = nil
                if hover && pressed == target {
                    if target == .settings { toggleSettings() } else { exitControl() }
                    return true
                }
            }
        case .scrollWheel: return hover
        default: return false
        }
        if expanded != wasExpanded { position(in: video) }
        if !expanded { return type != .mouseMoved }
        settings.highlight(hover && armed == .settings && target == .settings)
        exitButton.highlight(hover && armed == .exit && target == .exit)
        marker.isHidden = !hover
        marker.frame = NSRect(x: pointer.x - frame.minX - 3, y: min(bounds.height - 7, pointer.y - frame.minY - 3),
                              width: 6, height: 6)
        return true
    }
}
