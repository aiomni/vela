import AppKit
import Carbon
import IOKit.hidsystem
import RemoteCore

/// A round trip must succeed before capture starts. Receipt age is measured from
/// when the viewer sent the heartbeat so queued replies cannot keep capture alive.
struct ImmersiveLease {
    let id = UUID()
    let displayID: UInt32
    private var sent: [UInt64: TimeInterval] = [:]
    private var sequence: UInt64 = 0
    private var confirmedAt: TimeInterval?
    private let startedAt: TimeInterval
    var confirmed: Bool { confirmedAt != nil }

    init(displayID: UInt32, now: TimeInterval) {
        self.displayID = displayID
        startedAt = now
    }

    func expired(at now: TimeInterval) -> Bool {
        now - (confirmedAt ?? startedAt) >= 1
    }

    mutating func heartbeat(at now: TimeInterval) -> RemoteInput? {
        guard !expired(at: now), sequence == 0 || confirmed else { return nil }
        sent[sequence] = now
        defer { sequence += 1 }
        return .heartbeat(leaseID: id, displayID: displayID, sequence: sequence)
    }

    mutating func confirm(_ receipt: RemoteInputReceipt, at now: TimeInterval) -> Bool {
        guard receipt.leaseID == id, !expired(at: now), let time = sent[receipt.sequence],
              now - time < 1 else { return false }
        confirmedAt = time
        sent = sent.filter { $0.key > receipt.sequence }
        return true
    }

    func tag(_ input: RemoteInput) -> RemoteInput {
        var tagged = input
        tagged.leaseID = id
        tagged.displayID = displayID
        return tagged
    }
}

/// Track physical sides separately when AppKit only supplies aggregate flags.
struct ModifierKeyState {
    private var pressed = Set<UInt16>()
    private static let modifierKeys: [UInt16: (NSEvent.ModifierFlags, UInt, UInt)] = [
        54: (.command, UInt(NX_DEVICERCMDKEYMASK), UInt(NX_DEVICELCMDKEYMASK)),
        55: (.command, UInt(NX_DEVICELCMDKEYMASK), UInt(NX_DEVICERCMDKEYMASK)),
        56: (.shift, UInt(NX_DEVICELSHIFTKEYMASK), UInt(NX_DEVICERSHIFTKEYMASK)),
        60: (.shift, UInt(NX_DEVICERSHIFTKEYMASK), UInt(NX_DEVICELSHIFTKEYMASK)),
        58: (.option, UInt(NX_DEVICELALTKEYMASK), UInt(NX_DEVICERALTKEYMASK)),
        61: (.option, UInt(NX_DEVICERALTKEYMASK), UInt(NX_DEVICELALTKEYMASK)),
        59: (.control, UInt(NX_DEVICELCTLKEYMASK), UInt(NX_DEVICERCTLKEYMASK)),
        62: (.control, UInt(NX_DEVICERCTLKEYMASK), UInt(NX_DEVICELCTLKEYMASK)),
        57: (.capsLock, 0, 0)
    ]

    mutating func update(_ keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool? {
        guard let (mask, side, other) = Self.modifierKeys[keyCode] else { return nil }
        let down = flags.rawValue & (side | other) != 0
            ? flags.rawValue & side != 0
            : flags.contains(mask) && !pressed.contains(keyCode)
        if down { pressed.insert(keyCode) } else { pressed.remove(keyCode) }
        return down
    }
}

/// Translate only supported physical inputs. No key characters or local text
/// composition are read. The host's keyboard layout and input method own typing.
struct ImmersiveInput {
    enum KeyAction {
        case send(RemoteInput)
        case consume
        case exit
        case system
    }

    private(set) var position: CGPoint
    private var sequence: UInt64 = 0
    private var modifierState = ModifierKeyState()

    init(position: CGPoint) {
        self.position = position
    }

    static let webCodes = Dictionary(KeyMap.macKeyCode.map { ($1, $0) }, uniquingKeysWith: { first, _ in first })

    static func modifiers(_ flags: NSEvent.ModifierFlags, includeCapsLock: Bool = false) -> [String] {
        var result = [String]()
        if flags.contains(.shift) { result.append("shift") }
        if flags.contains(.control) { result.append("control") }
        if flags.contains(.option) { result.append("alt") }
        if flags.contains(.command) { result.append("meta") }
        if includeCapsLock && flags.contains(.capsLock) { result.append("capsLock") }
        return result
    }

    static func isSystemShortcut(_ keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        let chord = flags.intersection([.command, .control, .option, .shift])
        return (keyCode == kVK_Escape && chord.contains([.command, .option])) ||
            (keyCode == kVK_ANSI_Q && chord == [.command, .control])
    }

    mutating func key(_ keyCode: UInt16, type: CGEventType, flags: NSEvent.ModifierFlags) -> KeyAction {
        // Force Quit and the local lock shortcut stay with macOS.
        if Self.isSystemShortcut(keyCode, flags: flags) { return .system }
        let chord = flags.intersection([.command, .control, .option, .shift])
        if keyCode == kVK_Escape && chord == [.control, .option] {
            return type == .keyDown ? .exit : .consume
        }
        guard let code = Self.webCodes[keyCode] else { return .consume }
        let down: Bool
        switch type {
        case .keyDown: down = true
        case .keyUp: down = false
        case .flagsChanged:
            guard let pressed = modifierState.update(keyCode, flags: flags) else { return .consume }
            down = pressed
        default: return .consume
        }
        var input = RemoteInput(type: "key")
        input.code = code
        input.action = down ? "down" : "up"
        input.modifiers = Self.modifiers(flags, includeCapsLock: true)
        return .send(input)
    }

    mutating func pointerMove() -> RemoteInput {
        var move = RemoteInput(type: "pointer")
        move.action = "move"
        move.button = 0
        return positioned(move, flags: [])
    }

    private mutating func positioned(_ packet: RemoteInput, flags: NSEvent.ModifierFlags) -> RemoteInput {
        var input = packet
        sequence += 1
        input.sequence = sequence
        input.x = position.x
        input.y = position.y
        input.modifiers = Self.modifiers(flags, includeCapsLock: true)
        return input
    }

    mutating func pointer(_ event: NSEvent, videoSize: CGSize) -> RemoteInput? {
        guard videoSize.width > 0, videoSize.height > 0 else { return nil }
        if event.type == .scrollWheel {
            var input = RemoteInput(type: "scroll")
            let scale = event.hasPreciseScrollingDeltas ? 1.0 : 16.0
            input.deltaX = min(2000, max(-2000, -event.scrollingDeltaX * scale))
            input.deltaY = min(2000, max(-2000, -event.scrollingDeltaY * scale))
            // Carry the target with the scroll. The last move might be late or lost.
            return positioned(input, flags: event.modifierFlags)
        }
        var input = RemoteInput(type: "pointer")
        switch event.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            position.x = min(1, max(0, position.x + event.deltaX / videoSize.width))
            position.y = min(1, max(0, position.y + event.deltaY / videoSize.height))
            input.action = "move"
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: input.action = "down"
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: input.action = "up"
        default: return nil
        }
        guard (0...2).contains(event.buttonNumber) else { return nil }
        input.button = [0, 2, 1][event.buttonNumber]
        return positioned(input, flags: event.modifierFlags)
    }
}
