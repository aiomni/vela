import Foundation

public struct RemoteDisplay: Codable, Sendable, Equatable {
    public let id: UInt32
    public let name: String
    public let width: Int
    public let height: Int
    public let isVirtual: Bool?
    public let logicalWidth: Int?
    public let logicalHeight: Int?
    public init(id: UInt32, name: String, width: Int, height: Int, isVirtual: Bool? = nil,
                logicalWidth: Int? = nil, logicalHeight: Int? = nil) {
        self.id = id; self.name = name; self.width = width; self.height = height
        self.isVirtual = isVirtual; self.logicalWidth = logicalWidth; self.logicalHeight = logicalHeight
    }
}

public struct RemoteICECandidate: Codable, Sendable {
    public let candidate: String
    public let sdpMid: String?
    public let sdpMLineIndex: Int32
    public init(candidate: String, sdpMid: String?, sdpMLineIndex: Int32) {
        self.candidate = candidate; self.sdpMid = sdpMid; self.sdpMLineIndex = sdpMLineIndex
    }
}

public struct RemoteInput: Codable, Sendable {
    public static let maximumPacketBytes = 16_384
    public static let maximumTextBytes = 8_192
    public var type: String
    public var action: String?
    public var x: Double?
    public var y: Double?
    public var button: Int?
    public var code: String?
    public var text: String?
    public var deltaX: Double?
    public var deltaY: Double?
    public var modifiers: [String]?
    public var sequence: UInt64?
    public var displayID: UInt32?
    /// Only immersive control tags events. Normal viewers keep the original wire format.
    public var leaseID: UUID?
    public var swipe: RemoteTrackpadSwipe?
    public init(type: String) { self.type = type }
    public static func heartbeat(leaseID: UUID, displayID: UInt32, sequence: UInt64) -> Self {
        var input = Self(type: "heartbeat")
        input.leaseID = leaseID
        input.displayID = displayID
        input.sequence = sequence
        return input
    }
    public func validate() -> Bool {
        if type == "text" { return encodedPacket() != nil }
        return validFields()
    }

    public func encodedPacket(using encoder: JSONEncoder = JSONEncoder()) -> Data? {
        guard validFields(), let packet = try? encoder.encode(self),
              packet.count <= Self.maximumPacketBytes else { return nil }
        return packet
    }

    /// Incoming JSON has already been escaped by its sender. Check its actual
    /// bytes, since another encoder may use different optional escapes.
    public static func decodePacket(_ packet: Data, using decoder: JSONDecoder) -> Self? {
        guard packet.count <= maximumPacketBytes, let input = try? decoder.decode(Self.self, from: packet),
              input.validFields() else { return nil }
        return input
    }

    private func validFields() -> Bool {
        if leaseID != nil && (displayID == nil || type == "text") { return false }
        if type != "swipe" && swipe != nil { return false }
        switch type {
        case "swipe":
            guard leaseID != nil, swipe?.isValid == true, action == nil, code == nil, text == nil,
                  button == nil, x == nil, y == nil, deltaX == nil, deltaY == nil, sequence == nil else { return false }
        case "heartbeat":
            guard leaseID != nil, sequence != nil, action == nil, code == nil, text == nil,
                  button == nil, x == nil, y == nil, modifiers == nil, deltaX == nil, deltaY == nil else { return false }
        case "pointer":
            guard let action, ["move", "down", "up"].contains(action),
                  let x, let y, x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y),
                  (0...2).contains(button ?? 0), displayID != nil else { return false }
        case "scroll":
            guard let deltaX, let deltaY, deltaX.isFinite, deltaY.isFinite,
                  abs(deltaX) <= 2000, abs(deltaY) <= 2000, displayID != nil else { return false }
            if leaseID != nil {
                guard let x, let y, (0...1).contains(x), (0...1).contains(y) else { return false }
            }
        case "key":
            guard let code, KeyMap.macKeyCode[code] != nil, ["down", "up"].contains(action ?? "") else { return false }
        case "text":
            guard let text, !text.isEmpty, text.utf8.count <= Self.maximumTextBytes else { return false }
        case "release": break
        default: return false
        }
        let allowed = leaseID == nil ? ["shift", "control", "alt", "meta"] : ["shift", "control", "alt", "meta", "capsLock"]
        return (modifiers ?? []).count <= allowed.count && (modifiers ?? []).allSatisfy(allowed.contains)
    }
}

/// The first acknowledgement also aligns the viewer with the host's visible pointer.
public struct RemoteInputReceipt: Codable, Sendable {
    public let leaseID: UUID
    public let sequence: UInt64
    public let x: Double?
    public let y: Double?

    public init(leaseID: UUID, sequence: UInt64, x: Double? = nil, y: Double? = nil) {
        self.leaseID = leaseID
        self.sequence = sequence
        self.x = x
        self.y = y
    }
}

public enum KeyMap {
    /// DOM KeyboardEvent.code maps physical keys; committed IME text uses the separate text message.
    public static let macKeyCode: [String: UInt16] = [
        "KeyA":0,"KeyS":1,"KeyD":2,"KeyF":3,"KeyH":4,"KeyG":5,"KeyZ":6,"KeyX":7,"KeyC":8,"KeyV":9,
        "KeyB":11,"KeyQ":12,"KeyW":13,"KeyE":14,"KeyR":15,"KeyY":16,"KeyT":17,
        "Digit1":18,"Digit2":19,"Digit3":20,"Digit4":21,"Digit6":22,"Digit5":23,"Equal":24,"Digit9":25,
        "Digit7":26,"Minus":27,"Digit8":28,"Digit0":29,"BracketRight":30,"KeyO":31,"KeyU":32,
        "BracketLeft":33,"KeyI":34,"KeyP":35,"Enter":36,"KeyL":37,"KeyJ":38,"Quote":39,"KeyK":40,
        "Semicolon":41,"Backslash":42,"Comma":43,"Slash":44,"KeyN":45,"KeyM":46,"Period":47,
        "Tab":48,"Space":49,"Backquote":50,"Backspace":51,"Escape":53,"MetaRight":54,"MetaLeft":55,
        "ShiftLeft":56,"CapsLock":57,"AltLeft":58,"ControlLeft":59,"ShiftRight":60,"AltRight":61,"ControlRight":62,
        "NumpadDecimal":65,"NumpadMultiply":67,"NumpadAdd":69,"NumLock":71,"NumpadDivide":75,
        "NumpadEnter":76,"NumpadSubtract":78,"NumpadEqual":81,"Numpad0":82,"Numpad1":83,"Numpad2":84,
        "Numpad3":85,"Numpad4":86,"Numpad5":87,"Numpad6":88,"Numpad7":89,"Numpad8":91,"Numpad9":92,
        "F5":96,"F6":97,"F7":98,"F3":99,"F8":100,"F9":101,"F11":103,"F13":105,"F16":106,
        "F14":107,"F10":109,"F12":111,"F15":113,"Insert":114,"Home":115,"PageUp":116,"Delete":117,
        "F4":118,"End":119,"F2":120,"PageDown":121,"F1":122,"ArrowLeft":123,"ArrowRight":124,"ArrowDown":125,"ArrowUp":126
    ]
}
