import CoreGraphics
import XCTest
@testable import RemoteRTC

final class DisplayRestorationTests: XCTestCase {
    private func display(_ id: UInt32, serial: UInt32? = nil, x: Int = 0, y: Int = 0, mirror: UInt32 = 0,
                         width: Int = 1920, height: Int = 1080, pixels: Int = 3840, pixelHeight: Int = 2160,
                         rotation: Int = 0, builtIn: Bool = false, modeID: Int = 42) throws -> BlackoutDisplay {
        let fields: [String: Any] = [
            "id": id, "serial": serial ?? id, "vendor": 12, "model": 3, "x": x, "y": y,
            "width": width, "height": height, "pixelWidth": pixels, "pixelHeight": pixelHeight,
            "modeID": modeID, "mirror": mirror, "rotation": rotation, "builtIn": builtIn
        ]
        return try JSONDecoder().decode(BlackoutDisplay.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    func testAllStagingErrorsAbortBeforeLayoutCommit() throws {
        let original = try [display(2, x: -1920), display(1, builtIn: true), display(3, mirror: 1)]
        let plan = try XCTUnwrap(DisplayRestorePlan(displays: original, mainID: 1, disabled: [1, 2, 3]) { [$0.id + 10] })
        XCTAssertEqual(plan.targets.map(\.id), [11, 12, 13])
        XCTAssertEqual(plan.targets.last?.mirror, 11)
        for retiring: [UInt32] in [[], [21, 22]] {
            for failure in ["none", "unavailable", "mode", "origin", "mirror", "commit"] + (retiring.isEmpty ? [] : ["retire"]) {
                var commits = 0, cancellations = 0
                let applied = plan.commit(retiring: retiring, stage: { step in
                    if failure == "unavailable", step.name == "mode" { return nil }
                    if case .origin(let target) = step { XCTAssertNotEqual(target.id, 13) }
                    return failure == step.name ? .failure : .success
                }, commit: {
                    commits += 1
                    return failure == "commit" ? .failure : .success
                }, cancel: { cancellations += 1 })
                XCTAssertEqual(applied, failure == "none", failure)
                XCTAssertEqual(commits, ["none", "commit"].contains(failure) ? 1 : 0)
                XCTAssertEqual(commits + cancellations, 1)
            }
        }
    }

    func testThreeConsecutiveSamplesRequireEverySavedAttributeAndActiveLeader() throws {
        let original = try [display(1), display(2, x: -1920, y: 40), display(3, mirror: 1)]
        let plan = try XCTUnwrap(DisplayRestorePlan(displays: original, mainID: 1, disabled: [1, 2, 3]) { [$0.id] })
        func matches(_ second: BlackoutDisplay?, main: UInt32 = 1, online: Set<UInt32> = [1, 2, 3],
                     active: Set<UInt32> = [1, 2]) -> Bool {
            plan.matches(mainID: main, online: online, active: active.contains, snapshot: {
                $0 == 2 ? second : original[Int($0) - 1]
            })
        }
        let correct = original[1]
        XCTAssertTrue(matches(correct))
        XCTAssertFalse(matches(nil))
        XCTAssertFalse(matches(correct, main: 2))
        XCTAssertFalse(matches(correct, online: [1, 3]))
        XCTAssertFalse(matches(correct, active: [2]))
        let wrong = try [
            display(2, serial: 13, x: -1920, y: 40), display(2, x: -1920, y: 41), display(2, x: -1921, y: 40),
            display(2, x: -1920, y: 40, width: 1280), display(2, x: -1920, y: 40, height: 720),
            display(2, x: -1920, y: 40, pixels: 1920), display(2, x: -1920, y: 40, pixelHeight: 1080),
            display(2, x: -1920, y: 40, builtIn: true), display(2, x: -1920, y: 40, modeID: 43),
            display(2, x: -1920, y: 40, mirror: 1), display(2, x: -1920, y: 40, rotation: 90)
        ]
        for value in wrong { XCTAssertFalse(matches(value)) }
        var readback = DisplayRestorePlan.Readback()
        for value in [true, true, false, true, true] { XCTAssertFalse(readback.observe(value)) }
        XCTAssertTrue(readback.observe(true))
    }

    func testUnpluggedPrimaryPromotesRemainingOutputButAmbiguousOrMissingHardwareFails() throws {
        let original = try [display(1), display(2, x: -1920, builtIn: true), display(3, x: -3840)]
        func plan(_ ids: [UInt32: [UInt32]]) -> DisplayRestorePlan? {
            DisplayRestorePlan(displays: original, mainID: 1, disabled: [1, 2, 3]) { ids[$0.id] ?? [] }
        }
        let partial = try XCTUnwrap(plan([2: [12], 3: [13]]))
        XCTAssertEqual(partial.primary, 12)
        XCTAssertEqual(partial.detached, [1])
        XCTAssertEqual(partial.targets.map(\.x), [0, -1920])
        XCTAssertNil(plan([1: [1]]))
        XCTAssertNil(plan([2: [12, 13]]))
        XCTAssertNil(plan([2: [12], 3: [12]]))
        XCTAssertNil(plan([:]))
        let mirrored = try [display(1), display(2, mirror: 1), display(3, mirror: 1)]
        let remapped = try XCTUnwrap(DisplayRestorePlan(displays: mirrored, mainID: 1, disabled: [1, 2, 3]) {
            $0.id == 1 ? [] : [$0.id + 10]
        })
        XCTAssertEqual(remapped.targets.map(\.mirror), [0, 12])
    }

    func testASecondRestorerMustWaitForTheWatchdogToFinish() async throws {
        let record = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: record)
        defer { try? FileManager.default.removeItem(at: record) }
        let owner = try await DisplayRecoveryLock.acquire(record, timeout: .zero)
        do {
            let unexpected = try await DisplayRecoveryLock.acquire(record, timeout: .zero)
            close(unexpected)
            XCTFail("Both restorers took ownership")
        } catch { /* The old watchdog still owns this record. */ }
        let next = Task { try await DisplayRecoveryLock.acquire(record, timeout: .seconds(2)) }
        try await Task.sleep(for: .milliseconds(80))
        close(owner)
        let acquired = try await next.value
        close(acquired)
    }

    func testWatchdogMeasuresChangesOnItsOwnClock() {
        var monitor = DisplayLeaseMonitor(now: 1)
        XCTAssertFalse(monitor.expired(token: nil, now: 2))
        for tick in 3...40 {
            // Token contents may move forward or backward. Only a change matters.
            XCTAssertFalse(monitor.expired(token: Data([UInt8(tick % 2)]), now: Double(tick)))
        }
        XCTAssertEqual(monitor.maximumInterval, 2)
        XCTAssertFalse(monitor.expired(token: nil, now: 44))
        XCTAssertFalse(monitor.expired(token: Data([0]), now: 48))
        XCTAssertTrue(monitor.expired(token: Data([0]), now: 48.01))
    }

    @MainActor
    func testLeaseRenewalSurvivesSlowAsyncWorkAndStopsWithSession() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var active = true
        let task = DisplayLease.start(url: url, interval: .milliseconds(10)) { active }
        defer { task.cancel() }
        try await Task.sleep(for: .milliseconds(120))
        active = false
        await task.value
        let final = try Data(contentsOf: url)
        XCTAssertGreaterThan(Int(String(decoding: final, as: UTF8.self)) ?? 0, 1)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(try Data(contentsOf: url), final)
    }
}
