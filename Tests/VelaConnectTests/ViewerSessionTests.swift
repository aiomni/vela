import AppKit
import RemoteCore
@testable import RemoteRTC
@testable import VelaConnect
import XCTest

private final class DelayedViewerResponse: URLProtocol, @unchecked Sendable {
    static let requests = AsyncStream<DelayedViewerResponse>.makeStream()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "viewer.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.requests.continuation.yield(self) }
    override func stopLoading() {}

    func finish(_ status: Int) throws {
        let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
                                                     httpVersion: "HTTP/1.1", headerFields: nil))
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ViewerSessionTests: XCTestCase {
    @MainActor
    func testDelayedResponsesCannotAffectNewLANSessionOrPeer() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DelayedViewerResponse.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let signaling = ViewerSignaling(http: session)
        var requests = DelayedViewerResponse.requests.stream.makeAsyncIterator()
        for status in [401, 200, 503] {
            for replaceSession in [false, true] {
                signaling.baseURL = URL(string: "https://viewer.invalid")
                signaling.token = UUID().uuidString
                let operation = Task { try await signaling.request("poll") }
                let next = await requests.next()
                let request = try XCTUnwrap(next)
                if replaceSession {
                    _ = signaling.endSession()
                    signaling.baseURL = URL(string: "https://replacement.invalid")
                    signaling.token = UUID().uuidString
                } else {
                    signaling.invalidatePeer()
                }
                let generation = signaling.generation
                let saved = signaling.token
                try request.finish(status)
                do {
                    _ = try await operation.value
                    XCTFail("A stale response was used")
                } catch is CancellationError {}
                XCTAssertTrue(signaling.token == saved)
                XCTAssertEqual(signaling.generation, generation)
            }
        }
        signaling.baseURL = URL(string: "https://viewer.invalid")
        let current = Task { try await signaling.request("poll") }
        let next = await requests.next()
        try XCTUnwrap(next).finish(401)
        do {
            _ = try await current.value
            XCTFail("An active 401 must reach the owner")
        } catch let error as ViewerRequestError { XCTAssertEqual(error.status, 401) }
    }

    @MainActor
    func testDelayedAuthenticatedCloudErrorIsIgnoredAfterDisconnect() async throws {
        let endpoint = try CloudEndpoint(url: XCTUnwrap(URL(string: "https://cloud.invalid")), hostID: UUID())
        let key = try RemoteSecurity.randomBytes(count: 32)
        let received = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let signaling = ViewerSignaling(http: .shared) { request in
            var frame = try JSONDecoder().decode(CloudFrame.self, from: XCTUnwrap(request.httpBody))
            let call = try frame.open(CloudCall.self, key: key, reply: false)
            XCTAssertEqual(call.path, "poll")
            XCTAssertNil(call.body)
            XCTAssertEqual(call.pollFeedback?.mediaID, "current")
            XCTAssertEqual(call.pollFeedback?.feedback.preference, .text)
            received.continuation.yield(())
            for await _ in release.stream { break }
            try frame.seal(CloudReply(status: 401, body: Data()), key: key, reply: true)
            return try JSONEncoder().encode(frame)
        }
        signaling.cloudPair = CloudPair(name: "Host", endpoint: endpoint, bearer: UUID().uuidString,
                                        key: key, remembered: UUID().uuidString)
        signaling.cloudEpoch = UUID().uuidString
        signaling.token = UUID().uuidString
        let job = Task {
            try await signaling.request("poll", feedback: .init(mediaID: "current", feedback: .init(preference: .text)))
        }
        for await _ in received.stream { break }
        _ = signaling.endSession()
        let replacement = UUID().uuidString
        signaling.token = replacement
        release.continuation.yield(())
        do {
            _ = try await job.value
            XCTFail("A stale cloud reply was used")
        } catch is CancellationError {}
        XCTAssertTrue(signaling.token == replacement)
    }

    @MainActor
    func testRecoveryOnlyCancelsPendingNetworkRetryAndDisconnectCancelsActiveWork() async throws {
        let retry = ViewerReconnect()
        var attempts = 0
        retry.schedule(.network, delay: .milliseconds(10)) { attempts += 1 }
        retry.recovered()
        XCTAssertFalse(retry.active)
        retry.schedule(.network, delay: .milliseconds(10)) { attempts += 1 }
        retry.schedule(.channel) { XCTFail("Two retries started") }
        retry.recovered()
        XCTAssertEqual(retry.pending, .channel)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(attempts, 1)
        XCTAssertFalse(retry.active)
        let began = AsyncStream<Void>.makeStream()
        let finished = AsyncStream<Bool>.makeStream()
        retry.schedule(.codec, delay: .zero) {
            began.continuation.yield(())
            try? await Task.sleep(for: .seconds(2))
            finished.continuation.yield(Task.isCancelled)
        }
        retry.recovered()
        for await _ in began.stream { break }
        XCTAssertTrue(retry.running && retry.active)
        retry.cancel()
        for await cancelled in finished.stream { XCTAssertTrue(cancelled); break }
        XCTAssertFalse(retry.active)
    }

    @MainActor
    func testChannelDeadlineOnlyFiresForOutstandingConnection() async throws {
        let retry = ViewerReconnect()
        retry.waitForChannels(delay: .zero) { XCTFail("Channels already opened") }
        retry.cancelChannelWait()
        retry.waitForChannels(delay: .zero) { XCTFail("Session was disconnected") }
        retry.cancel()
        let fired = expectation(description: "Stalled control handshake")
        retry.waitForChannels(delay: .milliseconds(10)) { fired.fulfill() }
        retry.waitForChannels(delay: .zero) { XCTFail("Duplicate channel timer") }
        await fulfillment(of: [fired], timeout: 2)
    }

    @MainActor
    func testMenuTracksIdentitiesAndDimensionsThroughLanguageChanges() throws {
        let button = NSPopUpButton()
        func display(_ id: UInt32, _ width: Int = 1920, name: String = "Vela Virtual Display") -> RemoteDisplay {
            .init(id: id, name: name, width: width, height: 1080, isVirtual: true)
        }
        var menu = ViewerDisplayMenu()
        let same = [display(1), display(2)]
        XCTAssertTrue(menu.update(button, displays: same, selected: 1, language: .english))
        XCTAssertEqual(button.numberOfItems, 2)
        XCTAssertEqual(Set(button.itemTitles).count, 2)
        XCTAssertEqual(ViewerDisplayMenu.selectedID(in: button), 1)
        XCTAssertFalse(menu.update(button, displays: same, selected: 2, language: .english))
        XCTAssertEqual(ViewerDisplayMenu.selectedID(in: button), 2)
        let changed = [display(3), display(2, 1440)]
        XCTAssertTrue(menu.update(button, displays: changed, selected: 2, language: .english))
        XCTAssertEqual((button.item(at: 0)?.representedObject as? RemoteDisplay)?.id, 3)
        XCTAssertTrue(button.itemTitles[1].contains("1440"))
        XCTAssertTrue(menu.update(button, displays: changed, selected: 2, language: .simplifiedChinese))
        XCTAssertEqual(ViewerDisplayMenu.selectedID(in: button), 2)
        XCTAssertTrue(menu.update(button, displays: [display(4, name: "Connect")], selected: 2, language: .simplifiedChinese))
        XCTAssertEqual(ViewerDisplayMenu.selectedID(in: button), 4)
        XCTAssertTrue(button.title.hasPrefix("Connect"))
    }

    @MainActor
    func testTextLimitsUseActualPacketAndOnlyClearNormalTextAfterEnqueue() throws {
        let field = NSTextField(string: "")
        let secure = NSSecureTextField(string: "")
        for (character, count, valid) in [("a", 8192, true), ("a", 8193, false), ("\"", 8192, false),
                                           ("\\", 8192, false), ("\u{754c}", 2730, true), ("\u{754c}", 2731, false),
                                           ("e\u{0301}", 2730, true), ("\u{01}", 3000, false)] {
            let value = String(repeating: character, count: count)
            field.stringValue = value
            var submission = ViewerTextSubmission()
            let result = submission.submit(field, allowed: true) { input in
                guard let data = input.encodedPacket() else { return false }
                XCTAssertLessThanOrEqual(data.count, RemoteInput.maximumPacketBytes)
                XCTAssertTrue(RemoteInput.decodePacket(data, using: JSONDecoder())?.text == value)
                return true
            }
            XCTAssertEqual(result, valid ? .sent : .tooLong)
            XCTAssertTrue(valid ? field.stringValue.isEmpty : field.stringValue == value)
        }
        for allowed in [false, true] {
            for input in [field, secure] {
                input.stringValue = UUID().uuidString
                var submission = ViewerTextSubmission()
                let result = submission.submit(input, allowed: allowed) { _ in false }
                XCTAssertEqual(result, allowed ? .rejected : .unavailable)
                XCTAssertEqual(input.stringValue.isEmpty, input === secure)
            }
        }
    }

    @MainActor
    func testTextRateLimitCountsOnlySuccessfulEnqueuesAndNeverReplays() {
        var submission = ViewerTextSubmission()
        let field = NSTextField(string: String(repeating: "a", count: 8189))
        let secure = NSSecureTextField(string: "")
        XCTAssertEqual(submission.submit(field, allowed: true, now: 0) { _ in false }, .rejected)
        XCTAssertEqual(submission.submit(field, allowed: true, now: 0) { _ in true }, .sent)
        field.stringValue = "\u{754c}"
        XCTAssertEqual(submission.submit(field, allowed: true, now: 0.5) { _ in true }, .sent)
        for input in [field, secure] {
            input.stringValue = "a"
            XCTAssertEqual(submission.submit(input, allowed: true, now: 0.999) { _ in
                XCTFail("Over-budget input must stay local")
                return true
            }, .rateLimited)
            XCTAssertEqual(input.stringValue.isEmpty, input === secure)
        }
        XCTAssertEqual(submission.submit(field, allowed: true, now: 1) { $0.text == "a" }, .sent)
        field.stringValue = String(repeating: "a", count: 8189)
        XCTAssertEqual(submission.submit(field, allowed: true, now: 1.25) { _ in true }, .rateLimited)
        XCTAssertEqual(submission.submit(field, allowed: true, now: 1.5) { _ in true }, .sent)
    }

    @MainActor
    func testBothSidesOfEachModifierReleaseIndependently() throws {
        let receiver = DesktopInput(isolatedDisplay: CGRect(x: 0, y: 0, width: 100, height: 100)) { _ in }
        receiver.enabled = true
        for (left, right, flags): (UInt16, UInt16, NSEvent.ModifierFlags) in
            [(56, 60, .shift), (55, 54, .command), (59, 62, .control), (58, 61, .option)] {
            for (first, second) in [(left, right), (right, left)] {
                var state = ModifierKeyState()
                var counts = [Int]()
                for (code, flags): (UInt16, NSEvent.ModifierFlags) in [(first, flags), (second, flags), (first, flags), (second, NSEvent.ModifierFlags())] {
                    let down = try XCTUnwrap(state.update(code, flags: flags))
                    var input = RemoteInput(type: "key")
                    input.code = ImmersiveInput.webCodes[code]
                    input.action = down ? "down" : "up"
                    input.modifiers = ImmersiveInput.modifiers(flags)
                    receiver.receive(try XCTUnwrap(input.encodedPacket()), pointerChannel: false)
                    counts.append(receiver.diagnostics["keysDown"] ?? -1)
                }
                XCTAssertEqual(counts, [1, 2, 1, 0])
            }
        }
    }
}

