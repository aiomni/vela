import Foundation
import VelaLocalization

enum BlackoutRecoveryPreference: String, CaseIterable {
    case desktop
    case systemLockScreen
    case privacyScreen

    static let key = "blackoutRecovery"

    static func load(from defaults: UserDefaults) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .desktop
    }

    var title: String {
        switch self {
        case .desktop: L("Show desktop")
        case .systemLockScreen: L("Show macOS lock screen")
        case .privacyScreen: L("Show Vela Privacy Screen")
        }
    }
}

enum PrivacyScreenPowerSource: CaseIterable {
    case battery, adapter

    static let minuteOptions = [1, 2, 5, 10, 15, 30, 60, 0]

    var key: String {
        self == .battery ? "privacyScreenBatteryIdleMinutes" : "privacyScreenAdapterIdleMinutes"
    }

    var label: String {
        self == .battery ? L("Privacy screen idle timeout on battery") : L("Privacy screen idle timeout on power adapter")
    }

    func minutes(in defaults: UserDefaults) -> Int {
        if let saved = defaults.object(forKey: key) as? Int, Self.minuteOptions.contains(saved) { return saved }
        return self == .battery ? 5 : 10
    }

    static func expired(minutes: Int, sincePresentation: TimeInterval, sinceInput: TimeInterval) -> Bool {
        minutes > 0 && min(sincePresentation, sinceInput) >= Double(minutes) * 60
    }
}
