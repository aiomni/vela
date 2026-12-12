import Foundation

public struct DesktopLosslessChunk: Codable, Sendable {
    public var type = "tile"
    public let epoch: String
    public let version: Int
    public let width: Int
    public let height: Int
    public let x: Int
    public let y: Int
    public let tileWidth: Int
    public let tileHeight: Int
    public let part: Int
    public let count: Int
    public let data: Data
}

@MainActor
protocol LosslessSource: AnyObject {
    var losslessKey: DesktopLosslessKey? { get }
    func encodeLossless(for key: DesktopLosslessKey) async -> DesktopLosslessResult
}

@MainActor
protocol LosslessChannel: AnyObject {
    var frameIdentity: DesktopFrameIdentity { get }
    var enhancementReady: Bool { get }
    func sendEnhancement(_ data: Data) -> Bool
}

extension DesktopCapture: LosslessSource {}
extension RemotePeer: LosslessChannel {}

/// Enhancement is opt-in and subordinate to interactive video and control.
/// Small messages and a token budget bound competition on the shared SCTP transport.
@MainActor
public final class DesktopLosslessSender {
    private weak var peer: (any LosslessChannel)?
    private var timer: Timer?
    private var task: Task<Void, Never>?
    private var packets: [Data] = []
    private var offset = 0
    private var deadline = 0.0
    private var tokens = 0.0
    private var rate = 0.0
    private var lastRefill = 0.0
    private var requested: DesktopLosslessKey?
    private var generation = UUID()
    public init() {}
    var isFlushing: Bool { timer != nil }
    var isEncoding: Bool { task != nil }

    private func clearPackets() {
        timer?.invalidate()
        timer = nil
        packets.removeAll()
        offset = 0
    }

    private func clearRequest() {
        generation = UUID()
        task?.cancel()
        task = nil
        requested = nil
        clearPackets()
    }

    public func stop() {
        clearRequest()
        peer?.frameIdentity.observe(nil); peer = nil
        tokens = 0; rate = 0
    }

    public func update(capture: DesktopCapture, peer: RemotePeer, enabled: Bool, availableBitrate: Double?) {
        update(source: capture, channel: peer, enabled: enabled, availableBitrate: availableBitrate)
    }

    func update(source: any LosslessSource, channel: any LosslessChannel, enabled: Bool, availableBitrate: Double?) {
        guard enabled, channel.enhancementReady, let bandwidth = availableBitrate, bandwidth.isFinite,
              bandwidth >= 3_000_000 else { stop(); return }
        if peer !== channel {
            stop(); peer = channel
            channel.frameIdentity.observe { _ in } // Enables in-band frame identities; no guessed RTP timestamps.
            lastRefill = ProcessInfo.processInfo.systemUptime
        }
        rate = min(250_000, bandwidth * 0.1 / 8)
        let key = source.losslessKey
        if requested != key { clearRequest() }
        guard let key, requested == nil else { return }
        let generation = self.generation
        requested = key
        task = Task { [weak self, weak channel] in
            let result = await source.encodeLossless(for: key)
            guard let self, self.generation == generation else { return }
            self.task = nil
            guard let channel, self.peer === channel, !Task.isCancelled, source.losslessKey == key,
                  case .encoded(let chunks) = result else { self.requested = nil; return }
            // Keep the completed key even when every tile exceeded the PNG budget.
            guard !chunks.isEmpty else { return }
            let encoder = JSONEncoder()
            do { self.packets = try chunks.map(encoder.encode) }
            catch { self.requested = nil; return }
            self.deadline = ProcessInfo.processInfo.systemUptime + 5
            self.timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.flush() }
            }
            self.flush()
        }
    }

    private func flush() {
        let now = ProcessInfo.processInfo.systemUptime
        tokens = min(max(16384, rate * 0.2), tokens + max(0, now - lastRefill) * rate); lastRefill = now
        guard now < deadline, let peer else { clearPackets(); return }
        while offset < packets.count, Double(packets[offset].count) <= tokens {
            guard peer.sendEnhancement(packets[offset]) else { return }
            tokens -= Double(packets[offset].count); offset += 1
        }
        if offset == packets.count { clearPackets() }
    }
}
