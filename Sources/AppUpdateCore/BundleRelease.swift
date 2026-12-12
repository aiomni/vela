import Foundation

/// The numeric bundle version and its signed release provenance. Older builds
/// have neither metadata key and can only advance to a higher numeric version.
public struct BundleRelease: Sendable, Equatable {
    enum Channel: String { case stable, prerelease }

    let version: AppVersion
    let shortVersion: String
    let tag: String?
    let channel: Channel?
    public var displayVersion: String { tag.map { String($0.dropFirst()) } ?? shortVersion }

    init?(version: String, tag: String? = nil, channel: String? = nil) {
        guard !version.hasPrefix("v"), let numeric = AppVersion(version) else { return nil }
        self.version = numeric
        shortVersion = version
        self.tag = tag
        if tag == nil, channel == nil { self.channel = nil; return }
        guard let tag, let channel, let parsed = Channel(rawValue: channel),
              numeric.components.map(String.init).joined(separator: ".") == version else { return nil }
        switch parsed {
        case .stable:
            guard tag == "v" + version else { return nil }
        case .prerelease:
            let prefix = "v" + version + "-"
            guard tag.hasPrefix(prefix),
                  tag.dropFirst(prefix.count).wholeMatch(of: /[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*/) != nil else { return nil }
        }
        self.channel = parsed
    }

    public init?(info: [String: Any]) {
        guard let version = info["CFBundleShortVersionString"] as? String,
              info["VelaReleaseTag"] == nil || info["VelaReleaseTag"] is String,
              info["VelaReleaseChannel"] == nil || info["VelaReleaseChannel"] is String else { return nil }
        self.init(version: version, tag: info["VelaReleaseTag"] as? String, channel: info["VelaReleaseChannel"] as? String)
    }

    func upgrades(_ current: Self) -> Bool {
        guard channel != .prerelease else { return false }
        return version > current.version ||
            (version == current.version && current.channel == .prerelease && channel == .stable)
    }

    static func read(from app: URL) throws -> Self {
        // Read the signed property lists directly, even if a previous build at
        // the same path was cached by Bundle before the handoff.
        func readInfo(_ url: URL) throws -> [String: Any] {
            let data = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
            guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                throw UpdateError.invalidBundle
            }
            return info
        }
        let main = try readInfo(app)
        let controller = try readInfo(UpdateInstaller.controllerURL(in: app))
        guard let release = Self(info: main), Self(info: controller) == release else { throw UpdateError.invalidBundle }
        // Legacy local builds used independent build numbers for the two apps.
        if release.channel != nil {
            guard let build = main["CFBundleVersion"] as? String, !build.isEmpty,
                  controller["CFBundleVersion"] as? String == build else { throw UpdateError.invalidBundle }
        }
        return release
    }
}
