import AppKit
import VelaLocalization

enum PetControlIcon: String {
    case power, agent, display, system, lid, blackout, settings
    case powerOff = "power-off"
    case agentOff = "agent-off"

    static let previewIcons: [Self] = [.power, .agent, .display, .system, .lid, .blackout, .settings]

    init(mode: KeepAwakeMode) {
        switch mode {
        case .display: self = .display
        case .system: self = .system
        case .lid: self = .lid
        }
    }
}

enum PetControlIconStyle: String, CaseIterable {
    case spatial, line, codex, duotone, pixel

    static let preferenceKey = "petControlIconStyle"
    static let defaultValue: Self = .line
    static let toolbarSize: CGFloat = 24

    var title: String {
        switch self {
        case .spatial: L("Spatial")
        case .line: L("Outline")
        case .codex: L("Codex")
        case .duotone: L("Duotone")
        case .pixel: L("Pixel")
        }
    }

    static func load(from defaults: UserDefaults) -> Self {
        Self(rawValue: defaults.string(forKey: preferenceKey) ?? "") ?? .defaultValue
    }

    // Keep toolbar and menu sizes independent. NSImage.size and isTemplate are mutable.
    private struct Key: Hashable {
        let style: PetControlIconStyle
        let icon: PetControlIcon
        let size: CGFloat
    }
    @MainActor private static var images: [Key: NSImage] = [:]

    @MainActor func image(_ icon: PetControlIcon, size: CGFloat = Self.toolbarSize) -> NSImage {
        let key = Key(style: self, icon: icon, size: size)
        if let cached = Self.images[key] { return cached }

        // Opaque discs and the Codex visor need cutouts for the tinted off states.
        let asset: PetControlIcon = switch (self, icon) {
        case (.spatial, _), (.codex, .agentOff): icon
        case (_, .powerOff): .power
        case (_, .agentOff): .agent
        default: icon
        }
        let root = "Assets/ControlIcons"
        let directory = self == .spatial ? root : "\(root)/\(rawValue)"
        guard let url = AppResources.assets?.url(forResource: asset.rawValue, withExtension: "png", subdirectory: directory),
              let image = NSImage(contentsOf: url) else {
            fatalError("Missing control icon: \(directory)/\(asset.rawValue)")
        }
        image.size = NSSize(width: size, height: size)
        image.isTemplate = self == .line || icon == .powerOff || icon == .agentOff
        Self.images[key] = image
        return image
    }
}
