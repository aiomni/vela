import AppKit
import RemoteCore

@MainActor
public final class DesktopInput {
    public nonisolated static let generatedEventTag: Int64 = 0x41575045545243
    public enum Destination { case desktop, lockScreen }
    public var destination: Destination = .desktop {
        willSet { if newValue != destination { releaseAll() } }
    }
    public var displayID: UInt32? {
        willSet { if newValue != displayID { releaseAll() } }
    }
    public var enabled = false { didSet { if !enabled { releaseAll() } } }
    private let desktopSource = CGEventSource(stateID: .privateState)
    private let consoleSource = CGEventSource(stateID: .combinedSessionState)
    private var source: CGEventSource? { destination == .lockScreen ? consoleSource : desktopSource }
    private var keys: Set<UInt16> = []
    private var buttons: Set<Int> = []
    private var location = CGPoint.zero
    private var lastSequence: UInt64 = 0
    private var second: TimeInterval = 0
    private var events = 0
    private var textBudget = 0
    private var lastClickTime: TimeInterval = 0
    private var lastClickLocation = CGPoint.zero
    private var lastClickButton = -1
    private var clickCount: Int64 = 0
    private let decoder = JSONDecoder()
    private struct Lease {
        let id: UUID
        let sequence: UInt64
        let deadline: TimeInterval
    }
    private var lease: Lease?
    private var lastReleasedID: UUID?
    private var expiry: Task<Void, Never>?
    private var activeSwipe: RemoteTrackpadSwipe?
    private var scrollRemainder = CGPoint.zero
    private let eventSink: ((CGEvent) -> Void)?
    private let isolatedBounds: CGRect?
    public init() { eventSink = nil; isolatedBounds = nil }
    /// An isolated receiver for synthetic checks. This instance never posts to macOS.
    init(isolatedDisplay: CGRect, eventSink: @escaping (CGEvent) -> Void) {
        self.eventSink = eventSink
        isolatedBounds = isolatedDisplay
    }
    public var diagnostics: [String: Int] { ["keysDown": keys.count, "buttonsDown": buttons.count] }

    private func activeBounds(for id: UInt32?) -> CGRect? {
        guard let displayID, id == displayID else { return nil }
        if let isolatedBounds { return isolatedBounds }
        guard CGDisplayIsActive(displayID) == 1 else { return nil }
        return CGDisplayBounds(displayID)
    }

