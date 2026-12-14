import AppKit
import Carbon
import IOKit.hidsystem
import XCTest
import RemoteCore
@testable import RemoteRTC
@testable import VelaConnect

final class ImmersiveControlTests: XCTestCase {
    func testHostMustAcknowledgeFreshRoundTrips() throws {
        var lease = ImmersiveLease(displayID: 55, now: 0)
        let first = try XCTUnwrap(lease.heartbeat(at: 0))
        XCTAssertEqual(first.sequence, 0)
        XCTAssertTrue(first.validate())
        XCTAssertNil(lease.heartbeat(at: 0.25))
        XCTAssertFalse(lease.confirm(.init(leaseID: UUID(), sequence: 0), at: 0.3))
        XCTAssertFalse(lease.confirm(.init(leaseID: lease.id, sequence: 1), at: 0.3))
        XCTAssertTrue(lease.confirm(.init(leaseID: lease.id, sequence: 0), at: 0.3))
        XCTAssertEqual(lease.heartbeat(at: 0.5)?.sequence, 1)
        XCTAssertEqual(lease.heartbeat(at: 0.75)?.sequence, 2)
        XCTAssertTrue(lease.confirm(.init(leaseID: lease.id, sequence: 2), at: 0.8))
        XCTAssertFalse(lease.confirm(.init(leaseID: lease.id, sequence: 1), at: 0.9))
        XCTAssertEqual(lease.heartbeat(at: 1.5)?.sequence, 3)
        XCTAssertFalse(lease.expired(at: 1.74))
        XCTAssertTrue(lease.expired(at: 1.75))
        XCTAssertFalse(lease.confirm(.init(leaseID: lease.id, sequence: 3), at: 1.76))
        XCTAssertNil(lease.heartbeat(at: 1.77))
    }

    func testPhysicalShortcutsAndEscape() throws {
        var router = ImmersiveInput(position: .zero)
        let shortcuts: [(Int, NSEvent.ModifierFlags, String)] = [
            (kVK_Tab, .command, "Tab"), (kVK_Space, .command, "Space"), (kVK_ANSI_Q, .command, "KeyQ"),
            (kVK_LeftArrow, .control, "ArrowLeft"), (kVK_RightArrow, .control, "ArrowRight"),
            (kVK_UpArrow, .control, "ArrowUp"), (kVK_DownArrow, .control, "ArrowDown"),
            (kVK_Space, .control, "Space"), (kVK_ANSI_C, .command, "KeyC"),
            (kVK_Escape, [], "Escape"), (kVK_Escape, [.control, .option, .shift], "Escape")
        ]
        for (key, flags, code) in shortcuts {
            for type in [CGEventType.keyDown, .keyUp] {
                guard case let .send(input) = router.key(UInt16(key), type: type, flags: flags) else {
                    return XCTFail("Lost a supported shortcut")
                }
                XCTAssertEqual(input.type, "key")
                XCTAssertEqual(input.code, code)
                XCTAssertEqual(input.action, type == .keyDown ? "down" : "up")
                XCTAssertEqual(input.modifiers, ImmersiveInput.modifiers(flags))
                XCTAssertNil(input.text)
                XCTAssertTrue(input.validate())
            }
        }
        guard case .exit = router.key(53, type: .keyDown, flags: [.control, .option]) else { return XCTFail() }
        guard case .system = router.key(53, type: .keyDown, flags: [.command, .option]) else { return XCTFail() }
        guard case .system = router.key(12, type: .keyDown, flags: [.control, .command]) else { return XCTFail() }
        guard case .consume = router.key(999, type: .keyDown, flags: []) else { return XCTFail() }
    }

