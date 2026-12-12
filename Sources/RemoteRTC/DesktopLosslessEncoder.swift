import CoreImage
import CoreVideo
import Foundation
import ImageIO

struct DesktopLosslessKey: Equatable, Sendable {
    let marker: DesktopFrameMarker
    let pixelFormat: OSType
}

enum DesktopLosslessResult: Sendable {
    case notReady, cancelled, failed
    // An empty completed scan is a definitive result for this content.
    case encoded([DesktopLosslessChunk])
}

/// Work is divided between complete tiles. A slow PNG encoder can finish the
/// current tile before yielding, but never restarts a partially scanned frame.
struct DesktopLosslessEncoder {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private let image: CGImage
    private let marker: DesktopFrameMarker
    private var packets: [DesktopLosslessChunk] = []
    private var byteCount = 0
    private(set) var nextTile = 0

    init?(pixels: CVPixelBuffer, marker: DesktopFrameMarker) {
        guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetWidth(pixels) == marker.width, CVPixelBufferGetHeight(pixels) == marker.height,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = Self.context.createCGImage(CIImage(cvPixelBuffer: pixels),
                  from: CGRect(x: 0, y: 0, width: marker.width, height: marker.height),
                  format: .RGBA8, colorSpace: space) else { return nil }
        self.image = image
        self.marker = marker
    }

    /// Nil requests another bounded slice on the same worker.
    mutating func encodeSlice(budget: TimeInterval = 0.08) -> DesktopLosslessResult? {
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        let columns = (marker.width + 511) / 512
        let total = columns * ((marker.height + 511) / 512)
        while nextTile < total {
            if Task.isCancelled { return .cancelled }
            let x = nextTile % columns * 512, y = nextTile / columns * 512
            let width = min(512, marker.width - x), height = min(512, marker.height - y)
            let data = NSMutableData()
            guard let tile = image.cropping(to: CGRect(x: x, y: y, width: width, height: height)),
                  let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return .failed }
            CGImageDestinationAddImage(destination, tile, nil)
            guard CGImageDestinationFinalize(destination) else { return .failed }
            nextTile += 1
            if data.length <= 131_072 {
                byteCount += data.length
                guard byteCount <= 524_288 else { return .encoded(packets) }
                let bytes = data as Data
                let count = (bytes.count + 8191) / 8192
                for part in 0..<count {
                    packets.append(DesktopLosslessChunk(epoch: marker.epoch, version: marker.version,
                        width: marker.width, height: marker.height, x: x, y: y, tileWidth: width, tileHeight: height,
                        part: part, count: count, data: bytes.subdata(in: part * 8192..<min(bytes.count, (part + 1) * 8192))))
                }
            }
            if nextTile < total, ProcessInfo.processInfo.systemUptime >= deadline { return nil }
        }
        return .encoded(packets)
    }
}
