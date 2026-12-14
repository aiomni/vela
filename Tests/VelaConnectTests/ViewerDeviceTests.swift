import Foundation
import RemoteCore
import RemoteServer
import XCTest
@testable import VelaConnect

final class ViewerDeviceTests: XCTestCase {
    func testEndpointIdentityIncludesPortAndRejectsUnrelatedURLComponents() throws {
        XCTAssertEqual(ViewerEndpoint(" HTTPS://Studio.Local:08443/ ")?.address, "studio.local:8443")
        XCTAssertEqual(ViewerEndpoint("[fd00:0:0:0:0:0:0:1]:8443")?.address, "[fd00::1]:8443")
        XCTAssertNotEqual(ViewerEndpoint("192.0.2.1:8443")?.account, ViewerEndpoint("192.0.2.1:8444")?.account)
        for invalid in ["", "localhost", "http://localhost:8443", "a@host:8443", "a:b@host:8443",
                        "host:8443/other", "host:8443?query", "host:8443#fragment", "[::1]:65536", "host:0"] {
            XCTAssertNil(ViewerEndpoint(invalid))
        }
    }

    @MainActor
    func testRecentDevicesSurviveRestartWithoutCredentialsInPreferences() throws {
        let suite = "vela-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var values: [String: ViewerGrant] = [:]
        let vault = ViewerDeviceVault(read: { values[$0] }, write: { values[$1] = $0 }, remove: { values[$0] = nil })
        defaults.set("https://192.0.2.10:8443/", forKey: "lastRemoteAddress")
        let devices = ViewerDevices(defaults: defaults, vault: vault)
        let a = try XCTUnwrap(ViewerEndpoint("192.0.2.10:8443"))
        let b = try XCTUnwrap(ViewerEndpoint("192.0.2.10:8444"))
        XCTAssertEqual(devices.recent.map(\.address), [a.address])
        XCTAssertFalse(devices.recent[0].canResume)
        let grant = ViewerGrant(address: a.address, fingerprint: UUID().uuidString, credential: try RemoteSecurity.token(),
                                expires: Date().addingTimeInterval(240))
        try devices.record(a, grant: grant)
        devices.name("Studio\n", for: a)
        try devices.record(b, grant: nil)
        let restored = ViewerDevices(defaults: defaults, vault: vault)
        XCTAssertEqual(restored.recent.map(\.address), [b.address, a.address])
        XCTAssertEqual(restored.recent.last?.title, "Studio")
        XCTAssertNil(try restored.grant(for: b))
        let saved = try XCTUnwrap(restored.grant(for: a))
        XCTAssertTrue(saved.credential == grant.credential)
        try restored.record(a, grant: saved, resumed: true)
        XCTAssertEqual(restored.recent.map(\.address), [a.address, b.address])
        XCTAssertEqual(restored.recent.first?.expires, grant.expires)
        let data = try PropertyListSerialization.data(fromPropertyList: defaults.persistentDomain(forName: suite) ?? [:],
                                                      format: .binary, options: 0)
        XCTAssertNil(data.range(of: Data(grant.credential.utf8)))
        XCTAssertNil(try restored.grant(for: a, now: grant.expires))
        XCTAssertTrue(values.isEmpty)
        try restored.forget(a)
        try restored.forget(b)
        XCTAssertTrue(ViewerDevices(defaults: defaults, vault: vault).recent.isEmpty)
        XCTAssertNil(defaults.string(forKey: "lastRemoteAddress"))
    }

    @MainActor
    func testRealHostQuickSignInLogoutPinMismatchReplacementAndForget() async throws {
        let suite = "vela-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let files = RemoteFiles(directory: directory)
        var config = RemoteConfiguration()
        let password = UUID().uuidString
        config.enabled = true
        config.port = Int.random(in: 42000...58000)
        config.password = try PasswordVerifier(password: password, iterations: 100_000)
        try files.save(config)
        let host = RemoteHostService(files: files, addressProvider: { [] })
        await host.tick()
        do {
            let endpoint = try XCTUnwrap(ViewerEndpoint("127.0.0.1:\(config.port)"))
            let pin = try XCTUnwrap(host.status.fingerprint)
            defaults.set(pin, forKey: "remoteCertificate." + endpoint.address)
            func connection(_ fingerprint: String) -> ViewerLANConnection {
                ViewerLANConnection(endpoint, requiredPin: fingerprint, defaults: defaults)
            }
            let first = connection(pin)
            let login = try await first.authenticate(password: password, remember: true, previous: nil)
            let grant = try XCTUnwrap(login.grant)
            XCTAssertNil(first.http.configuration.httpCookieStorage)
            let signaling = ViewerSignaling()
            signaling.lan = first
            signaling.token = login.token
            let previous = signaling.endSession()
            _ = try await previous.request("logout", body: Data("{}".utf8))
            do {
                _ = try await connection(UUID().uuidString).authenticate(password: nil, remember: false, previous: grant)
                XCTFail("A replacement certificate must not receive a saved credential")
            } catch ViewerQuickAccessError.changedCertificate {}
            let second = connection(pin)
            let resumed = try await second.authenticate(password: nil, remember: false, previous: grant)
            XCTAssertTrue(resumed.token != login.token)
            XCTAssertTrue(resumed.grant?.credential == grant.credential)
            let replacement = try await second.authenticate(password: password, remember: true, previous: grant)
            let rotated = try XCTUnwrap(replacement.grant)
            XCTAssertTrue(rotated.credential != grant.credential)
            do {
                _ = try await connection(pin).authenticate(password: nil, remember: false, previous: grant)
                XCTFail("The previous grant survived rotation")
            } catch ViewerQuickAccessError.expired {}
            try await connection(pin).revoke(rotated)
            do {
                _ = try await connection(pin).authenticate(password: nil, remember: false, previous: rotated)
                XCTFail("A forgotten device still had access")
            } catch ViewerQuickAccessError.expired {}
            let ordinary = try await connection(pin).authenticate(password: password, remember: false, previous: nil)
            XCTAssertNil(ordinary.grant)
        } catch {
            await host.shutdown()
            throw error
        }
        await host.shutdown()
    }
}

extension ViewerDeviceTests {
    @MainActor
    func testVaultFailureAndIncorrectGrantDoNotAuthorizeADevice() throws {
        let suite = "vela-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let endpoint = try XCTUnwrap(ViewerEndpoint("192.0.2.1:8443"))
        let grant = ViewerGrant(address: endpoint.address, fingerprint: UUID().uuidString,
                                credential: try RemoteSecurity.token(), expires: Date().addingTimeInterval(3600))
        var vault = ViewerDeviceVault(read: { _ in nil }, write: { _, _ in throw CocoaError(.fileWriteNoPermission) },
                                      remove: { _ in })
        let devices = ViewerDevices(defaults: defaults, vault: vault)
        XCTAssertThrowsError(try devices.record(endpoint, grant: grant))
        XCTAssertEqual(devices.recent.count, 1)
        XCTAssertEqual(devices.recent.first?.canResume, false)
        let other = ViewerGrant(address: "192.0.2.2:8443", fingerprint: grant.fingerprint,
                                credential: grant.credential, expires: grant.expires)
        var removed = false
        vault.write = { _, _ in }
        vault.read = { _ in other }
        vault.remove = { _ in removed = true }
        let valid = ViewerDevices(defaults: defaults, vault: vault)
        try valid.record(endpoint, grant: grant)
        XCTAssertNil(try valid.grant(for: endpoint))
        XCTAssertTrue(removed)
        XCTAssertEqual(valid.recent.first?.canResume, false)
    }
}