    func testBothSidesOfModifiersReleaseIndependently() throws {
        var router = ImmersiveInput(position: .zero)
        let left = NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICELCMDKEYMASK))
        let right = NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICERCMDKEYMASK))
        let changes: [(UInt16, NSEvent.ModifierFlags, String)] = [
            (55, [.command, left], "down"), (54, [.command, right, left], "down"),
            (55, [.command, right], "up"), (54, [], "up")
        ]
        for (code, flags, expected) in changes {
            guard case let .send(input) = router.key(code, type: .flagsChanged, flags: flags) else { return XCTFail() }
            XCTAssertEqual(input.code, code == 55 ? "MetaLeft" : "MetaRight")
            XCTAssertEqual(input.action, expected)
            XCTAssertEqual(input.modifiers, flags.isEmpty ? [] : ["meta"])
        }
    }

    @MainActor
    func testCaptureStartsOnlyAfterConfirmationAndStopsLocallyFirst() async throws {
        let stage = TestPresentation()
        var sent = [RemoteInput]()
        var finished = 0
        let session = ImmersiveControl(displayID: 42, computer: "Synthetic Mac", presentation: stage,
            sessionReady: { true }, send: { input in
                sent.append(input)
                if input.type == "release" {
                    XCTAssertEqual(stage.restorations, 1)
                    return false
                }
                return true
            }, didEnd: { reason in XCTAssertNil(reason); finished += 1 })
        defer { session.stop() }
        session.start()
        XCTAssertTrue(session.requesting)
        XCTAssertFalse(session.didEnter)
        XCTAssertEqual(stage.presentations, 0)
        let id = try XCTUnwrap(sent.first?.leaseID)
        session.receive(.init(leaseID: UUID(), sequence: 0, x: 0.3, y: 0.7))
        XCTAssertEqual(stage.presentations, 0)
        let receipt = RemoteInputReceipt(leaseID: id, sequence: 0, x: 0.3, y: 0.7)
        session.receive(receipt)
        XCTAssertEqual(stage.presentations, 1)
        XCTAssertTrue(session.didEnter)
        XCTAssertEqual(sent.last?.action, "move")
        XCTAssertEqual(sent.last?.x, 0.3)
        XCTAssertEqual(sent.last?.y, 0.7)
        XCTAssertEqual(stage.onKey?(12, .keyDown, .command), true)
        XCTAssertEqual(stage.onKey?(12, .keyUp, .command), true)
        XCTAssertEqual(stage.onKey?(53, .keyDown, [.control, .option]), true)
        XCTAssertEqual(sent.filter { $0.type == "key" }.map(\.code), ["KeyQ", "KeyQ"])
        XCTAssertEqual(sent.last?.type, "release")
        XCTAssertTrue(sent.allSatisfy { $0.displayID == 42 && $0.leaseID == id && $0.validate() })
        session.receive(receipt)
        session.start()
        stage.onInterrupt?()
        session.checkConnection()
        XCTAssertEqual(finished, 1)
        XCTAssertEqual(stage.restorations, 1)
        XCTAssertEqual(stage.presentations, 1)
        XCTAssertEqual(sent.filter { $0.type == "release" }.count, 1)
    }
}

extension ImmersiveControlTests {
    @MainActor
    func testInterruptionsAndFailedStartRestoreExactlyOnce() async throws {
        enum Failure: CaseIterable { case declined, lostSession, lostFocus, disabledTap, unavailable, noDelivery, closed }
        for failure in Failure.allCases {
            let stage = TestPresentation()
            var packets = [RemoteInput]()
            var ready = true
            var ended = 0
            var error: String?
            let session = ImmersiveControl(displayID: 42, computer: "Test", presentation: stage,
                sessionReady: { ready }, send: {
                    packets.append($0)
                    return failure != .noDelivery || $0.type != "key"
                }, didEnd: { reason in ended += 1; error = reason })
            defer { session.stop() }
            stage.failStart = failure == .declined
            session.start()
            let id = try XCTUnwrap(packets.first?.leaseID)
            if failure == .unavailable { ready = false }
            session.receive(.init(leaseID: id, sequence: 0, x: 0, y: 1))
            switch failure {
            case .declined, .unavailable: break
            case .lostSession: ready = false; session.checkConnection()
            case .lostFocus: stage.onInterrupt?()
            case .disabledTap: stage.healthy = false; session.checkConnection()
            case .noDelivery: _ = stage.onKey?(59, .flagsChanged, .control)
            case .closed: session.channelFailed()
            }
            XCTAssertEqual(ended, 1)
            XCTAssertEqual(session.didEnter, failure != .unavailable && failure != .declined)
            XCTAssertNotNil(error)
            XCTAssertEqual(stage.restorations, 1)
            XCTAssertEqual(packets.last?.type, "release")
            let count = packets.count
            ready = true; stage.healthy = true
            session.checkConnection()
            session.receive(.init(leaseID: id, sequence: 0, x: 0, y: 1))
            _ = stage.onKey?(53, .keyDown, [])
            XCTAssertEqual(packets.count, count)
        }
    }

