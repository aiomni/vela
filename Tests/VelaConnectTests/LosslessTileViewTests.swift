import AppKit
import CoreVideo
@testable import RemoteRTC
@testable import VelaConnect
import XCTest

final class LosslessTileViewTests: XCTestCase {
    @MainActor
    func testDrawingCoalescesTilesAndNeverReusesAnOldDecodedFrame() throws {
        let view = LosslessTileView(frame: NSRect(x: 0, y: 0, width: 64, height: 32))
        var buffer: CVPixelBuffer?
        let result = CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        XCTAssertEqual(result, kCVReturnSuccess)
        let pixels = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        if let base = CVPixelBufferGetBaseAddress(pixels) { memset(base, 255, CVPixelBufferGetDataSize(pixels)) }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        let frame = DesktopDecodedFrame(timestamp: 17, width: 64, height: 32, pixels: pixels, receivedAt: 0)
        let tile = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        var tiles: [DesktopLosslessTile] = []
        view.present(frame)
        for x in 0..<10 {
            tiles.append(DesktopLosslessTile(x: 2 * x, y: 0, image: tile))
            view.update(tiles: tiles, timestamp: 17, width: 64, height: 32)
            XCTAssertNil(view.baseImage)
        }
        let first = try XCTUnwrap(view.imageForDrawing())
        view.update(tiles: tiles, timestamp: 17, width: 64, height: 32)
        XCTAssertTrue(first === view.imageForDrawing())
        view.present(frame)
        view.update(tiles: tiles, timestamp: 17, width: 64, height: 32)
        XCTAssertNil(view.baseImage)
        XCTAssertFalse(first === (try XCTUnwrap(view.imageForDrawing())))
        view.update(tiles: tiles, timestamp: 18, width: 64, height: 32)
        XCTAssertNil(view.imageForDrawing())
        view.update(tiles: tiles, timestamp: 17, width: 32, height: 32)
        XCTAssertNil(view.imageForDrawing())
        view.update(tiles: tiles, timestamp: nil, width: 64, height: 32)
        XCTAssertNil(view.imageForDrawing())
        view.update(tiles: tiles, timestamp: 17, width: 64, height: 32)
        view.present(nil)
        view.update(tiles: tiles, timestamp: 17, width: 64, height: 32)
        XCTAssertTrue(view.isHidden)
        XCTAssertNil(view.imageForDrawing())
    }
}
