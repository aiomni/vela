import Foundation
import RemoteCore
import VelaLocalization

/// One identity for the address field, the TLS origin and the Keychain account.
struct ViewerEndpoint: Equatable, Sendable {
    let address: String
    let url: URL
    let port: Int

    init?(_ value: String) {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let absolute = raw.lowercased().hasPrefix("https://") ? raw : "https://" + raw
        guard let parsed = URL(string: absolute, encodingInvalidCharacters: false),
              parsed.scheme?.lowercased() == "https", let host = parsed.host?.lowercased(), !host.isEmpty,
              parsed.user == nil, parsed.password == nil, parsed.query == nil, parsed.fragment == nil,
              ["", "/"].contains(parsed.path(percentEncoded: true)),
              let port = parsed.port, (1...65535).contains(port) else { return nil }
        let name: String
        if let ip = LocalNetwork.canonicalIPv6(host) {
            name = "[\(ip)]"
        } else {
            guard host.utf8.count <= 253, host.utf8.allSatisfy({
                (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
            }) else { return nil }
            name = host
        }
        address = "\(name):\(port)"
        guard let url = URL(string: "https://" + address) else { return nil }
        self.url = url
        self.port = port
    }

    var account: String { "controller.lan." + RemoteSecurity.hash(Data(address.utf8)) }
}

/// Only presentation data is serialized to preferences. The session token and
/// password never enter this type or the device vault.
struct ViewerDevice: Codable, Equatable {
    let address: String
    var name: String?
    var expires: Date?

    var canResume: Bool { expires.map { $0 > Date() } ?? false }
    var title: String { name ?? L("Remote Mac") }
}

struct ViewerGrant: Codable, Sendable {
    let address: String
    let fingerprint: String
    let credential: String
    let expires: Date

    func belongs(to endpoint: ViewerEndpoint, now: Date = Date()) -> Bool {
        address == endpoint.address && !fingerprint.isEmpty && RememberedBrowsers.isCredential(credential) &&
            expires > now && expires.timeIntervalSince(now) <= RememberedBrowsers.lifetime
    }
}

struct ViewerDeviceVault {
    var read: (String) throws -> ViewerGrant? = { try CloudVault.load(ViewerGrant.self, account: $0) }
    var write: (ViewerGrant, String) throws -> Void = { try CloudVault.save($0, account: $1) }
    var remove: (String) throws -> Void = { try CloudVault.remove($0) }
}

@MainActor
final class ViewerDevices {
    private let defaults: UserDefaults
    private let vault: ViewerDeviceVault
    private let key = "velaViewerRecentDevices"
    private let legacyKey = "lastRemoteAddress"
    private(set) var recent: [ViewerDevice] = []

    init(defaults: UserDefaults = .standard, vault: ViewerDeviceVault = ViewerDeviceVault()) {
        self.defaults = defaults
        self.vault = vault
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode([ViewerDevice].self, from: data) {
            var seen = Set<String>()
            recent = saved.filter { ViewerEndpoint($0.address)?.address == $0.address && seen.insert($0.address).inserted }
        } else if let raw = defaults.string(forKey: legacyKey), let endpoint = ViewerEndpoint(raw) {
            // The previous viewer wrote this value only after a successful login.
            recent = [ViewerDevice(address: endpoint.address)]
        }
    }

    func grant(for endpoint: ViewerEndpoint, now: Date = Date()) throws -> ViewerGrant? {
        guard let device = recent.first(where: { $0.address == endpoint.address }),
              let expiry = device.expires else { return nil }
        guard expiry > now, let saved = try vault.read(endpoint.account),
              saved.expires == expiry, saved.belongs(to: endpoint, now: now) else {
            try clearGrant(for: endpoint)
            return nil
        }
        return saved
    }

    /// Called only after authentication succeeds. A resume never extends the
    /// original fixed expiry. A password login can rotate or drop the grant.
    func record(_ endpoint: ViewerEndpoint, grant: ViewerGrant?, resumed: Bool = false) throws {
        let old = recent.first { $0.address == endpoint.address }
        var device = ViewerDevice(address: endpoint.address, name: old?.name)
        defer {
            recent.removeAll { $0.address == endpoint.address }
            recent.insert(device, at: 0)
            // Keep all explicitly remembered devices, plus the latest unpinned addresses.
            var ordinary = 0
            recent = recent.filter {
                if $0.expires != nil { return true }
                ordinary += 1
                return ordinary <= 12
            }
            persist()
        }
        if let grant {
            guard grant.belongs(to: endpoint) else { throw RemoteError.message(L("Invalid login response.")) }
            if !resumed { try vault.write(grant, endpoint.account) }
            device.expires = grant.expires
        } else if old?.expires != nil {
            try vault.remove(endpoint.account)
        }
    }

    func name(_ name: String, for endpoint: ViewerEndpoint) {
        let cleaned = name.components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty, let index = recent.firstIndex(where: { $0.address == endpoint.address }) else { return }
        recent[index].name = String(cleaned.prefix(128))
        persist()
    }

    func clearGrant(for endpoint: ViewerEndpoint) throws {
        guard let index = recent.firstIndex(where: { $0.address == endpoint.address }) else { return }
        try vault.remove(endpoint.account)
        recent[index].expires = nil
        persist()
    }

    func forget(_ endpoint: ViewerEndpoint) throws {
        if recent.contains(where: { $0.address == endpoint.address && $0.expires != nil }) {
            try vault.remove(endpoint.account)
        }
        recent.removeAll { $0.address == endpoint.address }
        persist()
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(recent), forKey: key)
        defaults.set(recent.first?.address, forKey: legacyKey)
    }
}
