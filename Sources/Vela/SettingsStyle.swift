import AppKit
import VelaLocalization

/// Settings content uses opaque semantic surfaces. Glass belongs to navigation.
@MainActor
final class SettingsSurface: NSView {
    var isCard = true
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        refreshColors()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshColors() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); refreshColors() }
    func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base = NSColor.textBackgroundColor
            let highContrast = effectiveAppearance.name == .accessibilityHighContrastAqua ||
                effectiveAppearance.name == .accessibilityHighContrastDarkAqua ||
                NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let fill = isCard ? base.blended(withFraction: 0.045, of: .labelColor) ?? base : base
            layer?.backgroundColor = fill.cgColor
            let separator = NSColor.separatorColor
            layer?.borderColor = (highContrast ? separator : separator.withAlphaComponent(separator.alphaComponent * 0.5)).cgColor
            layer?.borderWidth = isCard ? (highContrast ? 1 : 0.5) : 0
        }
    }
}

@MainActor
private final class SettingsSectionHeading: NSView {
    init(_ title: String) {
        super.init(frame: .zero)
        let label = LocalizationUI.label(title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SettingsStyle.rowInset),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

@MainActor
enum SettingsStyle {
    static let rowInset: CGFloat = 16
    static let pageInset: CGFloat = 24
    static let maximumContentWidth: CGFloat = 736

    static func addSections(_ sections: [NSView], to stack: NSStackView) {
        for (index, section) in sections.enumerated() {
            stack.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            guard index + 1 < sections.count else { continue }
            let spacing: CGFloat
            if sections[index + 1] is SettingsSectionHeading { spacing = 20 }
            else if section is SettingsSectionHeading { spacing = 8 }
            else { spacing = 12 }
            stack.setCustomSpacing(spacing, after: section)
        }
    }

    static func compactSwitch() -> NSSwitch {
        let control = NSSwitch()
        control.controlSize = .mini
        return control
    }

    static func note(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    static func row(_ title: String, _ control: NSView, subtitle: String? = nil, detail: NSView? = nil,
                    alignment: NSLayoutConstraint.Attribute = .centerY, symbol: String? = nil) -> NSView {
        let label = NSTextField(wrappingLabelWithString: title)
        label.font = .systemFont(ofSize: 13)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let labels = NSStackView(views: [label])
        labels.orientation = .vertical; labels.alignment = .leading; labels.spacing = 3
        if let subtitle { labels.addArrangedSubview(note(subtitle)) }
        if let detail {
            labels.addArrangedSubview(detail)
            detail.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true
        }
        let leading: NSView
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let glyph = NSImageView(image: image)
            glyph.symbolConfiguration = .init(pointSize: 13, weight: .medium)
            glyph.contentTintColor = .secondaryLabelColor
            glyph.setAccessibilityElement(false)
            NSLayoutConstraint.activate([
                glyph.widthAnchor.constraint(equalToConstant: 18),
                glyph.heightAnchor.constraint(equalToConstant: 18)
            ])
            let group = NSStackView(views: [glyph, labels])
            group.alignment = .top
            group.spacing = 9
            leading = group
        } else {
            leading = labels
        }
        let stack = NSStackView(views: [leading, NSView(), control])
        stack.alignment = alignment; stack.spacing = 12
        leading.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        let container = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: rowInset),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -rowInset),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
            container.heightAnchor.constraint(greaterThanOrEqualToConstant: 42),
            labels.widthAnchor.constraint(greaterThanOrEqualToConstant: title.isEmpty ? 0 : 100)
        ])
        return container
    }

    static func block(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 9
        let container = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: rowInset),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -rowInset),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
        ])
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return container
    }

    static func group(_ rows: [NSView]) -> NSView {
        let surface = SettingsSurface()
        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            stack.topAnchor.constraint(equalTo: surface.topAnchor),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
        ])
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let inset = NSView()
                let line = NSBox(); line.boxType = .separator
                line.translatesAutoresizingMaskIntoConstraints = false; inset.addSubview(line)
                NSLayoutConstraint.activate([
                    inset.heightAnchor.constraint(equalToConstant: 1),
                    line.leadingAnchor.constraint(equalTo: inset.leadingAnchor, constant: rowInset),
                    line.trailingAnchor.constraint(equalTo: inset.trailingAnchor, constant: -rowInset),
                    line.centerYAnchor.constraint(equalTo: inset.centerYAnchor)
                ])
                stack.addArrangedSubview(inset)
                inset.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return surface
    }

    static func heading(_ key: String) -> NSView { SettingsSectionHeading(key) }

    static func icon(_ page: SettingsPage, size: CGFloat) -> NSView {
        let tile = NSView(); tile.wantsLayer = true
        tile.layer?.cornerRadius = size * 0.23
        tile.layer?.backgroundColor = page.color.cgColor
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)
        image.symbolConfiguration = .init(pointSize: size * 0.6, weight: .medium)
        image.contentTintColor = .white
        image.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(image)
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: size), tile.heightAnchor.constraint(equalToConstant: size),
            image.centerXAnchor.constraint(equalTo: tile.centerXAnchor), image.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: size * 0.75), image.heightAnchor.constraint(equalToConstant: size * 0.75)
        ])
        tile.setAccessibilityElement(false)
        return tile
    }


}

enum SettingsPage: String, CaseIterable {
    case general, keepAwake, agent, shortcuts, appearance, remote
    var title: String {
        switch self {
        case .general: L("General")
        case .keepAwake: L("Awake")
        case .agent: L("Watch")
        case .shortcuts: L("Shortcuts")
        case .appearance: L("Appearance")
        case .remote: L("Remote")
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .keepAwake: "sun.max.fill"
        case .agent: "cpu.fill"
        case .shortcuts: "keyboard"
        case .appearance: "paintpalette.fill"
        case .remote: "network"
        }
    }
    var color: NSColor {
        switch self {
        case .general: .systemGray
        case .keepAwake: .systemOrange
        case .agent: .systemPurple
        case .shortcuts: .systemIndigo
        case .appearance: .systemPink
        case .remote: .systemBlue
        }
    }
}
