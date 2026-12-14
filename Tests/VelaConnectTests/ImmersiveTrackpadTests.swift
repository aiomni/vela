import AppKit
import Testing
import RemoteCore
@testable import RemoteRTC
@testable import VelaConnect

@MainActor
struct ImmersiveTrackpadTests {
    private let display: UInt32 = 42
    private let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)

    @Test func validateSwipePackets() throws {
        let lease = ImmersiveLease(displayID: display, now: 0)
        var input = RemoteInput(type: "swipe")
        input.swipe = .init(axis: .vertical, phase: .began, progress: 0)
        #expect(!input.validate())
        input = lease.tag(input)
        #expect(input.validate())
        input.code = "ArrowUp"
        #expect(!input.validate())
        input.code = nil
        for value in [Double.nan, .infinity, -9.0] {
            input.swipe = .init(axis: .vertical, phase: .changed, progress: value)
            #expect(!input.validate())
        }
        input.swipe = .init(axis: .vertical, phase: .began, progress: 0, velocityX: 32768)
        #expect(!input.validate())
        input.swipe = .init(axis: .vertical, phase: .began, progress: 0, directionMask: 16)
        #expect(!input.validate())
        input.type = "release"
        #expect(!input.validate())
    }

    @Test func gestureRoundTripAndCancellation() throws {
        try #require(DesktopTrackpad.isSupported)
        var events = [CGEvent]()
        let receiver = DesktopInput(isolatedDisplay: bounds) { events.append($0) }
        receiver.displayID = display
        receiver.enabled = true
        defer { receiver.releaseAll() }
        var lease = ImmersiveLease(displayID: display, now: 0)
        let first = lease.heartbeat(at: 0)
        let heartbeat = try #require(first)
        receiver.receive(try #require(heartbeat.encodedPacket()), pointerChannel: false) { _ in true }
        func packet(_ swipe: RemoteTrackpadSwipe) throws -> Data {
            var input = RemoteInput(type: "swipe")
            input.swipe = swipe
            return try #require(lease.tag(input).encodedPacket())
        }
        var capture = ImmersiveSwipeCapture()
        let initial = RemoteTrackpadSwipe(axis: .horizontal, phase: .began, progress: 0)
        let rejected = try packet(initial)
        receiver.receive(rejected, pointerChannel: false)
        receiver.receive(rejected, pointerChannel: true, allowSwipes: true)
        #expect(events.isEmpty)
        let ordinary = try #require(CGEvent(source: nil))
        ordinary.type = DesktopTrackpad.swipeType
        let other = capture.accept(ordinary)
        #expect(other == .local)
        for axis in [RemoteTrackpadSwipe.Axis.horizontal, .vertical] {
            for direction in [-1.0, 1.0] {
                let samples: [RemoteTrackpadSwipe] = [
                    .init(axis: axis, phase: .began, progress: 0),
                    .init(axis: axis, phase: .changed, progress: direction * 0.5, positionX: 0.25, positionY: 0.125),
                    .init(axis: axis, phase: .changed, progress: direction * 0.375),
                    .init(axis: axis, phase: .ended, progress: direction * 0.75,
                          velocityX: axis == .horizontal ? direction * 2 : 0,
                          velocityY: axis == .vertical ? direction * 2 : 0)
                ]
                let late = try #require(DesktopTrackpad.events(for: samples[1], at: .zero, source: nil))
                let orphan = capture.accept(late.swipe)
                #expect(orphan == .local)
                receiver.receive(try packet(samples[1]), pointerChannel: false, allowSwipes: true)
                #expect(events.isEmpty)
                for sample in samples {
                    let pair = try #require(DesktopTrackpad.events(for: sample, at: .zero, source: nil))
                    let result = capture.accept(pair.swipe)
                    #expect(result == .forward(sample))
                    let marker = capture.accept(pair.marker)
                    #expect(marker == .marker)
                    let unrelated = capture.accept(pair.marker)
                    #expect(unrelated == .local)
                    receiver.receive(try packet(sample), pointerChannel: false, allowSwipes: true)
                    try #require(events.count == 2)
                    #expect(events[0].type == DesktopTrackpad.swipeType)
                    #expect(events[1].type == DesktopTrackpad.markerType)
                    #expect(DesktopTrackpad.read(events[0]) == sample)
                    for event in events {
                        #expect(event.getIntegerValueField(.eventSourceUserData) == DesktopInput.generatedEventTag)
                    }
                    events.removeAll()
                }
            }
        }
        receiver.receive(rejected, pointerChannel: false, allowSwipes: true)
        receiver.destination = .lockScreen
        receiver.receive(rejected, pointerChannel: false, allowSwipes: true)
        receiver.releaseAll()
        #expect(events.compactMap(DesktopTrackpad.read) == [initial, initial.cancellation])
    }

    @Test func invalidContinuationCancelsAndOtherGesturesStayLocal() throws {
        var capture = ImmersiveSwipeCapture()
        let first = RemoteTrackpadSwipe(axis: .horizontal, phase: .began, progress: 0.125)
        let begin = try #require(DesktopTrackpad.events(for: first, at: .zero, source: nil))
        let started = capture.accept(begin.swipe)
        #expect(started == .forward(first))
        let unrelated = try #require(begin.marker.copy())
        unrelated.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8)
        let disposition = capture.accept(unrelated)
        #expect(disposition == .local)
        let next = RemoteTrackpadSwipe(axis: .horizontal, phase: .changed, progress: 0.25)
        let changed = try #require(DesktopTrackpad.events(for: next, at: .zero, source: nil))
        let malformed = try #require(changed.swipe.copy())
        malformed.setDoubleValueField(CGEventField(rawValue: 124)!, value: 100)
        let cancelled = capture.accept(malformed)
        #expect(cancelled == .forward(first.cancellation))
        let late = capture.accept(changed.swipe)
        #expect(late == .local)
    }

    @Test func currentHostPreservesFluidPayload() throws {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27 else { return }
        let sample = RemoteTrackpadSwipe(axis: .vertical, phase: .ended, progress: -0.625,
                                         positionX: 0.5, velocityY: -1.25)
        let pair = try #require(DesktopTrackpad.events(for: sample, at: .zero, source: nil))
        pair.swipe.flags = .maskShift
        pair.swipe.setIntegerValueField(.eventSourceUserData, value: DesktopInput.generatedEventTag)
        let bytes = (try #require(pair.swipe.data)) as Data
        let header = try #require(bytes.range(of: Data([0, 96, 0x10, 0x6d])))
        let payload = bytes.suffix(from: header.upperBound)
        try #require(payload.count >= 96)
        let words = payload.withUnsafeBytes { buffer in
            (0..<24).map { buffer.loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self).littleEndian }
        }
        #expect(pair.swipe.timestamp > 0)
        #expect(pair.swipe.timestamp == pair.marker.timestamp)
        #expect(words[0] != 0 || words[1] != 0)
        #expect(words[6] == 2)
        #expect(words[8] == 23)
        #expect(words[9] == 4 << 24)
        #expect(words[11] == 32768)
        #expect(words[15] == (3 << 16) | 2)
        #expect(words[16] == -40960)
        #expect(words[18] == 9)
        #expect(words[22] == -81920)
    }

    @Test func shelfConsumesOnlyLocalClicks() throws {
        _ = NSApplication.shared
        for video in [bounds, NSRect(x: 162, y: 0, width: 876, height: 800),
                      NSRect(x: 0, y: 128, width: 1200, height: 544)] {
            let shelf = ImmersiveShelf()
            shelf.position(in: video)
            var exits = 0
            shelf.onExit = { exits += 1 }
            func route(_ type: NSEvent.EventType, top: Bool) -> Bool {
                shelf.route(type, button: 0, position: CGPoint(x: 0.5, y: top ? 0 : 0.5), video: video)
            }
            #expect(route(.leftMouseDown, top: true))
            #expect(route(.leftMouseUp, top: true))
            #expect(exits == 0)
            #expect(!route(.mouseMoved, top: false))
            #expect(!route(.leftMouseDown, top: false))
            #expect(!route(.leftMouseDragged, top: true))
            #expect(!route(.leftMouseUp, top: true))
            #expect(!shelf.expanded)
            #expect(route(.mouseMoved, top: true))
            #expect(shelf.expanded)
            #expect(route(.leftMouseDown, top: true))
            #expect(route(.leftMouseDragged, top: false))
            #expect(route(.leftMouseUp, top: false))
            #expect(exits == 0)
            #expect(route(.mouseMoved, top: true))
            #expect(route(.leftMouseDown, top: true))
            #expect(route(.leftMouseUp, top: true))
            #expect(exits == 1)
        }
    }

    @Test func orderedSwipesAndLocalExitOverWebRTC() async throws {
        _ = NSApplication.shared
        let (host, viewer) = try await immersiveLoopback()
        defer { host.close(); viewer.close() }
        let stage = TestPresentation()
        stage.shelf = ImmersiveShelf()
        stage.shelf?.position(in: bounds)
        stage.shelf?.onExit = { [weak stage] in stage?.onExit?() }
        var events = [CGEvent]()
        var released = false
        let receiver = DesktopInput(isolatedDisplay: bounds) { events.append($0) }
        receiver.displayID = display
        receiver.enabled = true
        var stopped = 0
        let control = ImmersiveControl(displayID: display, computer: "Loopback", presentation: stage,
            sessionReady: { viewer.inputChannelsReady }, send: { viewer.sendInput($0) },
            didEnd: { _ in stopped += 1 })
        defer { control.stop(); receiver.releaseAll() }
        host.onInput = { [weak host] data, pointer in
            if let packet = RemoteInput.decodePacket(data, using: JSONDecoder()) {
                if packet.type == "release" { released = true }
                if packet.swipe != nil { #expect(!pointer) }
            }
            receiver.receive(data, pointerChannel: pointer, allowSwipes: true) { host?.sendReceipt($0) == true }
        }
        viewer.onInput = { [weak control] data, pointer in
            guard !pointer, let receipt = try? JSONDecoder().decode(RemoteInputReceipt.self, from: data) else { return }
            control?.receive(receipt)
        }
        control.start()
        for _ in 0..<100 where !control.didEnter { try await Task.sleep(for: .milliseconds(10)) }
        try #require(control.didEnter)
        var swipes = [RemoteTrackpadSwipe]()
        for axis in [RemoteTrackpadSwipe.Axis.horizontal, .vertical] {
            swipes.append(.init(axis: axis, phase: .began, progress: 0))
            for index in 1...16 {
                swipes.append(.init(axis: axis, phase: .changed, progress: -Double(index) / 32))
            }
            swipes.append(.init(axis: axis, phase: .ended, progress: -0.5, velocityX: -1, velocityY: 1.5))
        }
        let interrupted = RemoteTrackpadSwipe(axis: .vertical, phase: .began, progress: 0)
        swipes.append(interrupted)
        for swipe in swipes { stage.onSwipe?(swipe, []) }
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            let event = try #require(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero,
                                            mouseButton: .left))
            if type == .mouseMoved { event.setIntegerValueField(.mouseEventDeltaY, value: -500) }
            stage.onPointer?(try #require(NSEvent(cgEvent: event)), bounds.size)
        }
        for _ in 0..<100 where !released { try await Task.sleep(for: .milliseconds(10)) }
        #expect(released)
        #expect(stage.restorations == 1)
        #expect(stopped == 1)
        #expect(events.compactMap(DesktopTrackpad.read) == swipes + [interrupted.cancellation])
        #expect(!events.contains { [.leftMouseDown, .leftMouseUp, .keyDown, .keyUp].contains($0.type) })
    }
}
