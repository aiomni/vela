import XCTest
import AppKit
import Carbon
import RemoteCore
@testable import RemoteRTC
@testable import VelaConnect

/// Event creation, release and WebRTC delivery are real. The terminal sink
/// records event types in memory without posting any event to the user's Mac.
@MainActor
private final class IsolatedHost {
    var events: [CGEventType] = []
    var receipts: [RemoteInputReceipt] = []
    let display: UInt32 = 42
    let bounds = CGRect(x: -1440, y: -100, width: 1440, height: 900)
    var lastEvent: CGEvent?
    lazy var input: DesktopInput = {
        let receiver = DesktopInput(isolatedDisplay: bounds) { [weak self] in
            self?.events.append($0.type)
            self?.lastEvent = $0
        }
        receiver.displayID = display
        receiver.enabled = true
        return receiver
    }()

    func receive(_ packet: RemoteInput, pointer: Bool = false, canReply: Bool = true) throws {
        input.receive(try JSONEncoder().encode(packet), pointerChannel: pointer) { receipt in
            self.receipts.append(receipt)
            return canReply
        }
    }

    func keyboard(_ code: String = "KeyX", action: String = "down") -> RemoteInput {
        var key = RemoteInput(type: "key")
        key.code = code
        key.action = action
        return key
    }

    func mouse(_ action: String) -> RemoteInput {
        var input = RemoteInput(type: "pointer")
        input.action = action
        input.x = 0.5
        input.y = 0.5
        input.button = 0
        return input
    }
}

final class ImmersiveHostTests: XCTestCase {
    @MainActor
    func testAdmissionScopeAndLatePackets() async throws {
        let host = IsolatedHost()
        let lease = ImmersiveLease(displayID: host.display, now: 0)
        let begin = RemoteInput.heartbeat(leaseID: lease.id, displayID: host.display, sequence: 0)
        let renew = RemoteInput.heartbeat(leaseID: lease.id, displayID: host.display, sequence: 1)
        let tagged = lease.tag(host.keyboard())
        try host.receive(tagged)
        try host.receive(renew)
        try host.receive(begin, pointer: true)
        host.input.receive(try JSONEncoder().encode(begin), pointerChannel: false)
        try host.receive(tagged)
        host.input.destination = .lockScreen
        try host.receive(begin)
        host.input.destination = .desktop
        try host.receive(.heartbeat(leaseID: lease.id, displayID: host.display &+ 1, sequence: 0))
        XCTAssertTrue(host.receipts.isEmpty)
        XCTAssertTrue(host.events.isEmpty)
        try host.receive(begin)
        try host.receive(begin)
        try host.receive(renew)
        try host.receive(renew)
        try host.receive(.heartbeat(leaseID: UUID(), displayID: host.display, sequence: 2))
        XCTAssertEqual(host.receipts.map(\.sequence), [0, 1])
        XCTAssertEqual(host.receipts.first?.leaseID, lease.id)
        try host.receive(host.keyboard())
        try host.receive(tagged, pointer: true)
        try host.receive(RemoteInput(type: "release"))
        var wrong = tagged
        wrong.displayID = host.display &+ 1
        try host.receive(wrong)
        XCTAssertTrue(host.events.isEmpty)
        try host.receive(tagged)
        try host.receive(lease.tag(host.mouse("down")))
        try host.receive(lease.tag(host.mouse("move")), pointer: true)
        XCTAssertEqual(host.events, [.keyDown, .leftMouseDown, .leftMouseDragged])
        try host.receive(lease.tag(RemoteInput(type: "release")))
        XCTAssertEqual(host.events.suffix(2), [.keyUp, .leftMouseUp])
        let count = host.events.count
        try host.receive(begin)
        try host.receive(lease.tag(host.mouse("move")), pointer: true)
        try host.receive(tagged)
        try host.receive(.heartbeat(leaseID: lease.id, displayID: host.display, sequence: 3))
        XCTAssertEqual(host.events.count, count)
        XCTAssertEqual(host.receipts.count, 2)
        try host.receive(host.keyboard())
        try host.receive(RemoteInput(type: "release"))
        XCTAssertEqual(host.events.suffix(2), [.keyDown, .keyUp])
    }

