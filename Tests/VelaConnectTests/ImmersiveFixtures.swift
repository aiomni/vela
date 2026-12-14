import AppKit
import RemoteCore
@testable import RemoteRTC
@testable import VelaConnect

@MainActor
final class TestPresentation: ImmersivePresenter {
    var healthy = true
    var onKey: ((UInt16, CGEventType, NSEvent.ModifierFlags) -> Bool)?
    var onPointer: ((NSEvent, CGSize) -> Void)?
    var onInterrupt: (() -> Void)?
    var onSwipe: ((RemoteTrackpadSwipe, NSEvent.ModifierFlags) -> Void)?
    var onExit: (() -> Void)?
    var onSettings: (() -> Void)?
    var onResume: (() -> Void)?
    var settingsShown = 0
    var resumeEnabled = true
    func setResumeEnabled(_ enabled: Bool) { resumeEnabled = enabled }
    func showSettings() { settingsShown += 1 }
    func refreshLanguage() {}
    var shelf: ImmersiveShelf?
    func handleShelf(_ event: NSEvent, position: CGPoint) -> Bool {
        shelf?.route(event.type, button: event.buttonNumber, position: position,
                     video: NSRect(x: 0, y: 0, width: 1200, height: 800)) ?? false
    }
    var presentations = 0
    var restorations = 0
    var failStart = false
    func start(computer: String) throws {
        presentations += 1
        if failStart { throw RemoteError.message("Capture unavailable") }
    }
    func stop() { restorations += 1 }
}

/// Keep both ICE endpoints on this Mac, including when a VPN is active.
@MainActor
func immersiveLoopback() async throws -> (host: RemotePeer, viewer: RemotePeer) {
    let host = try RemotePeer(sendingVideo: true, allowHEVC: false, encoderFactory: nil, loopbackOnly: true)
    let viewer = try RemotePeer(sendingVideo: false, allowHEVC: false, encoderFactory: nil, loopbackOnly: true)
    var ready = false
    defer { if !ready { host.close(); viewer.close() } }
    let offer = try await viewer.makeOffer()
    let answer = try await host.answer(offer: offer)
    try await viewer.accept(answer: answer)
    func loopback(_ candidate: RemoteICECandidate) -> Bool {
        let fields = candidate.candidate.split(separator: " ")
        return fields.count > 5 && (fields[4] == "127.0.0.1" || fields[4] == "::1")
    }
    let deadline = ProcessInfo.processInfo.systemUptime + 10
    var fromHost = 0, fromViewer = 0
    while ProcessInfo.processInfo.systemUptime < deadline && !(viewer.inputChannelsReady && host.inputChannelsReady) {
        let hostICE = host.localCandidates.filter(loopback), viewerICE = viewer.localCandidates.filter(loopback)
        for candidate in hostICE.dropFirst(fromHost) { try await viewer.add(candidate) }
        for candidate in viewerICE.dropFirst(fromViewer) { try await host.add(candidate) }
        fromHost = hostICE.count
        fromViewer = viewerICE.count
        try await Task.sleep(for: .milliseconds(20))
    }
    guard viewer.inputChannelsReady && host.inputChannelsReady else {
        throw RemoteError.message("WebRTC input channels failed to open on loopback.")
    }
    ready = true
    return (host, viewer)
}
