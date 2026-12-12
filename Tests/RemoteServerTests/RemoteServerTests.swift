import XCTest
import ApplicationServices
import Foundation
import Darwin
import Security
@testable import RemoteCore
@testable import RemoteRTC
import WebRTC
import CoreVideo
@testable import RemoteServer

final class RemoteServerTests: XCTestCase {
    func testRestoredLockScreenGetsOnlyABoundedLocalDisplayGracePeriod() {
        let locked = DesktopSessionSnapshot(available: true, onConsole: true, loginDone: true, locked: true)
        XCTAssertEqual(RemoteHostService.lockScreenDisplayGrace(locked, suspended: false), 15)
        XCTAssertNil(RemoteHostService.lockScreenDisplayGrace(locked, suspended: true))
        let unlocked = DesktopSessionSnapshot(available: true, onConsole: true, loginDone: true, locked: false)
        XCTAssertNil(RemoteHostService.lockScreenDisplayGrace(unlocked, suspended: false))
        let detached = DesktopSessionSnapshot(available: true, onConsole: false, loginDone: true, locked: true)
        XCTAssertNil(RemoteHostService.lockScreenDisplayGrace(detached, suspended: false))
    }

    func testCompanionLockRecoveryRequiresAProtectedSession() {
        XCTAssertFalse(BlackoutLayout.companionLockAllowsRestore(
            .init(available: true, onConsole: true, loginDone: true, locked: false)))
        XCTAssertTrue(BlackoutLayout.companionLockAllowsRestore(
            .init(available: true, onConsole: true, loginDone: true, locked: true)))
        XCTAssertTrue(BlackoutLayout.companionLockAllowsRestore(
            .init(available: true, onConsole: false, loginDone: true, locked: false)))
        XCTAssertFalse(BlackoutLayout.companionLockAllowsRestore(
            .init(available: false, onConsole: false, loginDone: false, locked: true)))
    }

    func testUnlockedRecoveryCanArrangeVisibleOutputsButCannotEnableAnotherOutput() {
        let unlocked = DesktopSessionSnapshot(available: true, onConsole: true, loginDone: true, locked: false)
        XCTAssertFalse(BlackoutLayout.companionRecoveryAllowsRestore(
            unlocked, hasOfflineOutputs: false, visibleLayoutOnly: false))
        XCTAssertTrue(BlackoutLayout.companionRecoveryAllowsRestore(
            unlocked, hasOfflineOutputs: false, visibleLayoutOnly: true))
        XCTAssertFalse(BlackoutLayout.companionRecoveryAllowsRestore(
            unlocked, hasOfflineOutputs: true, visibleLayoutOnly: true))
        let locked = DesktopSessionSnapshot(available: true, onConsole: true, loginDone: true, locked: true)
        XCTAssertTrue(BlackoutLayout.companionRecoveryAllowsRestore(
            locked, hasOfflineOutputs: true, visibleLayoutOnly: false))
    }

