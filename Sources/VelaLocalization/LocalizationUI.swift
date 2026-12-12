import AppKit

@MainActor
public final class LanguagePicker: NSPopUpButton {
    public init() {
        super.init(frame: .zero, pullsDown: false)
        addItems(withTitles: VelaLanguage.allCases.map(\.displayName))
        selectItem(at: VelaLanguage.allCases.firstIndex(of: Localization.language) ?? 0)
        target = self
        action = #selector(changeLanguage)
        setAccessibilityLabel(L("Language"))
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func changeLanguage() {
        guard VelaLanguage.allCases.indices.contains(indexOfSelectedItem) else { return }
        Localization.setLanguage(VelaLanguage.allCases[indexOfSelectedItem])
    }
}

@MainActor
public enum LocalizationUI {
    // Keep the source key and opaque arguments as long as the view owns the rendered text.
    // An explicit value change by its controller invalidates the old binding.
    private final class Binding {
        let key: String
        let arguments: [String]
        var rendered: String

        init(_ key: String, arguments: [String], language: VelaLanguage?) {
            self.key = key
            self.arguments = arguments
            self.rendered = Localization.text(key, arguments: arguments, language: language)
        }
    }

    private static let labels = NSMapTable<NSTextField, Binding>.weakToStrongObjects()

    public static func label(_ key: String, _ arguments: String...) -> NSTextField {
        let field = NSTextField(labelWithString: "")
        bind(field, key, arguments: arguments)
        return field
    }

    public static func bind(_ field: NSTextField, _ key: String, arguments: [String] = []) {
        guard !field.isEditable else { return }
        let binding = Binding(key, arguments: arguments, language: nil)
        labels.setObject(binding, forKey: field)
        field.stringValue = binding.rendered
    }

    static func refreshLabel(_ field: NSTextField, language: VelaLanguage? = nil) {
        guard !field.isEditable else { return }
        if let binding = labels.object(forKey: field) {
            if field.stringValue == binding.rendered {
                binding.rendered = Localization.text(binding.key, arguments: binding.arguments, language: language)
                field.stringValue = binding.rendered
                return
            }
            labels.removeObject(forKey: field)
        }
        field.stringValue = Localization.text(field.stringValue, language: language)
    }

    public static func refreshWindows() {
        for window in NSApp.windows {
            window.title = L(window.title)
            if let content = window.contentView { refresh(content) }
        }
        refresh(NSApp.mainMenu)
    }

    public static func refresh(_ menu: NSMenu?) {
        guard let menu else { return }
        menu.title = L(menu.title)
        for item in menu.items {
            item.title = L(item.title)
            item.toolTip = item.toolTip.map { L($0) }
            refresh(item.submenu)
        }
    }

    public static func refresh(_ view: NSView) {
        view.toolTip = view.toolTip.map { L($0) }
        if let label = view.accessibilityLabel() { view.setAccessibilityLabel(L(label)) }
        if let picker = view as? LanguagePicker {
            picker.selectItem(at: VelaLanguage.allCases.firstIndex(of: Localization.language) ?? 0)
        } else if let popup = view as? NSPopUpButton {
            refresh(popup.menu)
        } else if let button = view as? NSButton {
            let title = L(button.title)
            // Reassigning an empty title can reset an image-only button's layout.
            if title != button.title { button.title = title }
        } else if let segmented = view as? NSSegmentedControl {
            for index in 0..<segmented.segmentCount {
                if let label = segmented.label(forSegment: index) { segmented.setLabel(L(label), forSegment: index) }
            }
        } else if let field = view as? NSTextField {
            field.placeholderString = field.placeholderString.map { L($0) }
            // Never translate user-entered addresses, passwords, text, or numeric settings.
            refreshLabel(field)
        }
        for child in view.subviews { refresh(child) }
    }
}
