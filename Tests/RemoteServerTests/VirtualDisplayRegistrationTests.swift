import CoreGraphics
import ColorSyncCleanupShared
@testable import RemoteRTC
import XCTest

final class VirtualDisplayRegistrationTests: XCTestCase {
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
        let base = VirtualDisplayRegistration.serialBase(role: .remote, physicalUUID: nil, user: 999)
        let first = try XCTUnwrap(VirtualDisplayRegistration.reserve(base: base, occupied: [base]))
        XCTAssertEqual(first, base + 1)
        let next = try XCTUnwrap(VirtualDisplayRegistration.reserve(base: base, occupied: [base]))
        defer { VirtualDisplayRegistration.releaseUnused(next) }
        XCTAssertNotEqual(first, next)
        VirtualDisplayRegistration.releaseUnused(first)
        let reused = try XCTUnwrap(VirtualDisplayRegistration.reserve(base: base, occupied: [base]))
        defer { VirtualDisplayRegistration.releaseUnused(reused) }
        XCTAssertEqual(reused, first)
    }

    @MainActor
    func testUnapprovedServiceLeavesRegistrationPending() async throws {
        guard CleanupService.daemon.status != .enabled else { throw XCTSkip("Requires an unregistered test host.") }
        let key = "velaOwnedDisplayRegistrations"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        let serial = UInt32.max
        let uuid = UUID().uuidString
        UserDefaults.standard.set([uuid: String(serial)], forKey: key)
        VirtualDisplayRegistration.retryAfterLaunch()
        await VirtualDisplayRegistration.drain()
        XCTAssertEqual(UserDefaults.standard.dictionary(forKey: key) as? [String: String], [uuid: String(serial)])
        XCTAssertEqual(VirtualDisplayRegistration.reserve(base: serial - 3, occupied: [serial-3, serial-2, serial-1]), serial)
        VirtualDisplayRegistration.releaseUnused(serial)
    }
}