extension ViewerSessionTests {
    @MainActor
    func testQuickReconnectWaitsOnlyForLogoutOfSameEndpoint() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DelayedViewerResponse.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let signaling = ViewerSignaling(http: session)
        let endpoint = try XCTUnwrap(ViewerEndpoint("viewer.invalid:8443"))
        var requests = DelayedViewerResponse.requests.stream.makeAsyncIterator()
        signaling.baseURL = endpoint.url
        signaling.token = UUID().uuidString
        let old = signaling.endSession()
        signaling.logout(old)
        let next = await requests.next()
        let logout = try XCTUnwrap(next)
        XCTAssertEqual(logout.request.url?.lastPathComponent, "logout")
        var ready = false
        let wait = Task {
            try await signaling.waitForLogout(baseURL: endpoint.url)
            ready = true
        }
        try await signaling.waitForLogout(baseURL: ViewerEndpoint("viewer.invalid:8444")?.url)
        await Task.yield()
        XCTAssertFalse(ready)
        try logout.finish(200)
        try await wait.value
        XCTAssertTrue(ready)
        signaling.logout(old)
        let pending = await requests.next()
        let abandoned = Task { try await signaling.waitForLogout(baseURL: endpoint.url) }
        await Task.yield()
        abandoned.cancel()
        _ = signaling.endSession()
        try XCTUnwrap(pending).finish(200)
        do {
            try await abandoned.value
            XCTFail("A canceled quick login continued after the session changed")
        } catch is CancellationError {}
    }
}
