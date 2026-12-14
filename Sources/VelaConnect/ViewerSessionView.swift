import AppKit
import VelaLocalization
import RemoteCore
import RemoteRTC

/// Session controls stay attached to the original viewer while its video surface
/// is borrowed by the immersive window.
@MainActor
final class ViewerSessionView: NSView, NSToolbarDelegate, NSMenuDelegate {
    let toolbar = NSToolbar(identifier: "VelaConnect.Session")
    let display = NSPopUpButton()
    let zoom = NSPopUpButton()
    let quality = NSPopUpButton()
    let preference = NSPopUpButton()
    let lossless = NSButton(checkboxWithTitle: L("Lossless text enhancement"), target: nil, action: nil)
    let pair = NSButton(title: L("Pair for internet access"), target: nil, action: nil)
    let status = NSTextField(wrappingLabelWithString: "")
    let metrics = NSTextField(labelWithString: "")
    let restore = NSButton(title: L("Restore all physical displays"), target: nil, action: nil)
    let release = NSButton(title: L("Release keys"), target: nil, action: nil)
    let text = NSTextField(string: "")
    let secureText = NSSecureTextField(string: "")
    let send = NSButton(title: L("Send text"), target: nil, action: nil)
    let immersive = NSButton(title: L("Immersive control"), target: nil, action: nil)
    private let swipeStatus = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let waiting = NSStackView()
    private let message = NSTextField(labelWithString: L("Establishing a live video connection…"))
    private let monitor = NSToolbarItem(itemIdentifier: .init("display"))
    private let magnification = NSToolbarItem(itemIdentifier: .init("zoom"))
    var supportsSwipes = false { didSet { updateSwipeStatus() } }
    let disconnect = NSToolbarItem(itemIdentifier: .init("disconnect"))
    let fullScreen = NSToolbarItem(itemIdentifier: .init("fullScreen"))
    let center = NSToolbarItem(itemIdentifier: .init("center"))
    enum SettingsContext { case welcome, session, immersive }
    let options = NSPopover()
    private(set) var settingsContext = SettingsContext.session
    private let optionsTitle = NSTextField(labelWithString: "")
    private let swipes = NSStackView()
    private let hint = NSTextField(wrappingLabelWithString: "")
    let resume = NSButton()
    private var onResume: (() -> Void)?
    private let settings = NSButton()
    private let textToggle = NSToolbarItem(itemIdentifier: .init("text"))
    private let editor = NSStackView()
    private let indicator = NSImageView()
    private let optionContent = NSStackView()
    private let footer = NSStackView()
    private var items: [NSToolbarItem] = []