    func testWatchdogAndHostCanClaimOnlyOneLockRequestPerRecovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertTrue(BlackoutLayout.claimSystemLockRequest(in: directory))
        XCTAssertFalse(BlackoutLayout.claimSystemLockRequest(in: directory))
    }

    func testCompanionPrivacyRecoveryRequiresVerificationOrSystemLock() throws {
        func layout(lock: Bool, authentication: Bool) throws -> BlackoutLayout {
            let data = Data("""
            {"owner":123,"virtualID":2,"displays":[],"replacements":[1,2],
             "lockBeforeRestore":\(lock),"localAuthentication":\(authentication)}
            """.utf8)
            return try JSONDecoder().decode(BlackoutLayout.self, from: data)
        }
        let privacy = try layout(lock: false, authentication: true)
        XCTAssertTrue(privacy.requiresCompanionLock(showDesktop: false))
        XCTAssertFalse(privacy.requiresCompanionLock(showDesktop: true))
        let systemLock = try layout(lock: true, authentication: false)
        XCTAssertTrue(systemLock.requiresCompanionLock(showDesktop: false))
        XCTAssertTrue(systemLock.requiresCompanionLock(showDesktop: true))
        XCTAssertFalse(try layout(lock: false, authentication: false).requiresCompanionLock(showDesktop: false))
    }

    func testPrivacyPresentationAllowsTopologyChangesUntilTheCurtainIsReady() {
        XCTAssertTrue(PhysicalDisplayWatchdog.authenticationTopologyIsValid(
            presented: false, expectedTopology: false, preparationSeconds: 3))
        XCTAssertFalse(PhysicalDisplayWatchdog.authenticationTopologyIsValid(
            presented: false, expectedTopology: true, preparationSeconds: 8))
        XCTAssertFalse(PhysicalDisplayWatchdog.authenticationTopologyIsValid(
            presented: true, expectedTopology: false, preparationSeconds: 3))
        XCTAssertTrue(PhysicalDisplayWatchdog.authenticationTopologyIsValid(
            presented: true, expectedTopology: true, preparationSeconds: 60))
    }

    func testBlackoutRestoresOnlyWhenActiveForPhysicalInput() {
        let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: 0, keyDown: true)!
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        XCTAssertFalse(PhysicalDisplayWatchdog.isRestoreInput(event, isActive: false))
        XCTAssertTrue(PhysicalDisplayWatchdog.isRestoreInput(event, isActive: true))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 123)
        XCTAssertFalse(PhysicalDisplayWatchdog.isRestoreInput(event, isActive: true))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        event.setIntegerValueField(.eventSourceUserData, value: 0x41575045545243)
        XCTAssertFalse(PhysicalDisplayWatchdog.isRestoreInput(event, isActive: true))
        let mouse = CGEvent(mouseEventSource: CGEventSource(stateID: .privateState), mouseType: .mouseMoved,
                            mouseCursorPosition: .zero, mouseButton: .left)!
        mouse.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        XCTAssertFalse(PhysicalDisplayWatchdog.isRestoreInput(mouse, isActive: false))
        XCTAssertTrue(PhysicalDisplayWatchdog.isRestoreInput(mouse, isActive: true))
    }

    func testOnlyHotCornerBlackoutToleratesPointerMotionInsideItsOrigin() {
        let region = CGRect(x: -24, y: 0, width: 24, height: 24)
        let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                            mouseCursorPosition: CGPoint(x: -1, y: 1), mouseButton: .left)!
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        XCTAssertTrue(PhysicalDisplayWatchdog.isRestoreInput(event, isActive: true))
        XCTAssertFalse(PhysicalDisplayWatchdog.isRestoreInput(event, isActive: true, hotCorner: region))
        event.type = .leftMouseDown
        XCTAssertTrue(PhysicalDisplayWatchdog.isRestoreInput(event, isActive: true, hotCorner: region))
        event.type = .mouseMoved
        event.location = CGPoint(x: -1, y: 24)
        XCTAssertTrue(PhysicalDisplayWatchdog.isRestoreInput(event, isActive: true, hotCorner: region))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 123)
        XCTAssertFalse(PhysicalDisplayWatchdog.isRestoreInput(event, isActive: true, hotCorner: region))
    }

    func testCompanionReplacementModesPreservePhysicalBackingWithoutExpandingRemoteLimits() throws {
        let retina = PhysicalDisplaySnapshot.replacementMode(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160)
        XCTAssertEqual(retina, .init(width: 3840, height: 2160, hiDPI: true))
        let fiveK = PhysicalDisplaySnapshot.replacementMode(width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880)
        XCTAssertEqual(fiveK, .init(width: 5120, height: 2880, hiDPI: true))
        let portrait = PhysicalDisplaySnapshot.replacementMode(width: 960, height: 1600, pixelWidth: 1920, pixelHeight: 3200)
        XCTAssertEqual(portrait, .init(width: 1920, height: 3200, hiDPI: true))
        let ultraWide = PhysicalDisplaySnapshot.replacementMode(width: 5120, height: 1440, pixelWidth: 5120, pixelHeight: 1440)
        XCTAssertEqual(ultraWide, .init(width: 5120, height: 1440, hiDPI: false))
        let odd = PhysicalDisplaySnapshot.replacementMode(width: 1440, height: 901, pixelWidth: 1440, pixelHeight: 901)
        XCTAssertEqual(odd, .init(width: 2880, height: 1802, hiDPI: true))
        let largeOdd = PhysicalDisplaySnapshot.replacementMode(width: 2056, height: 1329, pixelWidth: 4112, pixelHeight: 2658)
        XCTAssertEqual(largeOdd, .init(width: 4112, height: 2658, hiDPI: true))
        XCTAssertEqual(largeOdd.logicalHeight, 1329)
        for mode in [retina, portrait, odd] { try mode.validate() }
        for exactPhysical in [fiveK, ultraWide, largeOdd] { XCTAssertThrowsError(try exactPhysical.validate()) }
    }

    func testCompanionWindowPositionsFollowTheirOriginalDisplay() {
        let left = CGRect(x: -2560, y: -120, width: 2560, height: 1440)
        let main = CGRect(x: 0, y: 0, width: 2056, height: 1329)
        let window = CGRect(x: -740, y: 300, width: 900, height: 670)
        XCTAssertEqual(CompanionWindowLayout.screen(for: window, in: [4: left, 3: main]), 4)
        XCTAssertEqual(CompanionWindowLayout.translatedFrame(window, from: left, to: left), window)
        let replacement = CGRect(x: 2056, y: 100, width: 2560, height: 1440)
        XCTAssertEqual(CompanionWindowLayout.translatedFrame(window, from: left, to: replacement),
                       CGRect(x: 3876, y: 520, width: 900, height: 670))
    }

    func testCompanionInventoryRetainsEveryDesktopWindowOfOneOwner() throws {
        let screens: [UInt32: CGRect] = [1: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                         2: CGRect(x: -1000, y: 0, width: 1000, height: 800),
                                         3: CGRect(x: 0, y: -800, width: 1000, height: 800)]
        let common = CGRect(x: 10, y: 30, width: 600, height: 400)
        let owner: pid_t = getpid() + 1
        // Every AX handle could be missing at countdown time. Half the rows
        // share identical coordinates, including windows from inactive Spaces.
        let input: [[String: Any]] = (1...25).map { n in
            [kCGWindowNumber as String: UInt32(n), kCGWindowOwnerPID as String: owner,
             kCGWindowBounds as String: common.dictionaryRepresentation,
             kCGWindowLayer as String: 0, kCGWindowIsOnscreen as String: n == 1]
        }
        let (saved, visible) = CompanionWindowLayout.inventory(input, screens: screens, regular: [owner],
                                                               presentations: [24: .fullscreen]) { n in
            (n != 25, 1 + (n - 1) / 8)
        }
        XCTAssertEqual(visible, 1)
        XCTAssertEqual(Set(saved.map(\.number)), Set(UInt32(1)...24))
        XCTAssertEqual(saved.last?.presentation, .fullscreen)
        for window in saved {
            let display = 1 + (window.number - 1) / 8
            XCTAssertEqual(window.displayID, display)
            let original = try XCTUnwrap(screens[display])
            XCTAssertEqual(window.frame, common.offsetBy(dx: original.minX, dy: original.minY))
            let virtual = original.offsetBy(dx: 3000, dy: 120)
            XCTAssertEqual(CompanionWindowLayout.translatedFrame(window.frame, from: original, to: virtual),
                           common.offsetBy(dx: virtual.minX, dy: virtual.minY))
        }
    }

    func testCompanionWindowMatchingUsesTheVisibleWindowNumberBeforeItsFrame() {
        let leftWindow = CGRect(x: -1500, y: 100, width: 900, height: 640)
        let mainWindow = CGRect(x: 100, y: 120, width: 900, height: 640)
        let visible: [UInt32: CGRect] = [21: leftWindow, 22: mainWindow]
        XCTAssertEqual(CompanionWindowLayout.matchingVisibleFrame(number: 21, frame: mainWindow, visibleFrames: visible),
                       leftWindow)
        XCTAssertNil(CompanionWindowLayout.matchingVisibleFrame(number: 23, frame: mainWindow, visibleFrames: visible))
        XCTAssertEqual(CompanionWindowLayout.matchingVisibleFrame(number: nil, frame: mainWindow, visibleFrames: visible),
                       mainWindow)
        XCTAssertNil(CompanionWindowLayout.matchingVisibleFrame(number: nil, frame: mainWindow,
                                                               visibleFrames: [22: mainWindow, 23: mainWindow]))
    }

    func testCompanionWindowRefreshUpdatesMovedWindowsAndKeepsEarlyWindows() async {
        let left = CGRect(x: -1500, y: 0, width: 1500, height: 1000)
        let main = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let screens: [UInt32: CGRect] = [3: main, 4: left]
        let element = AXUIElementCreateApplication(getpid())
        let first = CompanionWindowLayout(screens: screens, windows: [
            .init(element: element, number: 21, displayID: 4, frame: left),
            .init(element: element, number: 22, displayID: 3, frame: main),
        ], visibleWindows: [
            .init(number: 24, owner: getpid(), displayID: 4, frame: left),
        ], visibleCount: 3, captureTimedOut: false, initialWindowCount: 3)
        let latest = CompanionWindowLayout(screens: screens, windows: [
            .init(element: element, number: 21, displayID: 3, frame: main),
            .init(element: element, number: 23, displayID: 4, frame: left),
        ], visibleWindows: [
            .init(number: 21, owner: getpid(), displayID: 3, frame: main),
            .init(number: 22, owner: getpid(), displayID: 4, frame: left),
            .init(number: 25, owner: getpid(), displayID: 3, frame: main),
        ], visibleCount: 4, captureTimedOut: false, initialWindowCount: 4)
        let result = await first.refreshed(with: latest)
        XCTAssertEqual(result.windows.map(\.number), [21, 23, 22])
        XCTAssertEqual(result.windows.map(\.displayID), [3, 4, 4])
        XCTAssertEqual(result.windows.map(\.frame), [main, left, left])
        XCTAssertEqual(result.pendingVisibleWindows().map(\.number), [25, 24])
    }

    func testCompanionWindowFitsOnlyTheAxisThatShrank() {
        let original = CGRect(x: -5120, y: 0, width: 5120, height: 1440)
        let replacement = CGRect(x: -3840, y: 0, width: 3840, height: 1440)
        let window = CGRect(x: -1000, y: 150, width: 1000, height: 1000)
        XCTAssertEqual(CompanionWindowLayout.translatedFrame(window, from: original, to: replacement), window)
        let larger = CGRect(x: -5120, y: 0, width: 5000, height: 1440)
        XCTAssertEqual(CompanionWindowLayout.translatedFrame(larger, from: original, to: replacement), replacement)
    }

    func testPrivacyDisplayModesPreserveLogicalSizeWithinTheHiDPIBudget() throws {
        let cases = [
            (1920, 1080, 3840, 2160),
            (2056, 1329, 3582, 2314),
            (2560, 1440, 3840, 2160),
            (1080, 1920, 2160, 3840),
            (5120, 1440, 3840, 1080),
            (640, 480, 1280, 960)
        ]
        for (width, height, backingWidth, backingHeight) in cases {
            let mode = PhysicalDisplaySnapshot.privacyMode(width: width, height: height)
            XCTAssertEqual(mode, .init(width: backingWidth, height: backingHeight, hiDPI: true))
            try mode.validate()
        }
    }

    func testBlackoutRecoveryReadsSharedAndPerDisplayPrivacySources() throws {
        let source = """
        {"id":9,"vendor":1,"model":2,"serial":3,"x":0,"y":0,"width":1920,"height":1080,
         "pixelWidth":1920,"pixelHeight":1080,"modeID":4,"mirror":0}
        """
        let prefix = """
        {"owner":123,"virtualID":3,"displays":[],"replacements":[1,3,2,4],"localAuthentication":true,
        """
        let shared = Data((prefix + "\"authenticationDisplay\":" + source + "}").utf8)
        let perDisplay = Data((prefix + "\"authenticationDisplays\":[1," + source + ",2," +
            source.replacingOccurrences(of: "\"id\":9", with: "\"id\":10") + "]}").utf8)
        XCTAssertEqual(try JSONDecoder().decode(BlackoutLayout.self, from: shared).authenticationMirrors, [1: 9, 2: 9])
        XCTAssertEqual(try JSONDecoder().decode(BlackoutLayout.self, from: perDisplay).authenticationMirrors, [1: 9, 2: 10])
    }

    func testBlackoutRecoveryReadsRecordsFromBeforeCompanionBlackout() throws {
        let data = Data("""
        {"owner":123,"virtualID":2,"displays":[
          {"id":1,"vendor":1,"model":2,"serial":3,"x":0,"y":0,"width":1920,"height":1080,
           "pixelWidth":1920,"pixelHeight":1080,"modeID":4,"mirror":0}
        ]}
        """.utf8)
        let layout = try JSONDecoder().decode(BlackoutLayout.self, from: data)
        XCTAssertEqual(layout.virtualID, 2)
        XCTAssertNil(layout.replacements)
        XCTAssertNil(layout.localAuthentication)
        XCTAssertNil(layout.displays.first?.rotation)
    }

    @MainActor
    func testAppOwnedRuntimeStopsListenerPreservesSettingsAndRevokesSessions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vela-lifecycle-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = RemoteFiles(directory: directory)
        var config = RemoteConfiguration()
        config.enabled = true; config.port = Int.random(in: 42000...58000)
        config.password = try PasswordVerifier(password: "fixture-lifecycle-password", iterations: 100_000)
        try files.save(config)
        let saved = try Data(contentsOf: files.configurationURL)
        let runtime = RemoteHostRuntime(files: files, addressProvider: { [] })
        func waitUntilListening(_ runtime: RemoteHostRuntime) async throws {
            for _ in 0..<200 {
                if runtime.service.status.state == "listening" { return }
                if runtime.service.status.state == "error" { throw RemoteError.message(runtime.service.status.message) }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw RemoteError.message("Runtime did not start")
        }
        try runtime.start()
        do { try await waitUntilListening(runtime) }
        catch { await runtime.stop(); throw error }
        let session = URLSession(configuration: .ephemeral,
            delegate: TestCertificateTrust(expected: try Data(contentsOf: files.certificateURL)), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        func request(_ path: String, password: String? = nil, token: String? = nil) async throws -> (Int, Data) {
            var request = URLRequest(url: URL(string: "https://127.0.0.1:\(config.port)/api/\(path)")!)
            request.timeoutInterval = 3
            if let password {
                request.httpMethod = "POST"; request.httpBody = try JSONEncoder().encode(["password": password])
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            let (data, response) = try await session.data(for: request)
            return ((response as! HTTPURLResponse).statusCode, data)
        }
        var replacement: RemoteHostRuntime?
        do {
            XCTAssertEqual(runtime.service.status.pid, getpid(), "The service must run inside the owning app process")
            for route in ["i18n.js", "lossless.js", "frame-identity-worker.js", "locales/zh-Hans.json"] {
                let url = URL(string: "https://127.0.0.1:\(config.port)/\(route)")!
                let (data, response) = try await session.data(from: url)
                XCTAssertEqual((response as! HTTPURLResponse).statusCode, 200)
                if route.hasSuffix(".json") {
                    let catalog = try JSONDecoder().decode([String: String].self, from: data)
                    XCTAssertGreaterThan(catalog.count, 700)
                    XCTAssertNotNil(catalog["Connect"])
                } else {
                    let expected = route == "i18n.js" ? "VelaI18n" : route == "lossless.js" ? "LosslessReceiver" : "velaFrameIdentity"
                    XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(expected))
                }
            }
            let duplicate = RemoteHostRuntime(files: files, addressProvider: { [] })
            XCTAssertThrowsError(try duplicate.start())
            await duplicate.stop()
            XCTAssertEqual(files.status()?.state, "listening", "An unsuccessful second instance must not overwrite live status")
            let login = try await request("login", password: "fixture-lifecycle-password")
            XCTAssertEqual(login.0, 200)
            let token = try XCTUnwrap(JSONDecoder().decode([String: String].self, from: login.1)["token"])
            let capability = try await request("stream-capabilities", token: token)
            XCTAssertEqual(capability.0, 200)
            let codec = try JSONDecoder().decode([String: Bool].self, from: capability.1)
            XCTAssertEqual(codec["available"], codec["hardwareRoundTrip"] == true && codec["rtcEncoder"] == true && codec["rtcDecoder"] == true && codec["adapterRoundTrip"] == true)
            let feedback = await runtime.service.handle(RemoteRequest(method: "POST", path: "/api/stream-feedback",
                host: "localhost:\(config.port)", origin: "https://localhost:\(config.port)", authorization: "Bearer \(token)", contentType: "application/json",
                body: Data("{\"mediaID\":\"stale\",\"feedback\":{\"preference\":\"text\"}}".utf8), address: "127.0.0.1"))
            XCTAssertEqual(feedback.status, 409, "An authenticated session without matching active media cannot change streaming policy")
            let previewBody = Data("{\"mediaID\":\"stale\",\"displayID\":1}".utf8)
            let unauthenticatedPreview = await runtime.service.handle(RemoteRequest(method: "POST", path: "/api/display-preview",
                host: "localhost:\(config.port)", origin: "https://localhost:\(config.port)", authorization: nil,
                contentType: "application/json", body: previewBody, address: "127.0.0.1"))
            XCTAssertEqual(unauthenticatedPreview.status, 401)
            let stalePreview = await runtime.service.handle(RemoteRequest(method: "POST", path: "/api/display-preview",
                host: "localhost:\(config.port)", origin: "https://localhost:\(config.port)", authorization: "Bearer \(token)",
                contentType: "application/json", body: previewBody, address: "127.0.0.1"))
            XCTAssertEqual(stalePreview.status, 409, "Display previews require the current controller and media session")
            await runtime.stop()
            await runtime.stop() // App termination callbacks may repeat.
            XCTAssertEqual(files.status()?.state, "stopped")
            XCTAssertEqual(try Data(contentsOf: files.configurationURL), saved)
            do { _ = try await request("authentication"); XCTFail("Listener survived app shutdown") } catch {}
            try await Task.sleep(for: .milliseconds(1100))
            XCTAssertEqual(files.status()?.state, "stopped", "Polling must not reopen the server after stop")
            let next = RemoteHostRuntime(files: files, addressProvider: { [] }); replacement = next
            try next.start(); try await waitUntilListening(next)
            let oldSession = try await request("poll", token: token)
            XCTAssertEqual(oldSession.0, 401)
            let newLogin = try await request("login", password: "fixture-lifecycle-password")
            XCTAssertEqual(newLogin.0, 200)
            await next.stop()
            // Terminating while startup has just been scheduled must not leak a listener or lock.
            let interrupted = RemoteHostRuntime(files: files, addressProvider: { [] }); replacement = interrupted
            try interrupted.start()
            await interrupted.stop()
            XCTAssertEqual(files.status()?.state, "stopped")
            let last = RemoteHostRuntime(files: files, addressProvider: { [] }); replacement = last
            try last.start(); try await waitUntilListening(last)
            await last.stop()
            XCTAssertEqual(try files.load(), config)
        } catch {
            await runtime.stop(); await replacement?.stop(); throw error
        }
    }

    func testWildcardBindingAcceptsRealTLSAndClosesListener() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vela-wildcard-\(UUID())")
        let files = RemoteFiles(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try RemoteCertificate.prepare(files: files, addresses: [])
        let server = RemoteHTTPS()
        let port = Int.random(in: 42000...58000)
        let session = URLSession(configuration: .ephemeral,
            delegate: TestCertificateTrust(expected: try Data(contentsOf: files.certificateURL)), delegateQueue: nil)
        do {
            try await server.start(addresses: [], port: port, files: files, bindAllInterfaces: true) { _ in .json(["ok": true]) }
            XCTAssertEqual(Set(server.listeningAddresses), Set(["0.0.0.0", "::"]))
            let url = URL(string: "https://127.0.0.1:\(port)/")!
            let (_, response) = try await session.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let ipv6URL = URL(string: "https://[::1]:\(port)/")!
            let (_, ipv6Response) = try await session.data(from: ipv6URL)
            XCTAssertEqual((ipv6Response as? HTTPURLResponse)?.statusCode, 200)
            await server.stop()
            XCTAssertTrue(server.listeningAddresses.isEmpty)
            session.invalidateAndCancel()
        } catch { await server.stop(); session.invalidateAndCancel(); throw error }
    }

    func testRemoteHTTPSNegotiatesHTTP2AndFallsBackToHTTP11KeepAlive() async throws {
        final class ProtocolRecordingTrust: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
            let expected: Data
            let lock = NSLock()
            var protocols: [String] = []
            init(expected: Data) { self.expected = expected }
            func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
                guard let trust = challenge.protectionSpace.serverTrust,
                      let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                      let leaf = chain.first else { completionHandler(.cancelAuthenticationChallenge, nil); return }
                let der = SecCertificateCopyData(leaf) as Data
                let pem = "-----BEGIN CERTIFICATE-----\n" + der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) + "\n-----END CERTIFICATE-----\n"
                if Data(pem.utf8) == expected { completionHandler(.useCredential, URLCredential(trust: trust)) }
                else { completionHandler(.cancelAuthenticationChallenge, nil) }
            }
            func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
                if let proto = metrics.transactionMetrics.last?.networkProtocolName {
                    lock.lock(); protocols.append(proto); lock.unlock()
                }
            }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vela-https-h2-\(UUID())")
        let files = RemoteFiles(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try RemoteCertificate.prepare(files: files, addresses: [])
        let server = RemoteHTTPS()
        let port = Int.random(in: 42000...58000)
        let delegate = ProtocolRecordingTrust(expected: try Data(contentsOf: files.certificateURL))
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        do {
            try await server.start(addresses: [], port: port, files: files) { request in
                request.path == "/err" ? .error("Bad", status: 400) : .json(["path": request.path])
            }
            // 1. Verify HTTP/2 (h2) negotiation and concurrent stream multiplexing.
            try await withThrowingTaskGroup(of: (Int, String?).self) { group in
                for i in 0..<8 {
                    let url = URL(string: "https://127.0.0.1:\(port)/h2-\(i)")!
                    group.addTask {
                        let (_, response) = try await session.data(from: url)
                        let http = try XCTUnwrap(response as? HTTPURLResponse)
                        return (http.statusCode, http.value(forHTTPHeaderField: "Connection"))
                    }
                }
                for try await (status, connectionHeader) in group {
                    XCTAssertEqual(status, 200)
                    XCTAssertNil(connectionHeader)
                }
            }
            let (_, errResponse) = try await session.data(from: URL(string: "https://127.0.0.1:\(port)/err")!)
            XCTAssertEqual((errResponse as? HTTPURLResponse)?.statusCode, 400)
            // Stream errors must not tear down the HTTP/2 connection.
            let (_, afterErr) = try await session.data(from: URL(string: "https://127.0.0.1:\(port)/after-err")!)
            XCTAssertEqual((afterErr as? HTTPURLResponse)?.statusCode, 200)
            let negotiated = delegate.lock.withLock { delegate.protocols }
            XCTAssertTrue(negotiated.contains("h2"), "Expected h2 negotiation, got \(negotiated)")

            // 2. Verify HTTP/1.1 fallback with Keep-Alive and Connection: close on 400.
            let curl = Process()
            curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            curl.arguments = [
                "--http1.1", "--silent", "--show-error", "--include",
                "--cacert", files.certificateURL.path,
                "https://127.0.0.1:\(port)/h1-a",
                "https://127.0.0.1:\(port)/err"
            ]
            let pipe = Pipe()
            curl.standardOutput = pipe
            try curl.run()
            curl.waitUntilExit()
            XCTAssertEqual(curl.terminationStatus, 0)
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).lowercased()
            XCTAssertTrue(output.contains("http/1.1 200 ok"))
            XCTAssertTrue(output.contains("connection: keep-alive"))
            XCTAssertTrue(output.contains("http/1.1 400 bad request"))
            XCTAssertTrue(output.contains("connection: close"))

            await server.stop()
            session.invalidateAndCancel()
        } catch { await server.stop(); session.invalidateAndCancel(); throw error }
    }

    @MainActor
    func testIPv6HostAndOriginValidation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vela-ipv6-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = RemoteFiles(directory: directory)
        var config = RemoteConfiguration()
        config.password = try PasswordVerifier(password: "ipv6-fixture-password")
        config.enabled = true; config.port = Int.random(in: 42000...58000)
        try files.save(config)
        let host = RemoteHostService(files: files, addressProvider: { [] })
        await host.tick()
        let authority = "[::1]:\(config.port)"
        for (requestHost, origin, expected) in [
            (authority, "https://\(authority)", 200),
            ("[0:0:0:0:0:0:0:1]:\(config.port)", "https://[0:0:0:0:0:0:0:1]:\(config.port)", 200),
            (authority, "https://[::2]:\(config.port)", 403),
            ("[::2]:\(config.port)", "https://[::2]:\(config.port)", 403)
        ] {
            let response = await host.handle(RemoteRequest(method: "GET", path: "/api/authentication",
                host: requestHost, origin: origin, authorization: nil, contentType: nil, body: Data(), address: "::1"))
            XCTAssertEqual(response.status, expected)
        }
        await host.shutdown()
    }

    func testIPv6CertificateRenewalPreservesPrivateKey() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vela-ipv6-cert-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = RemoteFiles(directory: directory)
        _ = try RemoteCertificate.prepare(files: files, addresses: ["192.168.1.2"])
        let key = try Data(contentsOf: files.keyURL)
        let fingerprint = try RemoteCertificate.prepare(files: files, addresses: ["192.168.1.2", "fd00::2"])
        XCTAssertEqual(try Data(contentsOf: files.keyURL), key)
        XCTAssertEqual(try RemoteCertificate.prepare(files: files, addresses: ["192.168.1.2", "fd00:0:0:0:0:0:0:2"]), fingerprint)
        let configuration = try String(contentsOf: directory.appendingPathComponent("certificate.cnf"), encoding: .utf8)
        XCTAssertTrue(configuration.contains("IP:fd00::2"))
        XCTAssertTrue(configuration.contains("IP:::1"))
    }

    func testTemporaryIPv6RotationPreservesCertificateAndRememberedDevice() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vela-ipv6-privacy-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = RemoteFiles(directory: directory)
        let stable: [LocalNetwork.InterfaceAddress] = [
            .init(interface: "en0", address: "192.168.1.2"),
            .init(interface: "en0", address: "fd00::2", ipv6Flags: IN6_IFF_AUTOCONF)
        ]
        var configuration = RemoteConfiguration()
        configuration.password = try PasswordVerifier(password: "privacy-fixture-password", iterations: 100_000)
        let registry = RememberedBrowsers(files: files)
        let originalFingerprint = try RemoteCertificate.prepare(files: files, addresses: LocalNetwork.addresses(from: stable))
        let originalCertificate = try Data(contentsOf: files.certificateURL)
        let binding = try RememberedBrowsers.binding(configuration: configuration, fingerprint: originalFingerprint)
        let credential = try registry.issue(binding: binding, replacing: nil)
        for temporary in ["fd00::10", "fd00::11"] {
            let observed = stable + [.init(interface: "en0", address: temporary, ipv6Flags: IN6_IFF_TEMPORARY)]
            let selected = LocalNetwork.addresses(from: observed)
            XCTAssertEqual(selected, ["192.168.1.2", "fd00::2"])
            let fingerprint = try RemoteCertificate.prepare(files: files, addresses: selected)
            XCTAssertEqual(fingerprint, originalFingerprint)
            XCTAssertEqual(try Data(contentsOf: files.certificateURL), originalCertificate)
            let updatedBinding = try RememberedBrowsers.binding(configuration: configuration, fingerprint: fingerprint)
            XCTAssertTrue(try registry.validate(credential, binding: updatedBinding))
        }
    }

    func testUnreadyIPv6DoesNotPreventIPv4TLSListener() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vela-ipv6-unready-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = RemoteFiles(directory: directory)
        let selected = LocalNetwork.addresses(from: [
            .init(interface: "en0", address: "fd00::10", ipv6Flags: IN6_IFF_TENTATIVE),
            .init(interface: "en0", address: "fd00::11", ipv6Flags: IN6_IFF_DUPLICATED),
            .init(interface: "en0", address: "fd00::12", ipv6Flags: IN6_IFF_DETACHED)
        ])
        _ = try RemoteCertificate.prepare(files: files, addresses: selected)
        let session = URLSession(configuration: .ephemeral,
            delegate: TestCertificateTrust(expected: try Data(contentsOf: files.certificateURL)), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let server = RemoteHTTPS()
        let port = Int.random(in: 42000...58000)
        do {
            try await server.start(addresses: selected, port: port, files: files) { _ in .json(["ok": true]) }
            let (_, response) = try await session.data(from: URL(string: "https://127.0.0.1:\(port)/")!)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            await server.stop()
        } catch { await server.stop(); throw error }
    }

    func testErrorResponseIsJSON() throws {
        let response = RemoteResponse.error("Incorrect password", status: 401)
        XCTAssertEqual(response.status, 401)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: response.body)["error"], "Incorrect password")
    }

    @MainActor
    func testRealTLSLoginOriginChecksPasswordChangeAndShutdown() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vela-https-test-\(UUID())")
        let files = RemoteFiles(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        var configuration = RemoteConfiguration()
        configuration.port = Int.random(in: 42000...58000)
        configuration.password = try PasswordVerifier(password: "integration-test-password", iterations: 100_000)
        configuration.enabled = true
        try files.save(configuration)
        let host = RemoteHostService(files: files, addressProvider: { [] })
        await host.tick()
        XCTAssertEqual(host.status.state, "listening", host.status.message)
        guard host.status.state == "listening" else { await host.shutdown(); return }
        let delegate = TestCertificateTrust(expected: try Data(contentsOf: files.certificateURL))
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        let base = URL(string: "https://127.0.0.1:\(configuration.port)")!
        func call(_ path: String, body: [String: String]? = nil, token: String? = nil, origin: String? = nil) async throws -> (Int, Data) {
            var request = URLRequest(url: base.appendingPathComponent(path))
            request.timeoutInterval = 5
            if let body {
                request.httpMethod = "POST"; request.httpBody = try JSONEncoder().encode(body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
            let (data, response) = try await session.data(for: request)
            return ((response as! HTTPURLResponse).statusCode, data)
        }
        do {
            let anonymous = try await call("api/poll")
            XCTAssertEqual(anonymous.0, 401)
            let crossOrigin = try await call("api/login", body: ["password": "integration-test-password"], origin: "https://evil.invalid")
            XCTAssertEqual(crossOrigin.0, 403)
            let wrong = try await call("api/login", body: ["password": "wrong"])
            XCTAssertEqual(wrong.0, 401)
            let throttled = try await call("api/login", body: ["password": "integration-test-password"])
            XCTAssertEqual(throttled.0, 429)
            try await Task.sleep(for: .milliseconds(1100))
            let valid = try await call("api/login", body: ["password": "integration-test-password"])
            XCTAssertEqual(valid.0, 200)
            let token = try XCTUnwrap(try JSONDecoder().decode([String: String].self, from: valid.1)["token"])
            let authenticated = try await call("api/poll", token: token)
            XCTAssertEqual(authenticated.0, 200)
            let page = try await call("")
            XCTAssertEqual(page.0, 200)
            XCTAssertTrue(String(decoding: page.1, as: UTF8.self).contains("Vela"))
            configuration.password = try PasswordVerifier(password: "updated-test-password", iterations: 100_000)
            configuration.generation = UUID().uuidString
            try files.save(configuration)
            await host.tick()
            let revoked = try await call("api/poll", token: token)
            XCTAssertEqual(revoked.0, 401)
            configuration.enabled = false; configuration.generation = UUID().uuidString
            try files.save(configuration); await host.tick()
            XCTAssertEqual(host.status.state, "stopped")
            do { _ = try await call("api/poll"); XCTFail("disabled host still accepts connections") }
            catch { /* The TCP listener must be gone, not only returning an error. */ }
            await host.shutdown(); session.invalidateAndCancel()
        } catch { await host.shutdown(); session.invalidateAndCancel(); throw error }
    }

    @MainActor
    func testSystemAuthenticationSwitchRevocationPolicyAndRestartOverTLS() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vela-auth-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = RemoteFiles(directory: directory)
        let backend = MockAccountDirectory()
        var config = RemoteConfiguration()
        config.port = Int.random(in: 42000...58000)
        config.password = try PasswordVerifier(password: "fixture-custom-password", iterations: 100_000)
        config.enabled = true
        try files.save(config)
        var host = RemoteHostService(files: files, addressProvider: { [] }, authenticator: RemoteAuthenticator(directory: backend))
        await host.tick()
        guard host.status.state == "listening" else { XCTFail(host.status.message); await host.shutdown(); return }
        let session = URLSession(configuration: .ephemeral, delegate: TestCertificateTrust(expected: try Data(contentsOf: files.certificateURL)), delegateQueue: nil)
        func call(_ path: String, body: [String: String]? = nil, token: String? = nil) async throws -> RemoteResponse {
            var request = URLRequest(url: URL(string: "https://127.0.0.1:\(config.port)/api/\(path)")!)
            request.timeoutInterval = 5
            if let body { request.httpMethod = "POST"; request.httpBody = try JSONEncoder().encode(body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            let (data, response) = try await session.data(for: request)
            return RemoteResponse(status: (response as! HTTPURLResponse).statusCode, body: data)
        }
        func token(_ response: RemoteResponse) throws -> String {
            XCTAssertEqual(response.status, 200)
            return try XCTUnwrap(JSONDecoder().decode([String: String].self, from: response.body)["token"])
        }
        do {
            let customToken = try token(await call("login", body: ["password": "fixture-custom-password"]))
            try config.selectAuthentication(.macOSAccount, account: backend.identity)
            try files.save(config); await host.tick()
            XCTAssertEqual(host.status.state, "listening")
            let revoked = try await call("poll", token: customToken); XCTAssertEqual(revoked.status, 401)
            let metadata = try await call("authentication")
            let info = try JSONDecoder().decode([String: String].self, from: metadata.body)
            XCTAssertEqual(info["mode"], "macOSAccount"); XCTAssertEqual(info["account"], backend.identity.shortName)
            let stale = try await call("login", body: ["password": "fixture-custom-password", "mode": "customPassword"])
            XCTAssertEqual(stale.status, 409)
            let wrong = try await call("login", body: ["password": "wrong"]); XCTAssertEqual(wrong.status, 401)
            let calls = backend.calls
            let request = RemoteRequest(method: "POST", path: "/api/login", host: "127.0.0.1:\(config.port)", origin: nil,
                authorization: nil, contentType: "application/json", body: try JSONEncoder().encode(["password":"fixture-system-password"]), address: "another-ip")
            let throttled = await host.handle(request); XCTAssertEqual(throttled.status, 429); XCTAssertEqual(backend.calls, calls)
            try await Task.sleep(for: .milliseconds(1100))
            let systemToken = try token(await call("login", body: ["password": "fixture-system-password", "mode": "macOSAccount", "generation": config.generation]))
            let active = try await call("poll", token: systemToken); XCTAssertEqual(active.status, 200)
            backend.allowed = false
            await host.tick(); XCTAssertEqual(host.status.state, "error")
            XCTAssertFalse(host.status.message.contains("private-directory-detail"))
            do { _ = try await call("poll", token: systemToken); XCTFail("Disabled account must close listener") } catch {}
            backend.allowed = true
            await host.tick()
            let expired = try await call("poll", token: systemToken); XCTAssertEqual(expired.status, 401)
            await host.shutdown()
            host = RemoteHostService(files: files, addressProvider: { [] }, authenticator: RemoteAuthenticator(directory: backend))
            await host.tick()
            XCTAssertEqual(try files.load().authenticationMode, .macOSAccount)
            let restartedToken = try token(await call("login", body: ["password": "fixture-system-password"]))
            // Even a mode edit without generation rotation must revoke old tokens.
            config.authenticationMode = .customPassword; config.systemAccount = nil
            try files.save(config); await host.tick()
            let switched = try await call("poll", token: restartedToken); XCTAssertEqual(switched.status, 401)
            _ = try token(await call("login", body: ["password": "fixture-custom-password"]))
            // Corrupt/unknown modes must stop an already-running listener, never fall back.
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
            json["authenticationMode"] = "unknown"
            try JSONSerialization.data(withJSONObject: json).write(to: files.configurationURL)
            await host.tick(); XCTAssertEqual(host.status.state, "error")
            do { _ = try await call("poll"); XCTFail("Invalid mode must close listener") } catch {}
            await host.shutdown(); session.invalidateAndCancel()
        } catch { await host.shutdown(); session.invalidateAndCancel(); throw error }
    }

    @MainActor
    func testInFlightSystemLoginCannotSurviveConfigurationSwitch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vela-auth-race-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = RemoteFiles(directory: directory)
        let backend = MockAccountDirectory(); backend.blockVerification = true
        var config = RemoteConfiguration()
        try config.selectAuthentication(.macOSAccount, account: backend.identity)
        config.enabled = true; config.port = Int.random(in: 42000...58000)
        try files.save(config)
        let host = RemoteHostService(files: files, addressProvider: { [] }, authenticator: RemoteAuthenticator(directory: backend))
        await host.tick()
        guard host.status.state == "listening" else { XCTFail(host.status.message); await host.shutdown(); return }
        let request = RemoteRequest(method: "POST", path: "/api/login", host: "127.0.0.1:\(config.port)", origin: nil,
            authorization: nil, contentType: "application/json", body: try JSONEncoder().encode(["password":"fixture-system-password"]), address: "fixture")
        let pending = Task { await host.handle(request) }
        for _ in 0..<100 {
            if backend.calls > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(backend.calls, 1)
        config.enabled = false
        try files.save(config)
        // File changed while verification is in flight, before the periodic tick.
        backend.release.signal()
        let response = await pending.value
        XCTAssertEqual(response.status, 409)
        XCTAssertFalse(String(decoding: response.body, as: UTF8.self).contains("token"))
        await host.tick(); XCTAssertEqual(host.status.state, "stopped")
        // Disable and restore an identical configuration while a second login is in flight.
        // A pre-restart authentication must not mint a token for the new listener.
        config.enabled = true; try files.save(config); await host.tick()
        let second = Task { await host.handle(request) }
        for _ in 0..<100 {
            if backend.calls > 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(backend.calls, 2)
        config.enabled = false; try files.save(config); await host.tick()
        config.enabled = true; try files.save(config); await host.tick()
        backend.release.signal()
        let afterRestart = await second.value
        XCTAssertEqual(afterRestart.status, 409)
        await host.shutdown()
    }

    @MainActor
    func testWebRTC4KVideoAndControlOverRealPeerConnection() async throws {
        let host = try RemotePeer(sendingVideo: true)
        let viewer = try RemotePeer(sendingVideo: false)
        defer { host.close(); viewer.close() }
        let receivedVideo = expectation(description: "decoded H264 frame")
        let receivedControl = expectation(description: "reliable input")
        let sink = FrameSink(expectation: receivedVideo)
        let markerCollector = FrameMarkerCollector()
        host.frameIdentity.observe { _ in }
        viewer.frameIdentity.observe { marker in markerCollector.add(marker.rtpTimestamp) }
        viewer.onVideo = { track in track.add(sink) }
        host.onInput = { data, pointer in
            if !pointer, let input = try? JSONDecoder().decode(RemoteInput.self, from: data), input.type == "release" {
                receivedControl.fulfill()
            }
        }
        let offer = try await viewer.makeOffer()
        let answer = try await host.answer(offer: offer)
        XCTAssertTrue(answer.contains("H264/90000"))
        try await viewer.accept(answer: answer)
        var hostIndex = 0, viewerIndex = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        while ProcessInfo.processInfo.systemUptime < deadline {
            let hostCandidates = host.localCandidates, viewerCandidates = viewer.localCandidates
            for candidate in hostCandidates.dropFirst(hostIndex) { try await viewer.add(candidate) }
            for candidate in viewerCandidates.dropFirst(viewerIndex) { try await host.add(candidate) }
            hostIndex = hostCandidates.count; viewerIndex = viewerCandidates.count
            if host.connectionState == .connected && viewer.connectionState == .connected { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(host.connectionState, .connected)
        XCTAssertEqual(viewer.connectionState, .connected)
        let source = try XCTUnwrap(host.videoSource)
        source.adaptOutputFormat(toWidth: 3840, height: 2160, fps: 30)
        host.configureBitrate(maximum: DesktopQuality.native.bitrate, fps: 30)
        let capturer = RTCVideoCapturer(delegate: source)
        var buffer: CVPixelBuffer?
        // Retina-class resolution catches upstream's level-3.1 black-frame failure.
        let result = CVPixelBufferCreate(kCFAllocatorDefault, 3840, 2160, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        XCTAssertEqual(result, kCVReturnSuccess)
        let pixels = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        if let address = CVPixelBufferGetBaseAddress(pixels) {
            memset(address, 100, CVPixelBufferGetBytesPerRow(pixels) * CVPixelBufferGetHeight(pixels))
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        for index in 0..<60 {
            let timestamp = Int64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
            host.frameIdentity.capture(nanoseconds: timestamp, marker: DesktopFrameMarker(epoch: "fixture", version: 1, width: 3840, height: 2160))
            source.capturer(capturer, didCapture: RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels), rotation: ._0, timeStampNs: timestamp))
            if index == 15 { viewer.sendInput(RemoteInput(type: "release")) }
            try await Task.sleep(for: .milliseconds(33))
        }
        await fulfillment(of: [receivedVideo, receivedControl], timeout: 8)
        XCTAssertGreaterThan(sink.frames, 0)
        let encodedTimestamps = markerCollector.timestamps
        XCTAssertFalse(encodedTimestamps.isEmpty, "Frame identity SEI must survive encrypted RTP transport")
        XCTAssertFalse(encodedTimestamps.isDisjoint(with: sink.rtpTimestamps), "In-band identity must match actual decoded RTP frames")
        XCTAssertEqual(sink.maximumWidth, 3840)
        XCTAssertEqual(sink.maximumHeight, 2160)
        let stats = await host.diagnostics()
        var metrics = DesktopStreamMetrics()
        XCTAssertGreaterThan(metrics.sample(stats).availableBitrate ?? 0, 0, "The selected video transport must expose its bandwidth estimate")
        XCTAssertTrue(stats.contains { $0["encoderImplementation"] == "VideoToolbox" && $0["framesEncoded"] != "0" })

        // Close only the reliable channel. The peer must retain working video
        // while the isolated host releases keys and buttons without a release packet.
        let receiver = DesktopInput(isolatedDisplay: CGRect(x: 0, y: 0, width: 640, height: 480)) { _ in }
        receiver.displayID = 42
        receiver.enabled = true
        var closures = 0
        host.onInput = { data, pointer in receiver.receive(data, pointerChannel: pointer) }
        host.onInputChannelClosed = { closures += 1; receiver.enabled = false }
        var key = RemoteInput(type: "key")
        key.code = "KeyA"; key.action = "down"
        var button = RemoteInput(type: "pointer")
        button.action = "down"; button.displayID = 42; button.x = 0.5; button.y = 0.5
        XCTAssertTrue(viewer.sendInput(key))
        XCTAssertTrue(viewer.sendInput(button))
        let down = ["keysDown": 1, "buttonsDown": 1]
        for _ in 0..<200 where receiver.diagnostics != down { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(receiver.diagnostics, down)
        try XCTUnwrap(viewer.controlChannel).close()
        for _ in 0..<200 where closures == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(host.inputChannelsReady)
        XCTAssertFalse(viewer.sendInput(RemoteInput(type: "release")))
        XCTAssertEqual(receiver.diagnostics, ["keysDown": 0, "buttonsDown": 0])
        let before = sink.frames
        for _ in 0..<60 where sink.frames == before {
            let timestamp = Int64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
            source.capturer(capturer, didCapture: RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels),
                                                               rotation: ._0, timeStampNs: timestamp))
            try await Task.sleep(for: .milliseconds(33))
        }
        XCTAssertGreaterThan(sink.frames, before)
        XCTAssertEqual(host.connectionState, .connected)
        XCTAssertEqual(closures, 1)
    }

    func testCaptureRespectsNegotiatedMacroblockAndRateLimits() {
        let conservative = H264CaptureLimit(level: 31).dimensions(width: 2056, height: 1329, quality: .native)
        let blocks = ((conservative.width + 15) / 16) * ((conservative.height + 15) / 16)
        XCTAssertLessThanOrEqual(blocks, 3600)
        XCTAssertLessThanOrEqual(blocks * conservative.fps, 108000)
        let desktop = H264CaptureLimit(level: 52).dimensions(width: 3840, height: 2160, quality: .native)
        XCTAssertEqual(desktop.width, 3840); XCTAssertEqual(desktop.height, 2160); XCTAssertEqual(desktop.fps, 30)
        let retina = H264CaptureLimit(level: 52).dimensions(width: 4112, height: 2658, quality: .native)
        XCTAssertGreaterThan(retina.width, 3000)
        XCTAssertEqual(retina.height, 2160)
        XCTAssertLessThanOrEqual(((retina.width + 15) / 16) * ((retina.height + 15) / 16), 36864)
    }

    @MainActor
    func testCaptureUsesRetinaBackingPixelsInsteadOfScaledDesktopSize() throws {
        let display = CGMainDisplayID()
        let mode = try XCTUnwrap(CGDisplayCopyDisplayMode(display))
        let size = DesktopCapture.pixelDimensions(displayID: display)
        XCTAssertEqual(size.width, mode.pixelWidth)
        XCTAssertEqual(size.height, mode.pixelHeight)
    }
}

final class TestCertificateTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    let expected: Data
    init(expected: Data) {
        let pem = String(decoding: expected, as: UTF8.self).components(separatedBy: .newlines).filter { !$0.hasPrefix("---") }.joined()
        self.expected = Data(base64Encoded: pem)!
    }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let certificate = chain.first,
              SecCertificateCopyData(certificate) as Data == expected else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        SecTrustSetAnchorCertificates(trust, [certificate] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        guard SecTrustEvaluateWithError(trust, nil) else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
private final class FrameSink: NSObject, RTCVideoRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var width = 0, height = 0
    private var timestamps: Set<UInt32> = []
    var rtpTimestamps: Set<UInt32> { lock.withLock { timestamps } }
    var maximumWidth: Int { lock.lock(); defer { lock.unlock() }; return width }
    var maximumHeight: Int { lock.lock(); defer { lock.unlock() }; return height }
    let expectation: XCTestExpectation
    init(expectation: XCTestExpectation) { self.expectation = expectation }
    var frames: Int { lock.lock(); defer { lock.unlock() }; return count }
    func setSize(_ size: CGSize) {}
    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        lock.lock(); timestamps.insert(UInt32(bitPattern: frame.timeStamp)); count += 1; width = max(width, Int(frame.width)); height = max(height, Int(frame.height)); let first = count == 1; lock.unlock()
        if first { expectation.fulfill() }
    }
}

private final class MockAccountDirectory: RemoteAccountDirectory, @unchecked Sendable {
    let identity = RemoteSystemAccount(uid: 501, generatedUID: UUID(), shortName: "fixture-owner")
    private let lock = NSLock()
    private var permitted = true
    private var count = 0
    var blockVerification = false
    let release = DispatchSemaphore(value: 0)
    var allowed: Bool { get { lock.withLock { permitted } } set { lock.withLock { permitted = newValue } } }
    var calls: Int { lock.withLock { count } }
    func currentAccount() throws -> RemoteSystemAccount { identity }
    func authenticationAllowed(for account: RemoteSystemAccount) throws {
        if !allowed { throw RemoteError.message("private-directory-detail") }
    }
    func verifyPassword(_ password: String, for account: RemoteSystemAccount) throws {
        lock.withLock { count += 1 }
        if blockVerification, release.wait(timeout: .now() + 5) == .timedOut { throw RemoteError.message("fixture timeout") }
        if password != "fixture-system-password" { throw RemoteError.message("private-directory-detail") }
    }
}

private final class FrameMarkerCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var values: Set<UInt32> = []
    var timestamps: Set<UInt32> { lock.withLock { values } }
    func add(_ value: UInt32) { lock.withLock { _ = values.insert(value) } }
}
