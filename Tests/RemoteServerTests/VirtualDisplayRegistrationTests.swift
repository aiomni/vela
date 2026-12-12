import CoreGraphics
@testable import RemoteRTC
import XCTest

final class VirtualDisplayRegistrationTests: XCTestCase {
    private func isolatedDefaults() throws -> UserDefaults {
        let domain = "VelaTests.VirtualDisplays." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        addTeardownBlock {
            let store = try XCTUnwrap(UserDefaults(suiteName: domain))
            store.removePersistentDomain(forName: domain)
            XCTAssertTrue(store.persistentDomain(forName: domain)?.isEmpty ?? true)
        }
        return defaults
    }

    @MainActor
    func testStableSerialsSeparateUsersRolesAndPhysicalSources() {
        let a = "550E8400-E29B-41D4-A716-446655440000"
        let b = "550E8400-E29B-41D4-A716-446655440001"
        let serial = VirtualDisplayRegistration.serialBase
        XCTAssertEqual(serial(.remote, a, 501), serial(.remote, a.lowercased(), 501))
        let bases = [serial(.remote, nil, 501), serial(.remotePrivacy, nil, 501),
                     serial(.companionPrivacy, nil, 501), serial(.remote, a, 501),
                     serial(.remote, b, 501), serial(.remote, nil, 502)]
        XCTAssertEqual(Set(bases.map { $0 >> 2 }).count, bases.count)
        XCTAssertTrue(bases.allSatisfy { $0 > 0 && $0.isMultiple(of: 4) })
    }

    @MainActor
    func testReplacementUsesSeparateSlotUntilRetirementFinishes() throws {
        let registry = VirtualDisplayRegistration(defaults: try isolatedDefaults(), cleanup: { _ in [] })
        let base = VirtualDisplayRegistration.serialBase(role: .remote, physicalUUID: nil, user: 999)
        let first = try XCTUnwrap(registry.reserve(base: base, occupied: [base]))
        XCTAssertEqual(first, base + 1)
        let next = try XCTUnwrap(registry.reserve(base: base, occupied: [base]))
        defer { registry.releaseUnused(next) }
        XCTAssertNotEqual(first, next)
        registry.releaseUnused(first)
        let reused = try XCTUnwrap(registry.reserve(base: base, occupied: [base]))
        defer { registry.releaseUnused(reused) }
        XCTAssertEqual(reused, first)
    }

    @MainActor
    func testUnapprovedServiceLeavesRegistrationPending() async throws {
        let defaults = try isolatedDefaults()
        let registry = VirtualDisplayRegistration(defaults: defaults, cleanup: { _ in [] })
        let key = "velaOwnedDisplayRegistrations"
        let serial = UInt32.max
        let uuid = UUID().uuidString
        defaults.set([uuid: String(serial)], forKey: key)
        registry.retryAfterLaunch()
        await registry.drain()
        XCTAssertEqual(defaults.dictionary(forKey: key) as? [String: String], [uuid: String(serial)])
        XCTAssertEqual(registry.reserve(base: serial - 3, occupied: [serial-3, serial-2, serial-1]), serial)
        registry.releaseUnused(serial)

        let approved = VirtualDisplayRegistration(defaults: defaults, cleanup: { Set($0) })
        approved.retryAfterLaunch()
        await approved.drain()
        XCTAssertEqual(defaults.dictionary(forKey: key)?.count, 0)
    }
}
