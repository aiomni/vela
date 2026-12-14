/// One sample of a continuous swipe. Keep the transport independent of system
/// event objects, device IDs, application commands, and keyboard shortcuts.
public struct RemoteTrackpadSwipe: Codable, Sendable, Equatable {
    public enum Axis: UInt16, Codable, Sendable { case horizontal = 1, vertical = 2 }
    public enum Phase: UInt8, Codable, Sendable { case began = 1, changed = 2, ended = 4, cancelled = 8 }

    public let axis: Axis
    public var phase: Phase
    public let progress: Double
    public let positionX: Double
    public let positionY: Double
    public let velocityX: Double
    public let velocityY: Double
    public let directionMask: UInt32

    public init(axis: Axis, phase: Phase, progress: Double, positionX: Double = 0, positionY: Double = 0,
                velocityX: Double = 0, velocityY: Double = 0, directionMask: UInt32 = 0) {
        self.axis = axis
        self.phase = phase
        self.progress = progress
        self.positionX = positionX
        self.positionY = positionY
        self.velocityX = velocityX
        self.velocityY = velocityY
        self.directionMask = directionMask
    }

    public var isValid: Bool {
        // All values must also fit in the host's signed 16.16 representation.
        abs(progress) <= 8 && abs(positionX) <= 32767 && abs(positionY) <= 32767 &&
        abs(velocityX) <= 32767 && abs(velocityY) <= 32767 && directionMask <= 0x0f
    }

    public var isTerminal: Bool { phase == .ended || phase == .cancelled }

    public var cancellation: Self {
        Self(axis: axis, phase: .cancelled, progress: progress, positionX: positionX, positionY: positionY,
             directionMask: directionMask)
    }
}