    @MainActor
    func testMouseBoundsButtonsAndTwoAxisScroll() async throws {
        var router = ImmersiveInput(position: CGPoint(x: 0.25, y: 0.5))
        let video = CGSize(width: 1000, height: 600)
        let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
            mouseCursorPosition: .zero, mouseButton: .left))
        event.setIntegerValueField(.mouseEventDeltaX, value: 125)
        event.setIntegerValueField(.mouseEventDeltaY, value: 180)
        let first = try XCTUnwrap(router.pointer(XCTUnwrap(NSEvent(cgEvent: event)), videoSize: video))
        XCTAssertEqual(first.x, 0.375)
        XCTAssertEqual(first.y, 0.8)
        event.setIntegerValueField(.mouseEventDeltaX, value: 5000)
        event.setIntegerValueField(.mouseEventDeltaY, value: -9000)
        let edge = try XCTUnwrap(router.pointer(XCTUnwrap(NSEvent(cgEvent: event)), videoSize: video))
        XCTAssertEqual(edge.x, 1)
        XCTAssertEqual(edge.y, 0)
        XCTAssertEqual(edge.sequence, 2)
        for (type, button, wireButton) in [(CGEventType.leftMouseDown, CGMouseButton.left, 0),
                                           (.rightMouseDown, .right, 2), (.otherMouseDown, .center, 1)] {
            let press = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: type,
                mouseCursorPosition: CGPoint(x: 99, y: 100), mouseButton: button))
            let click = try XCTUnwrap(router.pointer(XCTUnwrap(NSEvent(cgEvent: press)), videoSize: video))
            XCTAssertEqual(click.button, wireButton)
            XCTAssertEqual(click.x, edge.x)
            XCTAssertEqual(click.y, edge.y)
        }
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
            wheel1: 25, wheel2: -30, wheel3: 0))
        wheel.flags = .maskAlternate
        let scroll = try XCTUnwrap(router.pointer(XCTUnwrap(NSEvent(cgEvent: wheel)), videoSize: video))
        XCTAssertEqual(scroll.type, "scroll")
        XCTAssertEqual(scroll.modifiers, ["alt"])
        XCTAssertGreaterThan(try XCTUnwrap(scroll.deltaX), 0)
        XCTAssertLessThan(try XCTUnwrap(scroll.deltaY), 0)
    }

    @MainActor
    func testUnacknowledgedRequestNeverCaptures() async throws {
        let stage = TestPresentation()
        var packets = [RemoteInput]()
        var ended = false
        let session = ImmersiveControl(displayID: 42, computer: "Test", presentation: stage,
            sessionReady: { true }, send: { packets.append($0); return true }, didEnd: { _ in ended = true })
        defer { session.stop() }
        session.start()
        try await Task.sleep(for: .milliseconds(1400))
        XCTAssertTrue(ended)
        XCTAssertEqual(stage.presentations, 0)
        let id = try XCTUnwrap(packets.first?.leaseID)
        session.receive(.init(leaseID: id, sequence: 0, x: 0.2, y: 0.3))
        XCTAssertEqual(packets.map(\.type), ["heartbeat", "release"])
        XCTAssertEqual(stage.presentations, 0)
    }
}

extension ImmersiveControlTests {
    @MainActor
    func testWebRTCRoundTripAndBrokenControlPath() async throws {
        let (host, viewer) = try await immersiveLoopback()
        defer { host.close(); viewer.close() }
        let stage = TestPresentation()
        var events = [CGEventType]()
        let receiver = DesktopInput(isolatedDisplay: CGRect(x: 0, y: 0, width: 800, height: 600)) { events.append($0.type) }
        receiver.displayID = 42
        receiver.enabled = true
        var dropped = false
        var stopped = false
        var replies = 0
        let session = ImmersiveControl(displayID: 42, computer: "Loopback", presentation: stage,
            sessionReady: { viewer.inputChannelsReady },
            send: { viewer.sendInput($0) },
            didEnd: { _ in stopped = true })
        defer { session.stop() }
        host.onInput = { [weak host] data, pointer in
            guard !dropped else { return }
            receiver.receive(data, pointerChannel: pointer) { host?.sendReceipt($0) == true }
        }
        viewer.onInput = { [weak session] data, pointer in
            guard !pointer, let receipt = try? JSONDecoder().decode(RemoteInputReceipt.self, from: data) else { return }
            replies += 1
            session?.receive(receipt)
        }
        session.start()
        for _ in 0..<100 where stage.presentations == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(stage.presentations, 1)
        XCTAssertEqual(stage.onKey?(55, .flagsChanged, .command), true)
        for _ in 0..<50 where receiver.diagnostics["keysDown"] != 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(receiver.diagnostics["keysDown"], 1)
        stage.onSettings?()
        for _ in 0..<50 where receiver.diagnostics["keysDown"] != 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(receiver.diagnostics["keysDown"], 0)
        XCTAssertTrue(session.inSettings)
        stage.onResume?()
        for _ in 0..<100 where stage.presentations < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(stage.presentations, 2)
        XCTAssertEqual(stage.onKey?(55, .flagsChanged, .command), true)
        let press = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
        stage.onPointer?(try XCTUnwrap(NSEvent(cgEvent: press)), CGSize(width: 800, height: 600))
        try await Task.sleep(for: .milliseconds(1400))
        XCTAssertGreaterThanOrEqual(replies, 4)
        XCTAssertEqual(receiver.diagnostics, ["keysDown": 1, "buttonsDown": 1])
        let drag = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: .zero, mouseButton: .left))
        drag.setIntegerValueField(.mouseEventDeltaX, value: 32)
        stage.onPointer?(try XCTUnwrap(NSEvent(cgEvent: drag)), CGSize(width: 800, height: 600))
        for _ in 0..<50 where events.last != .leftMouseDragged {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(events.last, .leftMouseDragged)
        // Both transports still report connected, but no new packet reaches the host.
        dropped = true
        try await Task.sleep(for: .milliseconds(1450))
        XCTAssertTrue(viewer.inputChannelsReady)
        XCTAssertTrue(stopped)
        XCTAssertEqual(stage.restorations, 1)
        XCTAssertEqual(receiver.diagnostics, ["keysDown": 0, "buttonsDown": 0])
        XCTAssertEqual(events.suffix(2), [.flagsChanged, .leftMouseUp])
    }
}