    @MainActor
    func testHostBuildsShortcutEventsWithPhysicalKeyCodesAndFlags() async throws {
        let host = IsolatedHost()
        let lease = ImmersiveLease(displayID: host.display, now: 0)
        try host.receive(.heartbeat(leaseID: lease.id, displayID: host.display, sequence: 0))
        var viewer = ImmersiveInput(position: .zero)
        let cases: [(Int, NSEvent.ModifierFlags, CGEventFlags)] = [
            (kVK_Tab, .command, .maskCommand), (kVK_Space, .command, .maskCommand),
            (kVK_ANSI_Q, .command, .maskCommand), (kVK_Space, .control, .maskControl),
            (kVK_LeftArrow, .control, .maskControl), (kVK_RightArrow, .control, .maskControl),
            (kVK_ANSI_A, [.shift, .option], [.maskShift, .maskAlternate]), (kVK_Escape, [], [])
        ]
        for (key, flags, expected) in cases {
            for type in [CGEventType.keyDown, .keyUp] {
                guard case let .send(packet) = viewer.key(UInt16(key), type: type, flags: flags) else {
                    return XCTFail("Expected a physical keyboard packet")
                }
                let count = host.events.count
                try host.receive(lease.tag(packet))
                let event = try XCTUnwrap(host.lastEvent)
                XCTAssertEqual(host.events.count, count + 1)
                XCTAssertEqual(event.type, type)
                XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), Int64(key))
                XCTAssertEqual(event.getIntegerValueField(.eventSourceUserData), DesktopInput.generatedEventTag)
                XCTAssertEqual(event.flags.intersection([.maskControl, .maskCommand, .maskShift, .maskAlternate]), expected)
                if key == kVK_LeftArrow || key == kVK_RightArrow {
                    XCTAssertTrue(event.flags.contains(.maskNumericPad))
                }
            }
        }
        XCTAssertEqual(host.input.diagnostics["keysDown"], 0)
        try host.receive(lease.tag(RemoteInput(type: "release")))
    }

    @MainActor
    func testSecondaryScreenClickCountScrollAndOutOfOrderMotion() async throws {
        let host = IsolatedHost()
        let lease = ImmersiveLease(displayID: host.display, now: 0)
        try host.receive(.heartbeat(leaseID: lease.id, displayID: host.display, sequence: 0))
        let receipt = try XCTUnwrap(host.receipts.first)
        XCTAssertEqual(receipt.x, 0.5)
        XCTAssertEqual(receipt.y, 0.5)
        XCTAssertTrue(host.events.isEmpty)
        for (index, action) in ["down", "up", "down", "up"].enumerated() {
            var click = lease.tag(host.mouse(action))
            click.sequence = UInt64(2 + index)
            click.x = 1
            click.y = 0
            try host.receive(click)
            let event = try XCTUnwrap(host.lastEvent)
            XCTAssertEqual(event.location, CGPoint(x: -1, y: -100))
            XCTAssertEqual(event.getIntegerValueField(.mouseEventClickState), Int64(index / 2 + 1))
        }
        var scroll = lease.tag(RemoteInput(type: "scroll"))
        scroll.deltaX = 0.6
        scroll.deltaY = -0.75
        XCTAssertFalse(scroll.validate())
        scroll.x = 0.25
        scroll.y = 0.75
        scroll.modifiers = ["alt", "capsLock"]
        scroll.sequence = 6
        try host.receive(scroll)
        XCTAssertEqual(host.events.count, 4)
        scroll.sequence = 7
        try host.receive(scroll)
        let event = try XCTUnwrap(host.lastEvent)
        XCTAssertEqual(event.type, .scrollWheel)
        XCTAssertEqual(event.location, CGPoint(x: -1080, y: 575))
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 1)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), -1)
        XCTAssertTrue(event.flags.contains([.maskAlternate, .maskAlphaShift]))
        var late = lease.tag(host.mouse("move"))
        late.sequence = 1
        try host.receive(late, pointer: true)
        XCTAssertEqual(host.events.count, 5)
        try host.receive(lease.tag(RemoteInput(type: "release")))
    }

    @MainActor
    func testLostHeartbeatReleasesHeldModifierAndDragWithinBudget() async throws {
        let host = IsolatedHost()
        let lease = ImmersiveLease(displayID: host.display, now: 0)
        try host.receive(.heartbeat(leaseID: lease.id, displayID: host.display, sequence: 0))
        try host.receive(lease.tag(host.keyboard("MetaLeft")))
        try host.receive(lease.tag(host.mouse("down")))
        try await Task.sleep(for: .milliseconds(500))
        let lastHeartbeat = ProcessInfo.processInfo.systemUptime
        try host.receive(.heartbeat(leaseID: lease.id, displayID: host.display, sequence: 1))
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertEqual(host.input.diagnostics, ["keysDown": 1, "buttonsDown": 1])
        // Unordered pointer traffic and duplicate heartbeats must not extend the deadline.
        try host.receive(lease.tag(host.mouse("move")), pointer: true)
        try host.receive(.heartbeat(leaseID: lease.id, displayID: host.display, sequence: 1))
        while host.input.diagnostics["buttonsDown"] == 1 && ProcessInfo.processInfo.systemUptime - lastHeartbeat < 1.5 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertLessThanOrEqual(ProcessInfo.processInfo.systemUptime - lastHeartbeat, 1.5)
        XCTAssertEqual(host.input.diagnostics, ["keysDown": 0, "buttonsDown": 0])
        XCTAssertEqual(host.events.suffix(2), [.flagsChanged, .leftMouseUp])
        try host.receive(.heartbeat(leaseID: lease.id, displayID: host.display, sequence: 2))
        try host.receive(lease.tag(host.keyboard()))
        XCTAssertEqual(host.receipts.count, 2)
        XCTAssertEqual(host.input.diagnostics["keysDown"], 0)
    }

    @MainActor
    func testDisableAndFailedReplyEndTheLeaseImmediately() async throws {
        let host = IsolatedHost()
        for failure in 0...3 {
            let lease = ImmersiveLease(displayID: host.display, now: 0)
            try host.receive(.heartbeat(leaseID: lease.id, displayID: host.display, sequence: 0))
            try host.receive(lease.tag(host.keyboard()))
            XCTAssertEqual(host.input.diagnostics["keysDown"], 1)
            switch failure {
            case 0: host.input.enabled = false; host.input.enabled = true
            case 1: host.input.destination = .lockScreen; host.input.destination = .desktop
            case 2: host.input.displayID = nil; host.input.displayID = host.display
            default:
                try host.receive(.heartbeat(leaseID: lease.id, displayID: host.display, sequence: 1), canReply: false)
            }
            try host.receive(lease.tag(host.keyboard()))
            XCTAssertEqual(host.input.diagnostics["keysDown"], 0)
            XCTAssertEqual(host.events.last, .keyUp)
        }
    }
}