    public func receive(_ data: Data, pointerChannel: Bool, allowSwipes: Bool = false,
                        acknowledge: ((RemoteInputReceipt) -> Bool)? = nil) {
        guard enabled else { return }
        guard eventSink != nil || CGPreflightPostEventAccess() else { releaseAll(); return }
        guard let input = RemoteInput.decodePacket(data, using: decoder) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - second >= 1 { second = now; events = 0; textBudget = 0 }
        events += 1
        guard events <= 1500 else { releaseAll(); return }
        if pointerChannel && !(input.type == "pointer" && input.action == "move") { return }
        if let lease, now >= lease.deadline { releaseAll() }
        if input.type == "heartbeat" {
            guard let acknowledge, let id = input.leaseID, let sequence = input.sequence,
                  destination == .desktop, let bounds = activeBounds(for: input.displayID) else { return }
            heartbeat(id: id, sequence: sequence, bounds: bounds, now: now, acknowledge: acknowledge)
            return
        }
        // Reject delayed events after release or expiry, including moves on the unordered channel.
        guard input.leaseID == lease?.id else { return }
        if lease != nil {
            guard destination == .desktop, input.displayID == displayID else { return }
        }
        if input.type == "pointer" || input.type == "scroll" {
            guard let bounds = activeBounds(for: input.displayID), bounds.width > 1, bounds.height > 1 else { return }
            if input.type == "pointer" || lease != nil {
                if let sequence = input.sequence {
                    if input.action == "move" && sequence <= lastSequence { return }
                    lastSequence = max(lastSequence, sequence)
                }
                location = CGPoint(x: bounds.minX + min(bounds.width - 1, input.x! * bounds.width),
                                   y: bounds.minY + min(bounds.height - 1, input.y! * bounds.height))
            }
        }
        let flags = flags(input.modifiers ?? [])
        switch input.type {
        case "swipe":
            guard allowSwipes, lease != nil, DesktopTrackpad.isSupported, let sample = input.swipe,
                  activeBounds(for: input.displayID) != nil else { return }
            if sample.phase == .began { cancelSwipe() }
            else if activeSwipe?.axis != sample.axis { return }
            guard postSwipe(sample, flags: flags) else { releaseAll(); return }
            activeSwipe = sample.isTerminal ? nil : sample
        case "pointer":
            let button = input.button ?? 0
            let cgButton: CGMouseButton = button == 2 ? .right : button == 1 ? .center : .left
            let type: CGEventType
            if input.action == "down" {
                if button == lastClickButton, now - lastClickTime < NSEvent.doubleClickInterval,
                   hypot(location.x - lastClickLocation.x, location.y - lastClickLocation.y) < 5 {
                    clickCount = min(3, clickCount + 1)
                } else { clickCount = 1 }
                lastClickTime = now; lastClickLocation = location; lastClickButton = button
                buttons.insert(button)
                type = button == 2 ? .rightMouseDown : button == 1 ? .otherMouseDown : .leftMouseDown
            } else if input.action == "up" {
                buttons.remove(button)
                type = button == 2 ? .rightMouseUp : button == 1 ? .otherMouseUp : .leftMouseUp
            } else {
                type = buttons.contains(0) ? .leftMouseDragged : buttons.contains(2) ? .rightMouseDragged : buttons.contains(1) ? .otherMouseDragged : .mouseMoved
            }
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: cgButton)
            event?.setIntegerValueField(.mouseEventClickState, value: clickCount)
            post(event, flags: flags)
        case "scroll":
            var dx = -input.deltaX!, dy = -input.deltaY!
            if lease != nil {
                dx += scrollRemainder.x; dy += scrollRemainder.y
                scrollRemainder = CGPoint(x: dx - dx.rounded(.towardZero), y: dy - dy.rounded(.towardZero))
                guard abs(dx) >= 1 || abs(dy) >= 1 else { return }
            }
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0)
            event?.location = location
            post(event, flags: flags)
        case "key":
            let code = KeyMap.macKeyCode[input.code!]!
            let down = input.action == "down"
            let isRepeat = down && keys.contains(code)
            if down { keys.insert(code) } else { keys.remove(code) }
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
            post(event, flags: flags)
        case "text":
            textBudget += input.text!.utf8.count
            guard textBudget <= RemoteInput.maximumTextBytes else { return }
            // Use committed Unicode; do not touch the system clipboard or record keystrokes.
            for character in input.text! {
                let units = Array(String(character).utf16)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    units.withUnsafeBufferPointer { event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress) }
                    post(event, flags: [])
                }
            }
        case "release": releaseAll()
        default: break
        }
    }

    private func heartbeat(id: UUID, sequence: UInt64, bounds: CGRect, now: TimeInterval,
                           acknowledge: (RemoteInputReceipt) -> Bool) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        if sequence == 0 {
            guard lease == nil, lastReleasedID != id else { return }
            releaseAll()
            lastClickButton = -1
            let cursor = eventSink == nil ? CGEvent(source: nil)?.location : nil
            location = cursor.flatMap { bounds.contains($0) ? $0 : nil } ?? CGPoint(x: bounds.midX, y: bounds.midY)
        } else {
            guard let lease, id == lease.id, sequence > lease.sequence else { return }
        }
        // Leave scheduling margin within the 1.5 second release budget. Only control-channel
        // heartbeats extend this deadline, never pointer traffic or the HTTPS session poll.
        lease = Lease(id: id, sequence: sequence, deadline: now + 1.2)
        if sequence == 0 {
            expiry = Task { [weak self] in
                while !Task.isCancelled, let current = self?.lease, current.id == id {
                    let remaining = current.deadline - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0 else { self?.releaseAll(); return }
                    try? await Task.sleep(for: .seconds(remaining))
                }
            }
        }
        let receipt = RemoteInputReceipt(leaseID: id, sequence: sequence,
            x: sequence == 0 ? (location.x - bounds.minX) / bounds.width : nil,
            y: sequence == 0 ? (location.y - bounds.minY) / bounds.height : nil)
        if !acknowledge(receipt) { releaseAll() }
    }
    private func flags(_ modifiers: [String]) -> CGEventFlags {
        var result: CGEventFlags = []
        if modifiers.contains("shift") { result.insert(.maskShift) }
        if modifiers.contains("control") { result.insert(.maskControl) }
        if modifiers.contains("alt") { result.insert(.maskAlternate) }
        if modifiers.contains("meta") { result.insert(.maskCommand) }
        if modifiers.contains("capsLock") { result.insert(.maskAlphaShift) }
        return result
    }
    private func post(_ event: CGEvent?, flags: CGEventFlags) {
        // Arrow/function/keypad events carry key-identity flags in addition to
        // held modifiers. Dropping them makes macOS ignore Control+Arrow for
        // Spaces and Mission Control, even though ordinary typing still works.
        let keyFlags: CGEventFlags = event?.type == .keyDown || event?.type == .keyUp
            ? (event?.flags.intersection([.maskNumericPad, .maskSecondaryFn]) ?? []) : []
        event?.flags = flags.union(keyFlags)
        event?.setIntegerValueField(.eventSourceUserData, value: Self.generatedEventTag)
        // The system password field accepts console HID events backed by the
        // combined session source. Normal desktop input stays at the session
        // tap, including virtual-only control. The host authenticates and checks
        // the current console/lock state before admitting every input message.
        if let eventSink {
            if let event { eventSink(event) }
        } else {
            event?.post(tap: destination == .lockScreen ? .cghidEventTap : .cgSessionEventTap)
        }
    }
    private func postSwipe(_ sample: RemoteTrackpadSwipe, flags: CGEventFlags) -> Bool {
        guard destination == .desktop,
              let pair = DesktopTrackpad.events(for: sample, at: location, source: source) else { return false }
        post(pair.swipe, flags: flags)
        post(pair.marker, flags: flags)
        return true
    }

    private func cancelSwipe() {
        guard let activeSwipe else { return }
        self.activeSwipe = nil
        _ = postSwipe(activeSwipe.cancellation, flags: [])
    }

    public func releaseAll() {
        cancelSwipe()
        if let lease {
            lastReleasedID = lease.id
            lastClickButton = -1
            clickCount = 0
        }
        expiry?.cancel(); expiry = nil; lease = nil
        scrollRemainder = .zero
        for code in keys { post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false), flags: []) }
        for button in buttons {
            let type: CGEventType = button == 2 ? .rightMouseUp : button == 1 ? .otherMouseUp : .leftMouseUp
            let cgButton: CGMouseButton = button == 2 ? .right : button == 1 ? .center : .left
            post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: cgButton), flags: [])
        }
        keys.removeAll(); buttons.removeAll(); lastSequence = 0
    }
}
