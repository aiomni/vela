import CoreVideo
import Foundation
@testable import RemoteRTC
import XCTest

@MainActor
private final class SyntheticLosslessSource: LosslessSource {
    var losslessKey: DesktopLosslessKey?
    var result: DesktopLosslessResult = .encoded([])
    var scans = 0
    var pixels: CVPixelBuffer?
    var slices = 0
    func encodeLossless(for key: DesktopLosslessKey) async -> DesktopLosslessResult {
        scans += 1
        guard let pixels else { return result }
        guard var scan = DesktopLosslessEncoder(pixels: pixels, marker: key.marker) else { return .failed }
        while !Task.isCancelled {
            slices += 1
            if let result = scan.encodeSlice() { return result }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return .cancelled }
        }
        return .cancelled
    }
}

@MainActor
private final class SyntheticLosslessChannel: LosslessChannel {
    let frameIdentity = DesktopFrameIdentity()
    var enhancementReady = true
    var writable = true
    var packets = 0
    func sendEnhancement(_ data: Data) -> Bool {
        guard writable else { return false }
        packets += 1
        return true
    }
}

final class DesktopLosslessSenderTests: XCTestCase {
    private func key(_ version: Int = 1, epoch: String = "scene", format: OSType = kCVPixelFormatType_32BGRA,
                     width: Int = 1024, height: Int = 512) -> DesktopLosslessKey {
        DesktopLosslessKey(marker: DesktopFrameMarker(epoch: epoch, version: version, width: width, height: height),
                           pixelFormat: format)
    }

    private func pixels(_ key: DesktopLosslessKey, noisy: Bool) throws -> CVPixelBuffer {
        let width = key.marker.width, height = key.marker.height
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, key.pixelFormat,
                                        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        let frame = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(frame, [])
        defer { CVPixelBufferUnlockBaseAddress(frame, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(frame))
        var random: UInt32 = 1234567
        for y in 0..<height {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(frame)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<width {
                random ^= random << 13; random ^= random >> 17; random ^= random << 5
                row[x] = noisy ? random | 0xff000000 : 0xffcccccc
            }
        }
        return frame
    }

    func testPNGSlicesResumeAtNextTileAndSkipOnlyOversizedTiles() throws {
        for noisy in [true, false] {
            let identity = key()
            var scan = try XCTUnwrap(DesktopLosslessEncoder(pixels: pixels(identity, noisy: noisy), marker: identity.marker))
            XCTAssertNil(scan.encodeSlice(budget: 0))
            XCTAssertEqual(scan.nextTile, 1)
            guard case let .encoded(chunks) = scan.encodeSlice(budget: 0) else { return XCTFail("Incomplete scan") }
            XCTAssertEqual(scan.nextTile, 2)
            XCTAssertEqual(Set(chunks.map(\.x)), noisy ? [] : [0, 512])
            XCTAssertTrue(chunks.allSatisfy { $0.data.count <= 8192 && $0.epoch == identity.marker.epoch })
        }
    }

    @MainActor
    func testOnlyCompletedScansAreCachedAndIdentityIncludesFormatAndSession() async throws {
        let sender = DesktopLosslessSender(), source = SyntheticLosslessSource()
        var channel = SyntheticLosslessChannel()
        defer { sender.stop() }
        func tick() async throws {
            sender.update(source: source, channel: channel, enabled: true, availableBitrate: 5_000_000)
            for _ in 0..<100 where sender.isEncoding { try await Task.sleep(for: .milliseconds(1)) }
            XCTAssertFalse(sender.isEncoding)
            XCTAssertFalse(sender.isFlushing)
        }
        try await tick()
        XCTAssertEqual(source.scans, 0)
        source.losslessKey = key()
        for result in [DesktopLosslessResult.notReady, .failed, .cancelled, .encoded([])] {
            source.result = result
            try await tick()
        }
        for _ in 0..<30 { try await tick() }
        XCTAssertEqual(source.scans, 4)
        for next in [key(2), key(2, epoch: "next"), key(2, epoch: "next", width: 512),
                     key(2, epoch: "next", format: kCVPixelFormatType_32ARGB, width: 512)] {
            source.losslessKey = next
            try await tick(); try await tick()
        }
        XCTAssertEqual(source.scans, 8)
        channel = SyntheticLosslessChannel()
        try await tick()
        sender.update(source: source, channel: channel, enabled: false, availableBitrate: 5_000_000)
        try await tick()
        XCTAssertEqual(source.scans, 10)
        XCTAssertEqual(channel.packets, 0)
    }

    @MainActor
    func testTimerStopsAfterQueueDrainsAndOnSceneChange() async throws {
        let sender = DesktopLosslessSender(), source = SyntheticLosslessSource(), channel = SyntheticLosslessChannel()
        defer { sender.stop() }
        source.losslessKey = key()
        source.result = .encoded([DesktopLosslessChunk(epoch: "scene", version: 1, width: 1024, height: 512,
            x: 0, y: 0, tileWidth: 512, tileHeight: 512, part: 0, count: 1, data: Data([1]))])
        for changeScene in [true, false] {
            channel.writable = false
            sender.update(source: source, channel: channel, enabled: true, availableBitrate: 5_000_000)
            for _ in 0..<100 where !sender.isFlushing { try await Task.sleep(for: .milliseconds(1)) }
            XCTAssertTrue(sender.isFlushing)
            if changeScene {
                source.losslessKey = nil
                sender.update(source: source, channel: channel, enabled: true, availableBitrate: 5_000_000)
                source.losslessKey = key()
            }
            channel.writable = true
            for _ in 0..<100 where sender.isFlushing { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(sender.isFlushing)
            XCTAssertEqual(channel.packets, changeScene ? 0 : 1)
        }
    }

    @MainActor
    func testStaticNoiseThenNewSolidFrame() async throws {
        let liveDuration = ProcessInfo.processInfo.environment["VELA_SYNTHETIC_STATIC_30S"] == "1"
        let sender = DesktopLosslessSender(), source = SyntheticLosslessSource(), channel = SyntheticLosslessChannel()
        defer { sender.stop() }
        let identity = key(width: liveDuration ? 2560 : 1024, height: liveDuration ? 1440 : 512)
        source.losslessKey = identity
        source.pixels = try pixels(identity, noisy: true)
        for _ in 0..<30 {
            sender.update(source: source, channel: channel, enabled: true, availableBitrate: 10_000_000)
            if liveDuration { try await Task.sleep(for: .seconds(1)) }
            else { for _ in 0..<200 where sender.isEncoding { try await Task.sleep(for: .milliseconds(10)) } }
        }
        XCTAssertEqual(source.scans, 1)
        XCTAssertFalse(sender.isEncoding)
        XCTAssertFalse(sender.isFlushing)
        XCTAssertEqual(channel.packets, 0)
        if liveDuration { print("Static noise scans=\(source.scans) slices=\(source.slices) packets=\(channel.packets)") }
        source.losslessKey = key(2)
        source.pixels = try pixels(key(2), noisy: false)
        sender.update(source: source, channel: channel, enabled: true, availableBitrate: 10_000_000)
        for _ in 0..<200 where sender.isEncoding || sender.isFlushing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(source.scans, 2)
        XCTAssertGreaterThan(channel.packets, 0)
        XCTAssertFalse(sender.isFlushing)
    }
}