    init(viewport: NSView) {
        super.init(frame: .zero)
        quality.addItems(withTitles: [L("Smooth · 1080p / 60"), L("Clear · 1440p / 30"), L("Full resolution · Up to 4K")])
        let qualityChoice = DesktopQuality(rawValue: UserDefaults.standard.string(forKey: "velaViewerQuality") ?? "")
        quality.selectItem(at: DesktopQuality.allCases.firstIndex(of: qualityChoice ?? .native) ?? 2)
        preference.addItems(withTitles: [L("Automatic"), L("Text clarity"), L("Smooth motion")])
        let saved = RemoteStreamPreference(rawValue: UserDefaults.standard.string(forKey: "velaStreamPreference") ?? "")
        preference.selectItem(at: RemoteStreamPreference.allCases.firstIndex(of: saved ?? .automatic) ?? 0)
        for (id, title) in [("fit", L("Fit window")), ("1", "100%"), ("1.5", "150%"), ("2", "200%"), ("4", "400%")] {
            zoom.addItem(withTitle: title)
            zoom.lastItem?.representedObject = id
        }
        configureToolbar()
        configureOptions()
        configureFooter()
        let stack = NSStackView(views: [viewport, editor, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        viewport.setContentHuggingPriority(.defaultLow, for: .vertical)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            viewport.widthAnchor.constraint(equalTo: stack.widthAnchor),
            editor.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        editor.isHidden = true
        waiting.orientation = .vertical
        waiting.appearance = NSAppearance(named: .darkAqua)
        waiting.alignment = .centerX
        waiting.spacing = 14
        progress.style = .spinning
        progress.controlSize = .regular
        message.font = .systemFont(ofSize: 13, weight: .medium)
        message.textColor = .secondaryLabelColor
        waiting.addArrangedSubview(progress)
        waiting.addArrangedSubview(message)
        waiting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(waiting)
        NSLayoutConstraint.activate([
            waiting.centerXAnchor.constraint(equalTo: viewport.centerXAnchor),
            waiting.centerYAnchor.constraint(equalTo: viewport.centerYAnchor)
        ])
        waiting.isHidden = true
        refreshLanguage()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func configureToolbar() {
        toolbar.displayMode = .iconOnly
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        let capture = NSToolbarItem(itemIdentifier: .init("immersive"))
        let preferences = NSToolbarItem(itemIdentifier: .init("settings"))
        display.lineBreakMode = .byTruncatingMiddle
        display.widthAnchor.constraint(lessThanOrEqualToConstant: 230).isActive = true
        monitor.view = display
        magnification.view = zoom
        center.image = NSImage(systemSymbolName: "scope", accessibilityDescription: nil)
        settings.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        settings.bezelStyle = .texturedRounded
        settings.target = self
        settings.action = #selector(toggleSessionSettings)
        preferences.view = settings
        textToggle.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
        textToggle.target = self
        textToggle.action = #selector(toggleEditor)
        fullScreen.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
        immersive.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
        immersive.imagePosition = .imageLeading
        immersive.bezelStyle = .texturedRounded
        immersive.setContentCompressionResistancePriority(.required, for: .horizontal)
        capture.view = immersive
        disconnect.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        disconnect.visibilityPriority = .user
        preferences.visibilityPriority = .user
        capture.visibilityPriority = .user
        monitor.visibilityPriority = .high
        center.visibilityPriority = .low
        items = [monitor, magnification, center, textToggle, preferences, fullScreen, capture, disconnect]
        for item in items {
            item.autovalidates = false
            item.isBordered = true
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace] + items.map(\.itemIdentifier)
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        items.first { $0.itemIdentifier == identifier }
    }

    // AppKit moves lower-priority tools into the overflow menu at narrow widths.
    // Rebuild popup choices on demand so display changes never leave stale IDs.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let popup = menu === monitor.menuFormRepresentation?.submenu ? display : zoom
        menu.removeAllItems()
        for (index, item) in popup.itemArray.enumerated() {
            let choice = menu.addItem(withTitle: item.title, action: #selector(selectOption(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = item
            choice.state = index == popup.indexOfSelectedItem ? .on : .off
            choice.isEnabled = popup.isEnabled && item.isEnabled
        }
    }

    @objc private func selectOption(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? NSMenuItem, let menu = choice.menu,
              let popup = [display, zoom].first(where: { $0.menu === menu }),
              popup.isEnabled, choice.isEnabled else { return }
        popup.select(choice)
        popup.sendAction(popup.action, to: popup.target)
    }

    private func configureOptions() {
        let controller = NSViewController()
        optionContent.orientation = .vertical
        optionContent.alignment = .leading
        optionContent.spacing = 12
        optionContent.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        optionsTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        optionContent.addArrangedSubview(optionsTitle)
        func addRow(_ label: String, _ popup: NSPopUpButton) {
            let name = NSTextField(labelWithString: label)
            name.font = .systemFont(ofSize: 12)
            popup.setAccessibilityLabel(label)
            let row = NSStackView(views: [name, NSView(), popup])
            row.spacing = 4
            row.widthAnchor.constraint(equalToConstant: 306).isActive = true
            optionContent.addArrangedSubview(row)
        }
        addRow(L("Quality"), quality)
        addRow(L("Streaming preference"), preference)
        optionContent.addArrangedSubview(lossless)
        let separator = NSBox()
        separator.boxType = .separator
        separator.widthAnchor.constraint(equalToConstant: 306).isActive = true
        optionContent.addArrangedSubview(separator)
        let swipeLabel = NSTextField(labelWithString: L("Immersive swipes"))
        swipeLabel.font = .systemFont(ofSize: 12)
        swipeStatus.font = .systemFont(ofSize: 12, weight: .medium)
        for view in [swipeLabel, NSView(), swipeStatus] { swipes.addArrangedSubview(view) }
        swipes.widthAnchor.constraint(equalToConstant: 306).isActive = true
        optionContent.addArrangedSubview(swipes)
        addRow(L("Language"), LanguagePicker())
        pair.widthAnchor.constraint(equalToConstant: 306).isActive = true
        optionContent.addArrangedSubview(pair)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 306
        hint.widthAnchor.constraint(equalToConstant: 306).isActive = true
        optionContent.addArrangedSubview(hint)
        resume.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
        resume.imagePosition = .imageLeading
        resume.target = self
        resume.action = #selector(resumeControl)
        resume.bezelColor = .controlAccentColor
        resume.widthAnchor.constraint(equalToConstant: 306).isActive = true
        optionContent.addArrangedSubview(resume)
        controller.view = optionContent
        options.behavior = .transient
        options.contentViewController = controller
    }

    private func configureFooter() {
        text.placeholderString = L("Enter text to send to the remote computer")
        text.setAccessibilityLabel(L("Send text"))
        secureText.placeholderString = L("Click the system password field first, then enter text here to send")
        secureText.setAccessibilityLabel(L("Text for the system password field"))
        secureText.isHidden = true
        let close = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)!,
                             target: self, action: #selector(toggleEditor))
        close.isBordered = false
        close.setAccessibilityLabel(L("Close text input"))
        close.toolTip = L("Close text input")
        close.keyEquivalent = "\u{1b}"
        close.contentTintColor = .secondaryLabelColor
        editor.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 6, right: 12)
        for view in [text, secureText, send, close] { editor.addArrangedSubview(view) }
        for field in [text, secureText] {
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.bezelStyle = .roundedBezel
        }
        footer.edgeInsets = NSEdgeInsets(top: 6, left: 16, bottom: 6, right: 14)
        footer.spacing = 10
        footer.distribution = .fill
        indicator.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        indicator.symbolConfiguration = .init(pointSize: 8, weight: .medium)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.setContentHuggingPriority(.init(200), for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.required, for: .vertical)
        metrics.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        metrics.textColor = .secondaryLabelColor
        metrics.lineBreakMode = .byTruncatingTail
        metrics.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        release.controlSize = .small
        release.imagePosition = .imageLeading
        release.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
        restore.controlSize = .small
        restore.isHidden = true
        for view in [indicator, status, restore, metrics, release] { footer.addArrangedSubview(view) }
        footer.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        status.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        setConnected(false)
    }

    func refreshLanguage() {
        LocalizationUI.refresh(optionContent)
        LocalizationUI.refresh(pair)
        LocalizationUI.refresh(swipes)
        LocalizationUI.refresh(self)
        LocalizationUI.refresh(zoom)
        LocalizationUI.refresh(editor)
        for field in [text, secureText] { LocalizationUI.refresh(field) }
        LocalizationUI.refresh(restore)
        let names = [L("Display"), L("Video size"), L("Center video"), L("Send text"),
                     L("Session settings"), L("Full screen"), L("Immersive control"), L("Disconnect")]
        for (item, name) in zip(items, names) {
            item.label = name
            item.toolTip = name
            item.view?.setAccessibilityLabel(name)
        }
        for popup in [monitor, magnification] {
            let representation = NSMenuItem(title: popup.label, action: nil, keyEquivalent: "")
            let choices = NSMenu(title: popup.label)
            choices.autoenablesItems = false
            choices.delegate = self
            representation.submenu = choices
            popup.menuFormRepresentation = representation
        }
        updateSwipeStatus()
        immersive.title = L("Immersive control")
        immersive.toolTip = L("Control the remote Mac in full screen. Press ⌃⌥Esc to return to this Mac.")
        release.toolTip = L("Press ⌃⌥Esc to return to this Mac")
        zoom.toolTip = L("Option-scroll to pan. Scroll controls the remote Mac.")
        prepareOptions(settingsContext)
    }

    private func updateSwipeStatus() {
        swipeStatus.stringValue = supportsSwipes ? L("Available") : L("Unavailable")
        swipeStatus.textColor = supportsSwipes ? .systemGreen : .secondaryLabelColor
        swipeStatus.toolTip = supportsSwipes ? L("Horizontal and vertical trackpad swipes are sent during immersive control.")
            : L("Update Vela on both Macs to use multi-finger swipes on compatible systems.")
    }

    func showWaiting(_ visible: Bool, reconnecting: Bool = false) {
        message.stringValue = reconnecting ? L("Connection interrupted. Recovering…") : L("Establishing a live video connection…")
        waiting.isHidden = !visible
        if visible { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    }

    func setConnected(_ connected: Bool) {
        if connected { showWaiting(false) }
        release.isEnabled = connected
        textToggle.isEnabled = connected
        indicator.contentTintColor = connected ? .systemGreen : .systemOrange
        indicator.setAccessibilityLabel(connected ? L("Connected") : L("Connecting…"))
    }

    func prepareOptions(_ context: SettingsContext) {
        settingsContext = context
        optionsTitle.stringValue = context == .welcome ? L("Connection settings") : L("Session settings")
        pair.isHidden = context != .session
        swipes.isHidden = context == .welcome
        resume.isHidden = context != .immersive
        resume.title = L("Resume immersive control")
        hint.isHidden = context == .welcome
        hint.stringValue = context == .immersive
            ? L("Remote input is paused while you adjust settings.")
            : L("Option-scroll to pan. Scroll controls the remote Mac.")
        options.contentSize = optionContent.fittingSize
    }

    @objc private func resumeControl() { onResume?() }
    @objc func toggleSessionSettings() { toggleOptions(from: settings, context: .session) }

    func toggleOptions(from anchor: NSView, context: SettingsContext, resume: (() -> Void)? = nil) {
        if options.isShown { options.performClose(nil); return }
        guard let source = anchor.window, source.isVisible, source.makeFirstResponder(nil) else { return }
        onResume = resume
        prepareOptions(context)
        options.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    @objc func toggleEditor() {
        if !editor.isHidden { closeEditor(); return }
        editor.isHidden = false
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(secureText.isHidden ? text : secureText)
    }

    func closeEditor() {
        if !editor.isHidden { window?.makeFirstResponder(nil) }
        secureText.stringValue = ""
        editor.isHidden = true
    }
}
