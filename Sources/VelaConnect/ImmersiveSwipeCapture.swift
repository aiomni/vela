import RemoteCore
import RemoteRTC
import CoreGraphics

/// Only take ownership at the beginning of a recognized swipe. A gesture that
/// was already in flight before entry must finish on the local Mac.
struct ImmersiveSwipeCapture {
    enum Result: Equatable {
        case local, marker, forward(RemoteTrackpadSwipe)
    }

    private var activeSwipe: RemoteTrackpadSwipe?
    private var markerTime: CGEventTimestamp?

    mutating func accept(_ event: CGEvent) -> Result {
        if event.type == DesktopTrackpad.markerType {
            defer { markerTime = nil }
            guard DesktopTrackpad.isCompanion(event), let time = markerTime,
                  event.timestamp >= time, event.timestamp - time < 5_000_000 else {
                return .local
            }
            return .marker
        }
        markerTime = nil
        guard DesktopTrackpad.isFluidSwipe(event) else { return .local }
        guard let swipe = DesktopTrackpad.read(event),
              swipe.phase == .began || activeSwipe?.axis == swipe.axis else {
            // Do not strand a half-finished gesture if the system changes its
            // axis or produces a sample we cannot represent on the wire.
            guard let cancellation = activeSwipe?.cancellation else { return .local }
            activeSwipe = nil
            markerTime = event.timestamp
            return .forward(cancellation)
        }
        activeSwipe = swipe.isTerminal ? nil : swipe
        markerTime = event.timestamp
        return .forward(swipe)
    }
}
