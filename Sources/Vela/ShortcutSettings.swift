import AppKit
import VelaLocalization

@MainActor
final class ShortcutSettingsController: NSObject {
    let hint = SettingsStyle.note(L("Click, then press a new shortcut. Esc cancels."))
    private(set) var page: SettingsPageView!
    private(set) var recordButtons: [ShortcutAction: NSButton] = [:]
    private(set) var clearButtons: [ShortcutAction: NSButton] = [:]
    let hotCorners: HotCorners
    private(set) var cornerButtons: [ScreenCorner: NSPopUpButton] = [:]
    private let hotKey: HotKey
    private var recordingAction: ShortcutAction?
    private var recorder: Any?
    var isRecording: Bool { recordingAction != nil }

    init(hotKey: HotKey, defaults: UserDefaults) {
        hotCorners = HotCorners(defaults: defaults)
        self.hotKey = hotKey
        super.init()
        let rows = ShortcutAction.allCases.enumerated().map { index, action in
            let record = NSButton(title: "", target: self, action: #selector(recordShortcut(_:)))
            record.bezelStyle = .rounded
            record.tag = index
            record.widthAnchor.constraint(equalToConstant: 150).isActive = true
            recordButtons[action] = record

            let clear = NSButton(title: "", target: self, action: #selector(clearShortcut(_:)))
            clear.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
            clear.imagePosition = .imageOnly
            clear.isBordered = false
            clear.tag = index
            let clearSlot = NSView()
            clear.translatesAutoresizingMaskIntoConstraints = false
            clearSlot.addSubview(clear)
            NSLayoutConstraint.activate([
                clearSlot.widthAnchor.constraint(equalToConstant: 24),
                clearSlot.heightAnchor.constraint(equalToConstant: 24),
                clear.leadingAnchor.constraint(equalTo: clearSlot.leadingAnchor),
                clear.trailingAnchor.constraint(equalTo: clearSlot.trailingAnchor),
                clear.topAnchor.constraint(equalTo: clearSlot.topAnchor),
                clear.bottomAnchor.constraint(equalTo: clearSlot.bottomAnchor)
            ])
            clearButtons[action] = clear
            let controls = NSStackView(views: [record, clearSlot])
            controls.spacing = 8
            controls.alignment = .centerY
            return SettingsStyle.row(action.title, controls, symbol: Self.symbol(for: action))
        }
        let cornerRows = ScreenCorner.allCases.map { corner in
            let button = NSPopUpButton()
            button.target = self
            button.action = #selector(cornerChanged(_:))
            button.addItem(withTitle: L("None"))
            for action in ShortcutAction.allCases {
                button.addItem(withTitle: action.title)
                button.lastItem?.representedObject = action.rawValue
            }
            cornerButtons[corner] = button
            return SettingsStyle.row(corner.title, button)
        }
        page = SettingsPageView(.shortcuts, sections: [SettingsStyle.group(rows), hint,
            SettingsStyle.heading(L("Hot corners")), SettingsStyle.group(cornerRows),
            SettingsStyle.note(L("Pause in a corner for half a second to trigger its action on any display. Corners assigned in macOS are reserved."))])
        refresh()
    }

    private static func symbol(for action: ShortcutAction) -> String {
        switch action {
        case .toggleKeepAwake: "power"
        case .keepDisplayAwake: "display"
        case .keepSystemAwake: "moon"
        case .keepLidAwake: "laptopcomputer"
        case .toggleAgentWatch: "cpu"
        case .disconnectDisplays: "rectangle.on.rectangle.slash"
        }
    }

    func refresh() {
        for (corner, button) in cornerButtons {
            button.item(at: 0)?.title = L("None")
            for (index, action) in ShortcutAction.allCases.enumerated() { button.item(at: index + 1)?.title = action.title }
            let selected = hotCorners.action(for: corner)
            button.selectItem(at: selected.flatMap { ShortcutAction.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
            button.isEnabled = !corner.usedByDock
            button.toolTip = button.isEnabled ? nil : L("This corner is assigned in macOS System Settings.")
            button.setAccessibilityLabel(corner.title)
        }
        for action in ShortcutAction.allCases {
            let shortcut = hotKey.shortcuts[action]
            let button = recordButtons[action]!
            button.title = action == recordingAction ? L("Press a shortcut…") : shortcut?.display ?? L("Set shortcut…")
            button.setAccessibilityLabel(L("{0} · {1}", action.title, button.title))
            let clear = clearButtons[action]!
            let label = L("Clear shortcut for {0}", action.title)
            clear.setAccessibilityLabel(label)
            clear.toolTip = label
            clear.isEnabled = shortcut != nil
            clear.isHidden = shortcut == nil
        }
    }

    @objc private func cornerChanged(_ sender: NSPopUpButton) {
        guard let corner = cornerButtons.first(where: { $0.value === sender })?.key else { return }
        let action = (sender.selectedItem?.representedObject as? String).flatMap(ShortcutAction.init(rawValue:))
        hotCorners.set(action, for: corner)
    }

    @objc private func recordShortcut(_ sender: NSButton) {
        let action = ShortcutAction.allCases[sender.tag]
        let wasRecordingThisAction = recordingAction == action
        finishRecording()
        if wasRecordingThisAction { return }
        recordingAction = action
        hotKey.suspended = true
        hotKey.onRecordedPress = { [weak self] shortcut in
            guard let self, page.view.window?.isKeyWindow == true else { return }
            accept(shortcut)
        }
        hint.stringValue = L("Include ⌘, ⌥, or ⌃. Esc cancels.")
        refresh()
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self, self.page.view.window?.isKeyWindow == true else { return false }
                if event.keyCode == 53 {
                    self.finishRecording()
                } else if let shortcut = Shortcut.from(event) {
                    self.accept(shortcut)
                } else {
                    self.hint.stringValue = L("Add a ⌘, ⌥, or ⌃ modifier.")
                }
                return true
            }
            return consumed ? nil : event
        }
    }

    private func accept(_ shortcut: Shortcut) {
        guard let recordingAction else { return }
        do {
            try hotKey.setShortcut(shortcut, for: recordingAction)
            finishRecording()
            hint.stringValue = L("Saved. The shortcut works across apps.")
        } catch {
            hint.stringValue = L(error.localizedDescription)
        }
    }

    @objc private func clearShortcut(_ sender: NSButton) {
        finishRecording()
        do {
            try hotKey.setShortcut(nil, for: ShortcutAction.allCases[sender.tag])
            refresh()
        } catch {
            hint.stringValue = L(error.localizedDescription)
        }
    }

    func finishRecording() {
        guard isRecording else { return }
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
        recordingAction = nil
        hotKey.onRecordedPress = nil
        hotKey.suspended = false
        hint.stringValue = L("Click, then press a new shortcut. Esc cancels.")
        refresh()
    }
}