extension ImmersiveControlTests {
    @MainActor
    func testSettingsReleaseAndRequireNewConfirmationBeforeResuming() throws {
        let stage = TestPresentation()
        var sent = [RemoteInput]()
        var ready = true
        var ended = 0
        let control = ImmersiveControl(displayID: 42, computer: "Fixture", presentation: stage,
            sessionReady: { ready }, send: { sent.append($0); return true }, didEnd: { _ in ended += 1 })
        defer { control.stop() }
        control.start()
        let first = try XCTUnwrap(sent.first?.leaseID)
        let receipt = RemoteInputReceipt(leaseID: first, sequence: 0, x: 0.5, y: 0.5)
        control.receive(receipt)
        XCTAssertEqual(stage.onKey?(12, .keyDown, .command), true)
        stage.onSettings?()
        XCTAssertTrue(control.inSettings)
        XCTAssertEqual(stage.settingsShown, 1)
        XCTAssertEqual(sent.last?.type, "release")
        let count = sent.count
        stage.onSettings?()
        control.receive(receipt)
        control.checkConnection()
        XCTAssertEqual(stage.onKey?(12, .keyUp, .command), false)
        stage.onSwipe?(RemoteTrackpadSwipe(axis: .vertical, phase: .began, progress: 0), [])
        ready = false
        control.checkConnection()
        XCTAssertFalse(stage.resumeEnabled)
        stage.onResume?()
        XCTAssertEqual(sent.count, count)
        ready = true
        control.checkConnection()
        XCTAssertTrue(stage.resumeEnabled)
        stage.onResume?()
        XCTAssertTrue(control.requesting)
        XCTAssertEqual(sent.last?.type, "heartbeat")
        let next = try XCTUnwrap(sent.last?.leaseID)
        XCTAssertNotEqual(first, next)
        control.receive(receipt)
        XCTAssertEqual(stage.presentations, 1)
        control.receive(.init(leaseID: next, sequence: 0, x: 0.6, y: 0.4))
        XCTAssertEqual(stage.presentations, 2)
        XCTAssertEqual(sent.last?.type, "pointer")
        XCTAssertEqual(sent.last?.leaseID, next)
        stage.onSettings?()
        stage.onExit?()
        stage.onResume?()
        XCTAssertEqual(ended, 1)
        XCTAssertEqual(stage.restorations, 1)
        XCTAssertEqual(sent.filter { $0.type == "release" }.count, 2)
        XCTAssertEqual(sent.filter { $0.type == "heartbeat" }.count, 2)
    }

    @MainActor
    func testSettingsButtonOwnsMatchedPressWithoutInterceptingRemoteDrags() {
        let shelf = ImmersiveShelf()
        let video = NSRect(x: 40, y: 90, width: 1180, height: 600)
        var settings = 0, exits = 0
        shelf.onSettings = { settings += 1 }
        shelf.onExit = { exits += 1 }
        func route(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat = 0.01) -> Bool {
            shelf.route(type, button: 0, position: CGPoint(x: x, y: y), video: video)
        }
        XCTAssertTrue(route(.mouseMoved, x: 0.5))
        let buttonX = (shelf.frame.minX + shelf.settings.frame.midX - video.minX) / video.width
        XCTAssertTrue(route(.leftMouseDown, x: buttonX))
        XCTAssertTrue(route(.leftMouseUp, x: 0.5))
        XCTAssertEqual(exits, 0)
        XCTAssertEqual(settings, 0)
        XCTAssertTrue(route(.leftMouseDown, x: buttonX))
        XCTAssertTrue(route(.leftMouseUp, x: buttonX))
        XCTAssertEqual(settings, 1)
        XCTAssertFalse(route(.leftMouseDown, x: 0.3, y: 0.2))
        XCTAssertFalse(route(.leftMouseDragged, x: buttonX))
        XCTAssertFalse(route(.leftMouseUp, x: buttonX))
        XCTAssertEqual(settings, 1)
        XCTAssertEqual(exits, 0)
    }
}
