import AppKit
import VelaLocalization

/// The two displays share a wallpaper. Drawing in points keeps the artwork sharp
/// when the viewer moves between standard and Retina displays.
@MainActor
private final class ConnectArtwork: NSView {
    var compact = false {
        didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
    }
    override var intrinsicContentSize: NSSize { compact ? NSSize(width: 195, height: 96) : NSSize(width: 260, height: 128) }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.scaleBy(x: bounds.width / 260, y: bounds.height / 128)
        func color(_ rgb: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        func gradient(_ colors: [Int], _ path: NSBezierPath, _ angle: CGFloat = 0) {
            NSGradient(colors: colors.map(color))?.draw(in: path, angle: angle)
        }
        func round(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        }
        func shadow(_ path: NSBezierPath) {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = color(0x182753).withAlphaComponent(0.23)
            shadow.shadowBlurRadius = 10
            shadow.shadowOffset = NSSize(width: 0, height: -4)
            shadow.set()
            color(0x212839).setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        func display(_ rect: NSRect, bezel: CGFloat, offset: CGFloat) {
            let frame = round(rect, 7)
            shadow(frame)
            gradient([0x9ba5bc, 0xeff6ff, 0x78859f], frame, -58)
            color(0x161b28).setFill()
            round(rect.insetBy(dx: 1, dy: 1), 6).fill()
            let screen = rect.insetBy(dx: bezel, dy: bezel)
            NSGraphicsContext.saveGraphicsState()
            round(screen, 4).addClip()
            gradient([0xa4e9ff, 0x568bfc, 0x5641db], frame, -35)
            let w = screen.width, h = screen.height
            for (i, colors) in [[0xdaedff, 0x8ac2ff, 0x816afb], [0x357eff, 0x774df1, 0xe6abff],
                                [0x142aaf, 0x4a4cef, 0xc89dff], [0x141e79, 0x303aca, 0x5f80ff]].enumerated() {
                let wave = NSBezierPath()
                let y = screen.minY + (0.63 - CGFloat(i) * 0.13 + offset) * h
                wave.move(to: NSPoint(x: screen.minX, y: y))
                wave.curve(to: NSPoint(x: screen.maxX, y: y + h * 0.25),
                           controlPoint1: NSPoint(x: screen.minX + w * 0.47, y: y - h * (0.72 - 0.07 * CGFloat(i))),
                           controlPoint2: NSPoint(x: screen.maxX - w * 0.38, y: y + h * (0.62 - 0.17 * CGFloat(i))))
                wave.line(to: NSPoint(x: screen.maxX, y: rect.minY))
                wave.line(to: rect.origin)
                wave.close()
                gradient(colors, wave, 45)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        let aluminum = [0x75829b, 0xeff3fc, 0xb5c1d2, 0x8996ad]
        gradient([0xe7edf7, 0x7a889e], round(NSRect(x: 82, y: 16, width: 29, height: 25), 2), 90)
        gradient(aluminum, round(NSRect(x: 68, y: 14, width: 57, height: 4), 2))
        display(NSRect(x: 22, y: 33, width: 149, height: 88), bezel: 4, offset: 0.04)
        display(NSRect(x: 128, y: 14, width: 105, height: 68), bezel: 3, offset: -0.06)
        gradient(aluminum, round(NSRect(x: 117, y: 10, width: 127, height: 6), 3))
        color(0x8692a6).setFill()
        round(NSRect(x: 170, y: 14, width: 21, height: 2), 1).fill()
        let badge = NSRect(x: 111, y: 42, width: 38, height: 38)
        let circle = NSBezierPath(ovalIn: badge)
        shadow(circle)
        NSColor.white.setFill()
        circle.fill()
        let symbol = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .bold).applying(.init(paletteColors: [color(0x3455de)])))
        symbol?.draw(in: badge.insetBy(dx: 8, dy: 10))
    }
}

@MainActor
private final class ConnectButton: NSButton {
    override func draw(_ dirtyRect: NSRect) {
        guard isEnabled else { super.draw(dirtyRect); return }
        let accent = NSColor.controlAccentColor
        (isHighlighted ? accent.shadow(withLevel: 0.16) ?? accent : accent).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
        let label = NSAttributedString(string: title, attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold)
        ])
        let size = label.size()
        label.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

@MainActor
final class ViewerWelcome: NSView, NSTextFieldDelegate {
    let address = NSTextField(string: "")
    let password = NSSecureTextField(string: "")
    let connect: NSButton = ConnectButton(title: L("Connect"), target: nil, action: nil)
    let cancel = NSButton(title: L("Cancel"), target: nil, action: nil)
    let paired = NSButton(title: "", target: nil, action: nil)
    let presence = NSTextField(labelWithString: "")
    let feedback = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    let remember = NSButton(checkboxWithTitle: L("Remember this device for 30 days"), target: nil, action: nil)
    let settings = NSButton()
    let devices = ViewerDeviceList(frame: .zero)
    private let artwork = ConnectArtwork()
    private let subtitle = NSTextField(labelWithString: "")
    private let back = NSButton()
    private(set) var showingRecent = false
    private var rememberedAddress: String?
    private let fields = NSBox()
    private let form = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        settings.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        settings.bezelStyle = .texturedRounded
        settings.title = ""
        settings.toolTip = L("Connection settings")
        settings.setAccessibilityLabel(settings.toolTip)
        back.title = L("Recent devices")
        back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
        back.imagePosition = .imageLeading
        back.bezelStyle = .texturedRounded
        back.target = self
        back.action = #selector(returnToDevices)
        back.isHidden = true
        for view in [form, settings, back] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        form.orientation = .vertical
        form.alignment = .centerX
        form.spacing = 0
        let title = NSTextField(labelWithString: L("Vela Connect"))
        title.font = .systemFont(ofSize: 28, weight: .bold)
        subtitle.stringValue = L("Connect to a remote Mac")
        subtitle.textColor = .secondaryLabelColor
        subtitle.font = .systemFont(ofSize: 14)
        for view in [artwork, title, subtitle] { form.addArrangedSubview(view) }
        form.setCustomSpacing(8, after: artwork)
        form.setCustomSpacing(4, after: title)
        form.setCustomSpacing(24, after: subtitle)
        fields.boxType = .custom
        fields.fillColor = .textBackgroundColor
        fields.borderColor = .separatorColor
        fields.cornerRadius = 13
        fields.contentViewMargins = .zero
        let addressRow = row(address, icon: "desktopcomputer", label: L("Remote computer IP and port"))
        address.placeholderString = "192.168.1.20:8443"
        address.delegate = self
        let passwordRow = row(password, icon: "lock", label: L("Remote access password"))
        password.placeholderString = L("Custom / Mac account password")
        let line = NSBox()
        line.boxType = .separator
        let content = fields.contentView!
        for view in [addressRow, line, passwordRow] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        connect.setContentHuggingPriority(.init(150), for: .horizontal)
        connect.bezelStyle = .flexiblePush
        connect.controlSize = .large
        connect.bezelColor = .controlAccentColor
        connect.keyEquivalent = "\r"
        connect.font = .systemFont(ofSize: 14, weight: .semibold)
        cancel.widthAnchor.constraint(equalToConstant: 96).isActive = true
        cancel.isHidden = true
        cancel.keyEquivalent = "\u{1b}"
        cancel.controlSize = .large
        cancel.bezelStyle = .flexiblePush
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        let actions = NSStackView(views: [connect, cancel])
        actions.distribution = .fill
        actions.spacing = 10
        feedback.alignment = .center
        feedback.font = .systemFont(ofSize: 12)
        feedback.preferredMaxLayoutWidth = 360
        feedback.maximumNumberOfLines = 3
        feedback.lineBreakMode = .byWordWrapping
        paired.image = NSImage(systemSymbolName: "icloud", accessibilityDescription: nil)
        paired.imagePosition = .imageLeading
        paired.lineBreakMode = .byTruncatingMiddle
        presence.textColor = .secondaryLabelColor
        presence.font = .systemFont(ofSize: 11)
        presence.alignment = .center
        presence.lineBreakMode = .byTruncatingTail
        remember.toolTip = L("Store a revocable sign-in credential in this Mac’s Keychain. Your password is never saved.")
        remember.font = .systemFont(ofSize: 12)
        devices.isHidden = true
        for view in [fields, remember, devices, actions, feedback, paired, presence] {
            form.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
        }
        form.setCustomSpacing(12, after: fields)
        form.setCustomSpacing(16, after: remember)
        form.setCustomSpacing(16, after: devices)
        form.setCustomSpacing(10, after: actions)
        form.setCustomSpacing(8, after: feedback)
        form.setCustomSpacing(4, after: paired)
        progress.translatesAutoresizingMaskIntoConstraints = false
        addSubview(progress)
        NSLayoutConstraint.activate([
            settings.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            settings.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            back.centerYAnchor.constraint(equalTo: settings.centerYAnchor),
            back.trailingAnchor.constraint(equalTo: settings.leadingAnchor, constant: -8),
            form.widthAnchor.constraint(equalToConstant: 360),
            form.centerXAnchor.constraint(equalTo: centerXAnchor),
            form.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 12),
            fields.heightAnchor.constraint(equalToConstant: 94),
            addressRow.topAnchor.constraint(equalTo: content.topAnchor),
            addressRow.bottomAnchor.constraint(equalTo: content.centerYAnchor),
            passwordRow.topAnchor.constraint(equalTo: content.centerYAnchor),
            passwordRow.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            line.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 46),
            line.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            progress.trailingAnchor.constraint(equalTo: connect.trailingAnchor, constant: -16),
            progress.centerYAnchor.constraint(equalTo: connect.centerYAnchor),
            connect.heightAnchor.constraint(equalToConstant: 38),
            cancel.heightAnchor.constraint(equalTo: connect.heightAnchor),
            feedback.heightAnchor.constraint(greaterThanOrEqualToConstant: 17)
        ])
        for row in [addressRow, passwordRow] {
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14).isActive = true
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12).isActive = true
        }
        paired.isHidden = true
        presence.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func row(_ field: NSTextField, icon: String, label: String) -> NSStackView {
        let image = NSImageView(image: NSImage(systemSymbolName: icon, accessibilityDescription: nil)!)
        image.contentTintColor = .secondaryLabelColor
        image.widthAnchor.constraint(equalToConstant: 20).isActive = true
        field.isBordered = false
        field.drawsBackground = false
        field.font = .systemFont(ofSize: 14)
        field.setAccessibilityLabel(label)
        field.toolTip = label
        field.cell?.isScrollable = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [image, field])
        row.spacing = 12
        return row
    }

    func showRecent(_ recent: [ViewerDevice]) {
        devices.update(recent)
        if recent.isEmpty { showForm(address: ""); return }
        window?.makeFirstResponder(nil)
        password.stringValue = ""
        remember.state = .off
        rememberedAddress = nil
        setPage(recent: true)
    }

    func showForm(address: String, remembered: Bool = false) {
        self.address.stringValue = address
        password.stringValue = ""
        remember.state = remembered ? .on : .off
        rememberedAddress = remembered ? address : nil
        setPage(recent: false)
        focusInput()
    }

    func controlTextDidChange(_ notification: Notification) {
        // An existing device's opt-in does not apply to a newly typed address.
        if let rememberedAddress, ViewerEndpoint(address.stringValue)?.address != rememberedAddress {
            self.rememberedAddress = nil
            remember.state = .off
            password.stringValue = ""
        }
    }

    private func focusInput() {
        if showingRecent { window?.makeFirstResponder(nil) }
        else { window?.makeFirstResponder(address.stringValue.isEmpty ? address : password) }
    }

    @objc private func returnToDevices() {
        guard connect.isEnabled else { return }
        feedback.stringValue = ""
        showRecent(devices.rows.map(\.device))
    }

    private func setPage(recent: Bool) {
        showingRecent = recent
        fields.isHidden = recent
        remember.isHidden = recent
        devices.isHidden = !recent
        back.isHidden = recent || devices.rows.isEmpty
        artwork.compact = recent || !paired.isHidden
        refreshPageTitles()
    }

    private func refreshPageTitles() {
        subtitle.stringValue = showingRecent ? L("Recent devices") : L("Connect to a remote Mac")
        if connect.isEnabled { connect.title = showingRecent ? L("Connect to another Mac") : L("Connect") }
        back.title = L("Recent devices")
    }

    func refreshLanguage() {
        LocalizationUI.refresh(self)
        LocalizationUI.refresh(fields)
        LocalizationUI.refresh(remember)
        devices.rows.forEach { $0.refreshLanguage() }
        refreshPageTitles()
        LocalizationUI.refresh(cancel)
        LocalizationUI.refresh(presence)
    }

    func setConnecting(_ busy: Bool) {
        connect.isEnabled = !busy
        address.isEnabled = !busy
        password.isEnabled = !busy
        remember.isEnabled = !busy
        back.isEnabled = !busy
        devices.enabled = !busy
        settings.isEnabled = !busy
        cancel.isHidden = !busy
        connect.title = busy ? L("Connecting…") : (showingRecent ? L("Connect to another Mac") : L("Connect"))
        if busy {
            progress.startAnimation(nil)
            feedback.textColor = .secondaryLabelColor
            feedback.stringValue = L("Contacting the remote Mac…")
        } else {
            progress.stopAnimation(nil)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let base = dark ? NSColor(white: 0.12, alpha: 1) : .init(white: 0.985, alpha: 1)
        base.setFill()
        bounds.fill()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else { return }
        for (x, color) in [(0.25, NSColor.systemCyan), (0.75, NSColor.systemIndigo)] {
            let gradient = NSGradient(starting: color.withAlphaComponent(dark ? 0.23 : 0.14), ending: color.withAlphaComponent(0))
            gradient?.draw(fromCenter: NSPoint(x: bounds.width * x, y: bounds.height * 0.94), radius: 0,
                           toCenter: NSPoint(x: bounds.width * x, y: bounds.height * 0.94), radius: bounds.height * 0.78, options: [])
        }
    }
}
