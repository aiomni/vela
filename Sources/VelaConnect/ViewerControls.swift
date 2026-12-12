import AppKit
import RemoteCore
import VelaLocalization

@MainActor
struct ViewerDisplayMenu {
    private(set) var displays = [RemoteDisplay]()
    private var language: VelaLanguage?

    static func selectedID(in button: NSPopUpButton) -> UInt32? {
        (button.selectedItem?.representedObject as? RemoteDisplay)?.id
    }

    @discardableResult
    mutating func update(_ button: NSPopUpButton, displays next: [RemoteDisplay], selected: UInt32?,
                         language: VelaLanguage = Localization.language) -> Bool {
        let selection = next.first { $0.id == selected }?.id ?? next.first?.id
        let titles = next.map { display -> String in
            // Only the host's built-in names are localization keys.
            let name: String
            switch display.name {
            case "Main Display", "Vela Virtual Display":
                name = Localization.text(display.name, language: language)
            case "Display \(display.id)":
                name = Localization.text("Display {0}", arguments: [String(display.id)], language: language)
            default:
                name = display.name
            }
            return "\(name) · \(display.width)×\(display.height)"
        }
        let counts = Dictionary(grouping: titles, by: { $0 }).mapValues(\.count)
        let unique = zip(next, titles).map { display, title in
            counts[title] == 1 ? title : "\(title) · #\(display.id)"
        }
        // A language refresh can visit this popup before its owning controller.
        guard displays != next || self.language != language || button.itemTitles != unique else {
            if Self.selectedID(in: button) != selection,
               let index = next.firstIndex(where: { $0.id == selection }) { button.selectItem(at: index) }
            return false
        }
        displays = next
        self.language = language
        button.removeAllItems()
        for (display, title) in zip(next, unique) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = display
            button.menu?.addItem(item)
            if display.id == selection { button.select(item) }
        }
        return true
    }
}

@MainActor
struct ViewerTextSubmission {
    enum Result { case empty, unavailable, tooLong, rateLimited, rejected, sent }

    // Retain only byte counts and timestamps. A rolling second covers any
    // alignment of the host's one-second input window.
    private var recent: [(time: TimeInterval, bytes: Int)] = []

    mutating func submit(_ field: NSTextField, allowed: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                         send: (RemoteInput) -> Bool) -> Result {
        let value = field.stringValue
        if field is NSSecureTextField { field.stringValue = "" }
        guard !value.isEmpty else { return .empty }
        guard allowed else { return .unavailable }
        var input = RemoteInput(type: "text")
        input.text = value
        guard input.validate() else { return .tooLong }
        recent.removeAll { now - $0.time >= 1 }
        let bytes = value.utf8.count
        guard recent.reduce(bytes, { $0 + $1.bytes }) <= RemoteInput.maximumTextBytes else { return .rateLimited }
        guard send(input) else { return .rejected }
        recent.append((now, bytes))
        field.stringValue = ""
        return .sent
    }
}
