import AppKit
import VelaLocalization

@MainActor
private final class DeviceDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class DeviceAction: NSButton {
    private var tracking: NSTrackingArea?
    private var hovering = false { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard isEnabled, hovering || isHighlighted else { return }
        NSColor.controlAccentColor.withAlphaComponent(isHighlighted ? 0.16 : 0.08).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 3), xRadius: 9, yRadius: 9).fill()
    }
}

/// A device row has two distinct hit targets. The primary action never doubles
/// as the menu button, even when the address or machine name is truncated.
@MainActor
final class ViewerDeviceRow: NSView {
    let open: NSButton = DeviceAction(frame: .zero)
    let more = NSButton()
    private let name = NSTextField(labelWithString: "")
    private let address = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let action = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    let device: ViewerDevice
    var onSelect: ((ViewerDevice, Bool) -> Void)?
    var onForget: ((ViewerDevice) -> Void)?

    init(_ device: ViewerDevice) {
        self.device = device
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 19, weight: .medium)
        icon.contentTintColor = .controlAccentColor
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        address.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        address.textColor = .secondaryLabelColor
        for label in [name, address] {
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setAccessibilityElement(false)
        }
        name.stringValue = device.title
        address.stringValue = device.address
        let labels = NSStackView(views: [name, address])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        open.title = ""
        open.isBordered = false
        open.setButtonType(.momentaryChange)
        open.target = self
        open.action = #selector(selectDevice)
        more.title = ""
        more.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
        more.contentTintColor = .secondaryLabelColor
        more.isBordered = false
        more.target = self
        more.action = #selector(showMenu)
        caption.font = .systemFont(ofSize: 11, weight: .medium)
        caption.setAccessibilityElement(false)
        caption.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [icon, labels, action, caption, open, more] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.widthAnchor.constraint(equalToConstant: 26),
            labels.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            labels.trailingAnchor.constraint(lessThanOrEqualTo: action.leadingAnchor, constant: -8),
            action.trailingAnchor.constraint(equalTo: caption.leadingAnchor, constant: -2),
            action.widthAnchor.constraint(equalToConstant: 15),
            caption.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -6),
            more.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            more.widthAnchor.constraint(equalToConstant: 32),
            more.heightAnchor.constraint(equalToConstant: 36),
            open.leadingAnchor.constraint(equalTo: leadingAnchor),
            open.trailingAnchor.constraint(equalTo: more.leadingAnchor),
            open.heightAnchor.constraint(equalTo: heightAnchor)
        ])
        refreshLanguage()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refreshLanguage() {
        // Restore opaque names after the surrounding window has been translated.
        name.stringValue = device.title
        address.stringValue = device.address
        let label = device.canResume ? L("Quick connect to {0}", device.title) : L("Sign in to {0} with a password", device.title)
        open.toolTip = L("{0} · {1}", label, device.address)
        open.setAccessibilityLabel(label)
        open.setAccessibilityHelp(device.address)
        more.toolTip = L("More options for {0}", device.title)
        more.setAccessibilityLabel(more.toolTip)
        caption.stringValue = device.canResume ? L("Quick connect") : L("Sign in")
        caption.textColor = device.canResume ? .controlAccentColor : .secondaryLabelColor
        action.image = NSImage(systemSymbolName: device.canResume ? "bolt.fill" : "lock", accessibilityDescription: nil)
        action.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        action.contentTintColor = caption.textColor
    }

    @objc private func selectDevice() { onSelect?(device, device.canResume) }
    @objc private func usePassword() { onSelect?(device, false) }
    @objc private func forget() { onForget?(device) }

    @objc private func showMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: L("Sign in with password…"), action: #selector(usePassword), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Forget this device"), action: #selector(forget), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.minY), in: more)
    }
}

@MainActor
final class ViewerDeviceList: NSBox {
    var onSelect: ((ViewerDevice, Bool) -> Void)?
    var onForget: ((ViewerDevice) -> Void)?
    private(set) var rows: [ViewerDeviceRow] = []
    private let scroll = VelaScrollView()
    private let document = DeviceDocument()
    private var dividers: [NSBox] = []
    private let rowHeight: CGFloat = 58
    private var listHeight: NSLayoutConstraint!
    var enabled = true {
        didSet {
            for row in rows { row.open.isEnabled = enabled; row.more.isEnabled = enabled }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        boxType = .custom
        fillColor = .textBackgroundColor
        borderColor = .separatorColor
        cornerRadius = 13
        contentViewMargins = .zero
        let content = contentView!
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)
        listHeight = heightAnchor.constraint(equalToConstant: rowHeight + 2)
        NSLayoutConstraint.activate([
            listHeight,
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ devices: [ViewerDevice]) {
        if rows.map(\.device) == devices { rows.forEach { $0.refreshLanguage() }; return }
        document.subviews.forEach { $0.removeFromSuperview() }
        rows = devices.map { device in
            let row = ViewerDeviceRow(device)
            row.open.isEnabled = enabled
            row.more.isEnabled = enabled
            row.onSelect = { [weak self] device, quick in self?.onSelect?(device, quick) }
            row.onForget = { [weak self] device in self?.onForget?(device) }
            document.addSubview(row)
            return row
        }
        dividers = rows.dropFirst().map { _ in
            let divider = NSBox()
            divider.boxType = .separator
            document.addSubview(divider)
            return divider
        }
        listHeight.constant = rowHeight * CGFloat(min(3, max(1, rows.count))) + 2
        needsLayout = true
        scroll.contentView.scroll(to: .zero)
    }

    override func layout() {
        super.layout()
        let width = scroll.contentSize.width
        document.frame.size = NSSize(width: width, height: rowHeight * CGFloat(rows.count))
        for (index, row) in rows.enumerated() {
            let y = rowHeight * CGFloat(index)
            row.frame = NSRect(x: 0, y: y, width: width, height: rowHeight)
            if index > 0 {
                dividers[index - 1].frame = NSRect(x: 52, y: y - 2, width: max(0, width - 52), height: 5)
            }
        }
    }
}
