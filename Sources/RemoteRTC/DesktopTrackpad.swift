import CoreGraphics
import Foundation
import RemoteCore

/// Isolate the undocumented WindowServer fluid-swipe format. Its layout is
/// version-sensitive. Probe it locally before negotiating support with a peer.
/// Field references: github.com/joshuarli/iss and github.com/oomol-lab/dockswipe.
public enum DesktopTrackpad {
    public static let markerType = CGEventType(rawValue: 29)!
    public static let swipeType = CGEventType(rawValue: 30)!
    private static let majorVersion = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    private static let fluidGesture: Int64 = 23

    private enum Field: UInt32 {
        case subtype = 110, directionMask = 115, axisBits = 119, motion = 123, progress = 124
        case x = 125, y = 126, velocityX = 129, velocityY = 130, phase = 132
        case phaseAlias = 134, progressBits = 135, flavor = 138, motionBits = 139, motionAlias = 165

        var cg: CGEventField { CGEventField(rawValue: rawValue)! }
    }

    public static let isSupported: Bool = {
        guard majorVersion == 26 || majorVersion == 27 else { return false }
        for axis in [RemoteTrackpadSwipe.Axis.horizontal, .vertical] {
            let sample = RemoteTrackpadSwipe(axis: axis, phase: .changed, progress: -0.25, velocityY: 0.5)
            guard let pair = events(for: sample, at: .zero, source: nil),
                  pair.marker.type == markerType, pair.swipe.timestamp != 0,
                  read(pair.swipe) == sample else { return false }
            if majorVersion == 27 {
                // A field-only event can decode successfully even when the
                // system discarded the queue record required by this version.
                guard let bytes = pair.swipe.data,
                      (bytes as Data).range(of: Data([0, 96, 0x10, 0x6d])) != nil else { return false }
            }
        }
        return true
    }()

    /// macOS 26 uses the opposite horizontal sign from 27. Normalize at both
    /// edges so the wire sample always uses the same coordinate convention.
    private static func sign(_ axis: RemoteTrackpadSwipe.Axis) -> Double {
        majorVersion == 26 && axis == .horizontal ? -1 : 1
    }

    public static func isFluidSwipe(_ event: CGEvent) -> Bool {
        event.type == swipeType && event.getIntegerValueField(Field.subtype.cg) == fluidGesture
    }

    public static func isCompanion(_ event: CGEvent) -> Bool {
        guard event.type == markerType else { return false }
        let subtype = event.getIntegerValueField(Field.subtype.cg)
        return subtype == 0 || subtype == fluidGesture
    }

    public static func read(_ event: CGEvent) -> RemoteTrackpadSwipe? {
        func integer(_ field: Field) -> Int64 { event.getIntegerValueField(field.cg) }
        func number(_ field: Field) -> Double { event.getDoubleValueField(field.cg) }
        guard isFluidSwipe(event),
              let motion = UInt16(exactly: integer(.motion)), let axis = RemoteTrackpadSwipe.Axis(rawValue: motion),
              let state = UInt8(exactly: integer(.phase)), let phase = RemoteTrackpadSwipe.Phase(rawValue: state),
              let mask = UInt32(exactly: integer(.directionMask)) else { return nil }
        let sample = RemoteTrackpadSwipe(axis: axis, phase: phase, progress: number(.progress) * sign(axis),
            positionX: number(.x), positionY: number(.y), velocityX: number(.velocityX) * sign(axis),
            velocityY: number(.velocityY), directionMask: mask)
        return sample.isValid ? sample : nil
    }

    /// Construct both events from scratch. Never deserialize remote CGEvent data.
    static func events(for sample: RemoteTrackpadSwipe, at point: CGPoint, source: CGEventSource?)
        -> (swipe: CGEvent, marker: CGEvent)? {
        guard sample.isValid, let event = CGEvent(source: source), let marker = CGEvent(source: source) else { return nil }
        func integer(_ field: Field, _ value: Int64) { event.setIntegerValueField(field.cg, value: value) }
        func number(_ field: Field, _ value: Double) { event.setDoubleValueField(field.cg, value: value) }
        let progress = sample.progress * sign(sample.axis)
        let motion = Int64(sample.axis.rawValue)
        let phase = Int64(sample.phase.rawValue)
        let axisBits = Double(Float(bitPattern: UInt32(motion)))
        event.type = swipeType
        // Stamp on the receiving Mac. Remote uptime has a different clock origin.
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        event.location = point
        marker.type = markerType
        marker.location = point
        marker.timestamp = event.timestamp
        integer(.subtype, fluidGesture)
        integer(.motion, motion)
        integer(.phase, phase)
        integer(.phaseAlias, phase)
        integer(.directionMask, Int64(sample.directionMask))
        number(.progress, progress)
        number(.x, sample.positionX)
        number(.y, sample.positionY)
        number(.velocityX, sample.velocityX * sign(sample.axis))
        number(.velocityY, sample.velocityY)
        switch majorVersion {
        case 26:
            integer(.progressBits, Int64(Float(progress).bitPattern))
            number(.axisBits, axisBits)
            number(.motionBits, axisBits)
            integer(.motionAlias, motion)
            return (event, marker)
        case 27:
            integer(.flavor, 3)
            guard let swipe = withFluidPayload(event, sample: sample) else { return nil }
            return (swipe, marker)
        default: return nil
        }
    }

    /// macOS 27 also reads a local IOHIDSystemQueueElement. Encode only the
    /// fixed fluid gesture and velocity records. All IDs and reserved bits are zero.
    private static func withFluidPayload(_ event: CGEvent, sample: RemoteTrackpadSwipe) -> CGEvent? {
        guard let encoded = event.data else { return nil }
        var data = encoded as Data
        guard data.starts(with: [0, 0, 0, 2]) else { return nil }
        func fixed(_ number: Double) -> UInt32 {
            let raw = Int32(number * 65536)
            return UInt32(bitPattern: raw != 0 || number == 0 ? raw : (number < 0 ? -1 : 1))
        }
        let velocity = sample.velocityX != 0 || sample.velocityY != 0 || sample.phase == .ended
        // IOHID uses absolute clock ticks, while CGEvent uses nanoseconds.
        let time = mach_absolute_time()
        var words: [UInt32] = [
            UInt32(truncatingIfNeeded: time), UInt32(time >> 32), 0, 0, 0, 0, velocity ? 2 : 1,
            40, UInt32(fluidGesture), UInt32(sample.phase.rawValue) << 24, 0,
            fixed(sample.positionX), fixed(sample.positionY), 0, sample.directionMask,
            UInt32(sample.axis.rawValue) | (3 << 16), fixed(sample.progress)
        ]
        if velocity {
            words += [28, 9, 0, 1, fixed(sample.velocityX), fixed(sample.velocityY), 0]
        }
        let length = UInt16(words.count * MemoryLayout<UInt32>.size)
        let field: UInt16 = 4205
        withUnsafeBytes(of: length.bigEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: field.bigEndian) { data.append(contentsOf: $0) }
        words.map(\.littleEndian).withUnsafeBytes { data.append(contentsOf: $0) }
        return CGEvent(withDataAllocator: nil, data: data as CFData)
    }
}
