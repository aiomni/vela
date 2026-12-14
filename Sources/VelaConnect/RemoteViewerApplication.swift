import VelaLocalization
import AppKit
import Security
import CoreImage
import MetalKit
import WebRTC
import RemoteCore
import RemoteRTC

@MainActor
final class RemoteViewerApplication: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: ViewerWindow!
    private let welcome = ViewerWelcome()
    private lazy var sessionUI = ViewerSessionView(viewport: viewport)
    private var message: NSTextField { sessionUI.window == nil ? welcome.feedback : sessionUI.status }
    private var privateDesktopVisible = false
    private var restoringDisplays = false
    private var displayMenu = ViewerDisplayMenu()
    private var immersive: ImmersiveControl?
    private var immersiveComputer: String?
    private var immersiveDisplayID: UInt32?
    private var displayRevision = UUID()
    private var changingDisplay = false
    private var immersiveNotice: (text: String, until: TimeInterval)?
    private var streamPresentation: (codec: String, reason: String?, state: String?)?
    private let losslessPreferenceKey = "velaLosslessTextEnhancement"
    private var receiverMetrics = DesktopStreamMetrics()
    private var forceH264 = false
    private var attemptedHEVC = false
    private var peerStartedAt = 0.0
    private var lastDecodedFrames = 0.0
    private let surface = RemoteDesktopSurface()
    private lazy var viewport = RemoteDesktopViewport(surface: surface)
    private let devices = ViewerDevices()
    private let signaling = ViewerSignaling()
    private var cloudPair: CloudPair? { signaling.cloudPair }
    private var token: String? { signaling.token }
    private var connectionGeneration: UUID { signaling.generation }
    private let reconnect = ViewerReconnect()
    private var textSubmission = ViewerTextSubmission()
    private var connectTask: Task<Void, Never>?
    private var combinesPollFeedback = false
    private var hostAllowsInput = false
    private var savedPair: CloudPair?
    private var presenceCheck: Task<Void, Never>?
    private let savedAccount = "controller.paired-host"
    private var peer: RemotePeer?
    private var mediaID: String?
    private var timer: Timer?
    private var pollingGeneration: UUID?
    private var connecting = false { didSet { welcome.setConnecting(connecting) } }
    private var localCandidateCount = 0
    private var remoteCandidateCount = 0
    private var retries = 0
    private var languageObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        welcome.devices.onSelect = { [weak self] device, quick in self?.selectDevice(device, quick: quick) }
        welcome.devices.onForget = { [weak self] device in self?.forgetDevice(device) }
        welcome.showRecent(devices.recent)
        window = ViewerWindow(welcome: welcome)
        window.delegate = self
        welcome.connect.target = self; welcome.connect.action = #selector(connect)
        welcome.password.target = self; welcome.password.action = #selector(connect)
        welcome.settings.target = self; welcome.settings.action = #selector(welcomeSettings)
        welcome.cancel.target = self; welcome.cancel.action = #selector(disconnectAction)
        sessionUI.disconnect.target = self; sessionUI.disconnect.action = #selector(disconnectAction)
        savedPair = try? CloudVault.load(CloudPair.self, account: savedAccount)
        welcome.paired.target = self; welcome.paired.action = #selector(connectCloud)
        sessionUI.pair.target = self; sessionUI.pair.action = #selector(pairCloud)
        sessionUI.immersive.target = self; sessionUI.immersive.action = #selector(enterImmersiveControl)
        sessionUI.display.target = self; sessionUI.display.action = #selector(changeDisplay)
        sessionUI.quality.target = self; sessionUI.quality.action = #selector(changeDisplay)
        sessionUI.fullScreen.target = self; sessionUI.fullScreen.action = #selector(fullscreen)
        sessionUI.release.target = self; sessionUI.release.action = #selector(releaseKeys)
        sessionUI.center.target = self; sessionUI.center.action = #selector(centerVideo)
        sessionUI.preference.target = self; sessionUI.preference.action = #selector(changeStreamPreference)
        let losslessEnabled = UserDefaults.standard.object(forKey: losslessPreferenceKey) as? Bool ?? true
        sessionUI.lossless.state = losslessEnabled ? .on : .off
        sessionUI.lossless.target = self; sessionUI.lossless.action = #selector(changeLosslessPreference)
        sessionUI.zoom.target = self; sessionUI.zoom.action = #selector(changeZoom)
        surface.onInput = { [weak self] input in self?.sendOrdinaryInput(input) }
        surface.onRelease = { [weak self] in self?.sendOrdinaryInput(RemoteInput(type: "release")) }
        sessionUI.secureText.target = self; sessionUI.secureText.action = #selector(sendText)
        sessionUI.text.target = self; sessionUI.text.action = #selector(sendText)
        sessionUI.send.target = self; sessionUI.send.action = #selector(sendText)
        sessionUI.restore.target = self; sessionUI.restore.action = #selector(restorePhysicalDisplays)
        refreshImmersiveButton()
        refreshCloudButtons(); updatePresence()
        let menu = NSMenu()
        let appItem = NSMenuItem(); let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("Settings…"), action: #selector(toggleSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Quit Vela Connect"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu; menu.addItem(appItem)
        let editItem = NSMenuItem(); let editMenu = NSMenu(title: L("Edit"))
        for (title, action, key) in [(L("Cut"), #selector(NSText.cut(_:)), "x"), (L("Copy"), #selector(NSText.copy(_:)), "c"), (L("Paste"), #selector(NSText.paste(_:)), "v"), (L("Select all"), #selector(NSText.selectAll(_:)), "a")] {
            editMenu.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        editItem.submenu = editMenu; menu.addItem(editItem); NSApp.mainMenu = menu
        languageObserver = NotificationCenter.default.addObserver(forName: Localization.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let selected = self.selectedDisplay
                LocalizationUI.refresh(NSApp.mainMenu)
                self.welcome.refreshLanguage()
                self.sessionUI.refreshLanguage()
                self.immersive?.refreshLanguage()
                if self.welcome.window != nil { self.window.title = L("Vela Connect") }
                self.showDisplays(self.displayMenu.displays, selected: selected)
                self.renderStreamStatus(); self.refreshCloudButtons(); self.refreshImmersiveButton()
            }
        }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    private var selectedDisplay: UInt32? { ViewerDisplayMenu.selectedID(in: sessionUI.display) }
    private var quality: DesktopQuality { DesktopQuality.allCases[max(0, sessionUI.quality.indexOfSelectedItem)] }
    func applicationDidBecomeActive(_ notification: Notification) {
        if welcome.window != nil, !connecting { welcome.devices.update(devices.recent) }
        updatePresence()
    }
    private var immersiveReady: Bool {
        guard let peer, let displayID = immersiveDisplayID else { return false }
        return token != nil && mediaID != nil && !reconnect.active && !restoringDisplays && !changingDisplay &&
            peer.connectionState == .connected && peer.inputChannelsReady &&
            selectedDisplay == displayID && surface.displayID == displayID && surface.inputAllowed && surface.hasLiveVideo
    }
    private func refreshImmersiveButton() {
        sessionUI.immersive.isEnabled = immersive == nil && immersiveReady
        sessionUI.immersive.toolTip = L("Control the remote Mac in full screen. Press ⌃⌥Esc to return to this Mac.")
    }
    private func showImmersiveNotice(_ text: String) {
        immersiveNotice = (text, ProcessInfo.processInfo.systemUptime + 6)
        message.stringValue = text
    }
    @objc private func enterImmersiveControl() {
        guard immersive == nil else { return }
        guard immersiveReady, window.isKeyWindow, let displayID = immersiveDisplayID,
              let peer, window.makeFirstResponder(nil) else {
            refreshImmersiveButton()
            showImmersiveNotice(L("Wait for live video and input access before starting immersive control."))
            return
        }
        guard let computer = immersiveComputer else {
            showImmersiveNotice(L("Update Vela on the host Mac to use immersive control."))
            return
        }
        guard ImmersivePresentation.checkPermissions(in: window) else { return }
        sessionUI.closeEditor()
        let previousRouting = surface.routing
        surface.releaseAll()
        surface.routing = .immersive
        let control = ImmersiveControl(displayID: displayID, computer: computer,
            presentation: ImmersivePresentation(owner: window, viewport: viewport, sessionUI: sessionUI),
            sessionReady: { [weak self, weak peer] in
                guard let self, let peer, self.peer === peer, self.immersiveDisplayID == displayID else { return false }
                return self.immersiveReady
            }, send: { [weak peer] input in peer?.sendInput(input) == true },
            didEnd: { [weak self] reason in
                guard let self else { return }
                let entered = self.immersive?.didEnter == true
                self.surface.routing = entered ? .waitingForClick : previousRouting
                self.immersive = nil
                self.refreshImmersiveButton()
                if let reason { self.showImmersiveNotice(reason) }
                else if entered { self.showImmersiveNotice(L("Back on this Mac. Click the remote screen to control it again.")) }
            })
        immersive = control
        refreshImmersiveButton()
        control.start()
    }
    private func updatePresence() {
        presenceCheck?.cancel()
        guard let pair = savedPair else { welcome.presence.stringValue = ""; return }
        presenceCheck = Task {
            let status: String
            do {
                _ = try await CloudHTTP.data(pair.endpoint.request("status", bearer: pair.bearer))
                status = L("Cloud service online")
            } catch { status = L(error.localizedDescription) }
            if !Task.isCancelled { welcome.presence.stringValue = status }
        }
    }
    private func refreshCloudButtons() {
        welcome.paired.isHidden = savedPair == nil
        welcome.presence.isHidden = savedPair == nil
        welcome.paired.title = L("Connect to {0}", savedPair?.name ?? "Mac")
        sessionUI.disconnect.isEnabled = connecting || token != nil
        welcome.paired.isEnabled = !connecting
        sessionUI.pair.isEnabled = token != nil && cloudPair == nil && !connecting
    }
    @objc private func pairCloud() {
        guard !connecting, cloudPair == nil, token != nil else { return }
        sessionUI.options.performClose(nil)
        let generation = connectionGeneration
        Task {
            guard generation == connectionGeneration else { return }
            do {
                let pair = try JSONDecoder().decode(CloudPair.self, from: await signaling.request("cloud/pair", body: [:]))
                try signaling.requireCurrent(generation)
                try CloudVault.save(pair, account: savedAccount)
                savedPair = pair; refreshCloudButtons(); updatePresence()
                message.stringValue = L("Paired for internet access.")
            } catch { report(error, generation: generation) }
        }
    }
    private func refreshCloudEpoch(_ pair: CloudPair) async throws {
        struct Status: Decodable { let epoch: String }
        let generation = connectionGeneration
        let data = try await CloudHTTP.data(pair.endpoint.request("status", bearer: pair.bearer))
        try signaling.requireCurrent(generation)
        let epoch = try JSONDecoder().decode(Status.self, from: data).epoch
        guard UUID(uuidString: epoch) != nil else { throw RemoteError.message("Invalid cloud message.") }
        signaling.cloudEpoch = epoch
    }
    private func resumeCloudSession() async throws {
        let owner = connectionGeneration
        let auth = try await object("authentication")
        try signaling.requireCurrent(owner)
        guard let mode = auth["mode"] as? String, let generation = auth["generation"] as? String else {
            throw RemoteError.message("Invalid cloud message.")
        }
        let login = try await object("device/resume", body: ["mode": mode, "generation": generation])
        guard let value = login["token"] as? String else { throw RemoteError.message("Invalid cloud message.") }
        try signaling.requireCurrent(owner)
        signaling.token = value
    }
    @objc private func connectCloud() {
        guard !connecting, let pair = savedPair else { return }
        beginConnection(pair: pair)
    }
    @objc private func toggleSettings() {
        guard immersive == nil else { return }
        if welcome.window != nil { welcomeSettings() } else { sessionUI.toggleSessionSettings() }
    }

    @objc private func welcomeSettings() {
        guard !connecting, welcome.window != nil else { return }
        sessionUI.toggleOptions(from: welcome.settings, context: .welcome)
    }

    private func selectDevice(_ device: ViewerDevice, quick: Bool) {
        guard !connecting, welcome.window != nil, devices.recent.contains(device),
              let endpoint = ViewerEndpoint(device.address) else { return }
        welcome.feedback.stringValue = ""
        if quick {
            do {
                if let grant = try devices.grant(for: endpoint) {
                    welcome.address.stringValue = endpoint.address
                    beginConnection(pair: nil, quick: grant)
                    return
                }
                welcome.devices.update(devices.recent)
                welcome.feedback.stringValue = L("Quick sign-in expired. Enter the password again.")
            } catch {
                welcome.feedback.textColor = .systemRed
                welcome.feedback.stringValue = L("Keychain unavailable.")
            }
        }
        welcome.showForm(address: endpoint.address, remembered: !quick && device.canResume)
    }

    private func forgetDevice(_ device: ViewerDevice) {
        guard !connecting, welcome.window != nil, devices.recent.contains(device),
              let endpoint = ViewerEndpoint(device.address) else { return }
        let alert = NSAlert()
        alert.messageText = L("Forget {0}?", device.title)
        alert.informativeText = L("Remove {0} and its quick sign-in credential from this Mac. You can connect again using the password.", device.address)
        alert.addButton(withTitle: L("Forget this device"))
        alert.addButton(withTitle: L("Cancel"))
        alert.beginSheetModal(for: window) { [weak self] choice in
            guard let self, choice == .alertFirstButtonReturn, !self.connecting,
                  self.welcome.window != nil, self.devices.recent.contains(device) else { return }
            do {
                let previous = try self.devices.grant(for: endpoint)
                try self.devices.forget(endpoint)
                self.welcome.address.stringValue = ""
                self.welcome.showRecent(self.devices.recent)
                self.welcome.feedback.textColor = .secondaryLabelColor
                self.welcome.feedback.stringValue = L("Device forgotten. Enter the password next time.")
                guard let previous else { return }
                let sessionID = self.signaling.sessionID
                Task {
                    do { try await ViewerLANConnection(endpoint, requiredPin: previous.fingerprint).revoke(previous) }
                    catch {
                        guard self.signaling.sessionID == sessionID, self.welcome.window != nil else { return }
                        self.welcome.feedback.stringValue = L("Removed from this Mac. The remote Mac could not confirm revocation.")
                    }
                }
            } catch {
                self.welcome.feedback.textColor = .systemRed
                self.welcome.feedback.stringValue = L("Keychain unavailable.")
            }
        }
    }

    @objc private func connect() {
        guard !connecting, welcome.window != nil else { return }
        if welcome.showingRecent {
            welcome.feedback.stringValue = ""
            welcome.showForm(address: "")
            return
        }
        welcome.feedback.textColor = .systemRed
        guard !welcome.address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message.stringValue = L("Enter the remote Mac’s address and port.")
            window.makeFirstResponder(welcome.address)
            return
        }
        guard !welcome.password.stringValue.isEmpty else {
            message.stringValue = L("Enter the remote access password.")
            window.makeFirstResponder(welcome.password)
            return
        }
        beginConnection(pair: nil)
    }
    private func beginConnection(pair: CloudPair?, quick: ViewerGrant? = nil) {
        signaling.logout(endSession())
        let sessionID = signaling.sessionID
        connecting = true; refreshCloudButtons()
        if let name = pair?.name ?? devices.recent.first(where: { $0.address == quick?.address })?.title {
            LocalizationUI.bind(welcome.feedback, "Connecting to {0}…", arguments: [name])
        }
        connectTask = Task {
            defer {
                if sessionID == signaling.sessionID {
                    connectTask = nil
                    connecting = false; welcome.password.stringValue = ""; refreshCloudButtons()
                }
            }
            guard sessionID == signaling.sessionID, !Task.isCancelled else { return }
            do {
                var quickSignInUnavailable = false
                if let pair {
                    try await signaling.waitForLogout(pair: pair)
                    signaling.cloudPair = pair
                    try await refreshCloudEpoch(pair)
                    try await resumeCloudSession()
                } else {
                    quickSignInUnavailable = try await loginLAN(quick: quick)
                }
                guard sessionID == signaling.sessionID, !Task.isCancelled else { return }
                retries = 0; forceH264 = false
                welcome.password.stringValue = ""
                window.showSession(sessionUI, computer: pair?.name ?? signaling.baseURL?.host ?? L("Vela Connect"))
                message.stringValue = L("Establishing a live video connection…")
                try await startPeer()
                if quickSignInUnavailable, sessionID == signaling.sessionID {
                    showImmersiveNotice(L("Connected, but quick sign-in could not be saved."))
                }
            } catch {
                guard sessionID == signaling.sessionID, !(error is CancellationError), !Task.isCancelled else { return }
                welcome.password.stringValue = ""
                let failed = endSession()
                if error is ViewerQuickAccessError, let quick, let endpoint = ViewerEndpoint(quick.address) {
                    try? devices.clearGrant(for: endpoint)
                    welcome.devices.update(devices.recent)
                    welcome.showForm(address: endpoint.address)
                }
                welcome.feedback.textColor = .systemRed
                message.stringValue = L(error.localizedDescription)
                signaling.logout(failed)
            }
        }
    }

    private func loginLAN(quick: ViewerGrant?) async throws -> Bool {
        guard let endpoint = ViewerEndpoint(quick?.address ?? welcome.address.stringValue) else {
            throw RemoteError.message(L("Enter IPv4:port or [IPv6]:port, for example [fd00::1234]:8443."))
        }
        let generation = connectionGeneration
        try await signaling.waitForLogout(baseURL: endpoint.url)
        let connection = ViewerLANConnection(endpoint, requiredPin: quick?.fingerprint)
        signaling.lan = connection
        let remember = quick == nil && welcome.remember.state == .on
        let previous = quick ?? (try? devices.grant(for: endpoint))
        let password = quick == nil ? welcome.password.stringValue : nil
        welcome.password.stringValue = ""
        let login = try await connection.authenticate(password: password, remember: remember, previous: previous) { account in
            guard generation == self.connectionGeneration else { return }
            if let account {
                LocalizationUI.bind(self.message, "Verifying local account {0}…", arguments: [account])
            } else {
                self.message.stringValue = L("Verifying custom password…")
            }
        }
        try signaling.requireCurrent(generation)
        signaling.token = login.token
        do {
            try devices.record(endpoint, grant: login.grant, resumed: quick != nil)
        } catch {
            return true
        }
        return remember && login.grant == nil
    }
    private func startPeer() async throws {
        let sessionID = signaling.sessionID
        do { try await startPeerAttempt() }
        catch {
            guard sessionID == signaling.sessionID, !(error is CancellationError), !Task.isCancelled else {
                throw CancellationError()
            }
            guard attemptedHEVC, !forceH264, !(error is ViewerRequestError), !(error is URLError) else { throw error }
            forceH264 = true
            try await startPeerAttempt()
        }
    }
    private func startPeerAttempt() async throws {
        let previous = selectedDisplay
        closePeer()
        attemptedHEVC = false
        let generation = connectionGeneration
        let displays = try JSONDecoder().decode([RemoteDisplay].self, from: await signaling.request("displays"))
        try signaling.requireCurrent(generation)
        guard !displays.isEmpty else { throw RemoteError.message(L("The remote computer has no display available for capture.")) }
        showDisplays(displays, selected: previous)
        if displays.count == 1 && displays.first?.isVirtual == true {
            message.stringValue = L("Preparing the virtual display for remote video…")
        }
        guard let displayID = selectedDisplay else { throw RemoteError.message(L("Select a display.")) }
        let capability = await DesktopHEVC.capability.value
        try signaling.requireCurrent(generation)
        attemptedHEVC = capability.available && !forceH264 && sessionUI.lossless.state != .on
        var iceServers = [CloudICE]()
        if cloudPair != nil {
            iceServers = try JSONDecoder().decode(CloudICEConfiguration.self, from: await signaling.request("cloud/ice")).iceServers
            try signaling.requireCurrent(generation)
        }
        let peer = try RemotePeer(sendingVideo: false, allowHEVC: attemptedHEVC, iceServers: iceServers,
                                  relayOnly: cloudPair != nil && CommandLine.arguments.contains("--cloud-relay-test"))
        peerStartedAt = ProcessInfo.processInfo.systemUptime; lastDecodedFrames = 0
        receiverMetrics = DesktopStreamMetrics()
        self.peer = peer; surface.displayID = displayID
        peer.onInput = { [weak self, weak peer] data, pointer in
            guard let self, let peer, self.peer === peer, let immersive = self.immersive, !pointer,
                  let receipt = try? JSONDecoder().decode(RemoteInputReceipt.self, from: data) else { return }
            immersive.receive(receipt)
        }
        peer.onInputChannelClosed = { [weak self, weak peer] in
            guard let self, let peer, self.peer === peer else { return }
            self.inputChannelFailed()
        }
        peer.onInputChannelsReady = { [weak self, weak peer] in
            guard let self, let peer, self.peer === peer else { return }
            self.reconnect.cancelChannelWait()
            self.refreshInputAccess()
        }
        peer.onVideo = { [weak self, weak peer] track in
            guard let self, let peer, self.peer === peer else { return }
            track.add(self.surface.videoSink)
        }
        peer.onState = { [weak self, weak peer] state in
            guard let self, let peer, self.peer === peer else { return }
            self.sessionUI.setConnected(state == .connected)
            if state == .connected {
                self.peerStartedAt = ProcessInfo.processInfo.systemUptime
                self.reconnect.recovered()
                if !peer.inputChannelsReady, self.reconnect.pending == nil {
                    self.reconnect.waitForChannels { [weak self, weak peer] in
                        guard let self, let peer, self.peer === peer,
                              peer.connectionState == .connected, !peer.inputChannelsReady else { return }
                        self.inputChannelFailed()
                    }
                }
                self.refreshInputAccess()
                if self.reconnect.pending == nil {
                    self.message.stringValue = self.surface.inputAllowed
                        ? L("Click the screen to control")
                        : L("Connecting control channel…")
                }
            } else {
                self.reconnect.cancelChannelWait()
                self.immersive?.channelFailed()
                self.refreshImmersiveButton()
            }
            if state == .failed || state == .disconnected || state == .closed {
                self.surface.releaseAll()
                self.surface.inputAllowed = false
                self.scheduleReconnect(.network)
            }
        }
        observeLossless(peer, generation: generation)
        peer.onEnhancement = { [weak self, weak peer] data in
            guard let self, let peer, self.peer === peer, self.surface.losslessAllowed,
                  self.sessionUI.lossless.state == .on else { return }
            self.surface.lossless.receive(data)
        }
        let offer = try await peer.makeOffer()
        try signaling.requireCurrent(generation)
        let answer = try await object("offer", body: [
            "sdp": offer, "displayID": displayID, "quality": quality.rawValue,
            "stream": try JSONSerialization.jsonObject(with: JSONEncoder().encode(currentStreamFeedback())),
            "hevc": attemptedHEVC, "immersiveControl": true, "trackpadSwipes": DesktopTrackpad.isSupported
        ])
        try signaling.requireCurrent(generation)
        guard let sdp = answer["sdp"] as? String, let id = answer["mediaID"] as? String else {
            throw RemoteError.message(L("Connection canceled or invalid response."))
        }
        mediaID = id
        combinesPollFeedback = cloudPair != nil && answer["pollFeedback"] as? String == "1"
        if answer["immersiveControl"] as? String == "1" {
            sessionUI.supportsSwipes = DesktopTrackpad.isSupported && answer["trackpadSwipes"] as? String == "1"
            let name = (answer["computerName"] as? String)?.components(separatedBy: .controlCharacters).joined()
            immersiveComputer = String((name?.isEmpty == false ? name : nil)?.prefix(128) ?? "Mac")
            if let name = immersiveComputer, name != "Mac" {
                window.title = name
                if let endpoint = signaling.lan?.endpoint, cloudPair == nil {
                    window.subtitle = endpoint.url.host ?? endpoint.address
                    devices.name(name, for: endpoint)
                }
            }
        }
        try await peer.accept(answer: sdp)
        try signaling.requireCurrent(generation)
        if peer.videoCodec != "H265" { attemptedHEVC = false }
        message.stringValue = L("Establishing a live video connection…")
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.connectionGeneration == generation else { return }
                await self.poll()
            }
        }
        timer?.tolerance = 0.1
        await poll()
    }
    private func poll() async {
        let generation = connectionGeneration
        guard pollingGeneration != generation, reconnect.pending == nil, let peer, let mediaID, let token else { return }
        pollingGeneration = generation
        defer {
            if pollingGeneration == generation {
                pollingGeneration = nil
                refreshImmersiveButton()
                if let notice = immersiveNotice, ProcessInfo.processInfo.systemUptime < notice.until,
                   immersiveReady { message.stringValue = L(notice.text) }
            }
        }
        do {
            let pending = peer.localCandidates
            let unsent = Array(pending.dropFirst(localCandidateCount))
            if !unsent.isEmpty {
                let encoder = JSONEncoder()
                let payloads = try unsent.map { candidate -> [String: Any] in
                    let dictionary = try JSONSerialization.jsonObject(with: encoder.encode(candidate))
                    return ["mediaID": mediaID, "candidate": dictionary]
                }
                for payload in payloads {
                    _ = try await object("candidate", body: payload)
                    try signaling.requireCurrent(generation)
                }
                localCandidateCount = pending.count
            }
            // Only a poll started after the latest display change may confirm that display.
            let revision = changingDisplay ? nil : displayRevision
            var stats: [[String: String]]?
            var report: RemoteStreamReport?
            if combinesPollFeedback {
                let current = await peer.diagnostics()
                try signaling.requireCurrent(generation)
                stats = current
                let sample = receiverMetrics.sample(current)
                report = RemoteStreamReport(mediaID: mediaID, feedback: currentStreamFeedback(
                    decode: sample.decodeMilliseconds, dropped: sample.droppedFrameRatio))
            }
            let value = try await object("poll", feedback: report)
            guard generation == connectionGeneration, self.token == token, reconnect.pending == nil else { return }
            guard value["mediaID"] as? String == mediaID else { throw RemoteError.message(value["message"] as? String ?? L("The session has ended.")) }
            let session = value["session"] as? [String: Any]
            let locked = session?["state"] as? String == "locked"
            hostAllowsInput = value["inputPermission"] as? Bool == true &&
                session?["requiresAccountVerification"] as? Bool != true && session?["recovering"] as? Bool != true
            refreshInputAccess()
            if sessionUI.text.isHidden != locked || session?["requiresAccountVerification"] as? Bool == true {
                sessionUI.closeEditor()
                sessionUI.text.stringValue = ""
            }
            if !surface.inputAllowed { sessionUI.secureText.stringValue = "" }
            sessionUI.text.isHidden = locked; sessionUI.secureText.isHidden = !locked
            let physicalDisplaysOff = session?["displaySleepRequested"] as? Bool == true || session?["state"] as? String == "blackout"
            let automaticPrivacy = session?["automaticPrivacy"] as? Bool == true
            let companionBlackout = session?["companionBlackout"] as? Bool == true
            let recovering = session?["recovering"] as? Bool == true
            privateDesktopVisible = automaticPrivacy && session?["state"] as? String == "blackout" && session?["recovering"] as? Bool != true
            sessionUI.restore.title = automaticPrivacy ? L("Lock Mac and restore physical displays") : L("Restore all physical displays")
            sessionUI.restore.isHidden = !physicalDisplaysOff || companionBlackout
            sessionUI.restore.isEnabled = !restoringDisplays && peer.connectionState == .connected
            sessionUI.display.isEnabled = !physicalDisplaysOff || (companionBlackout && !recovering)
            sessionUI.quality.isEnabled = sessionUI.display.isEnabled
            surface.renderer.isHidden = session?["requiresAccountVerification"] as? Bool == true || session?["recovering"] as? Bool == true
            surface.losslessAllowed = !changingDisplay && sessionUI.lossless.state == .on && ["local", "blackout"].contains(session?["state"] as? String ?? "") && !surface.renderer.isHidden
            if session?["requiresAccountVerification"] as? Bool == true {
                message.stringValue = L("The current user has left the local console. Return to this account on the host Mac.")
            } else if session?["recovering"] as? Bool == true {
                message.stringValue = L("Restoring the session video…")
            } else if !peer.inputChannelsReady {
                message.stringValue = L("Connecting control channel…")
            } else if session?["lockScreenControl"] as? Bool == true {
                message.stringValue = physicalDisplaysOff
                    ? L("Private display only · Unlock in the macOS password field")
                    : L("Mac is locked: click the system password field, enter the password, and press Return to unlock.")
            } else if value["inputPermission"] as? Bool == false {
                message.stringValue = L("View only. Allow remote input for Vela on the host Mac.")
            } else if session?["state"] as? String == "blackout" {
                message.stringValue = L("Virtual display only: local keyboard or mouse input restores physical displays.")
            } else if peer.connectionState == .connected {
                message.stringValue = window.firstResponder === surface
                    ? L("Controlling the remote Mac · ⌃⌥Esc to release")
                    : L("Click the screen to control")
            }
            if revision == displayRevision, let rawDisplays = value["displays"], let selected = value["displayID"] as? UInt32 {
                let data = try JSONSerialization.data(withJSONObject: rawDisplays)
                let displays = try JSONDecoder().decode([RemoteDisplay].self, from: data)
                if selectedDisplay != selected || displayMenu.displays != displays {
                    showDisplays(displays, selected: selected)
                }
                surface.displayID = selected
            }
            let desktopAvailable = ["local", "blackout"].contains(session?["state"] as? String ?? "") &&
                !surface.renderer.isHidden && surface.inputAllowed && revision == displayRevision
            let confirmedDisplay = desktopAvailable ? value["displayID"] as? UInt32 : nil
            if confirmedDisplay != immersiveDisplayID { surface.requireFreshVideo() }
            immersiveDisplayID = confirmedDisplay
            if let immersive {
                if immersive.inSettings {
                    if locked || surface.renderer.isHidden || !hostAllowsInput || selectedDisplay != immersive.displayID {
                        immersive.interrupt()
                    }
                } else if !immersiveReady || immersive.displayID != immersiveDisplayID { immersive.interrupt() }
            }
            refreshImmersiveButton()
            let data = try JSONSerialization.data(withJSONObject: value["candidates"] ?? [])
            let candidates = try JSONDecoder().decode([RemoteICECandidate].self, from: data)
            for candidate in candidates.dropFirst(remoteCandidateCount) {
                try await peer.add(candidate)
                try signaling.requireCurrent(generation)
            }
            remoteCandidateCount = candidates.count
            if peer.connectionState == .connected, peer.inputChannelsReady, reconnect.pending == nil { retries = 0 }
            if let stream = value["stream"] as? [String: Any] {
                streamPresentation = (value["videoCodec"] as? String ?? "H264", stream["reason"] as? String, stream["state"] as? String)
                renderStreamStatus()
            }
            let statistics: [[String: String]]
            if let stats { statistics = stats } else { statistics = await peer.diagnostics() }
            try signaling.requireCurrent(generation)
            if cloudPair != nil, let selected = statistics.first(where: { $0["type"] == "transport" })?["selectedCandidatePairId"],
               let relay = statistics.first(where: { $0["id"] == selected })?["relay"] {
                window.subtitle = relay == "true" ? L("Connected via TURN") : L("Connected directly")
            }
            if attemptedHEVC, peer.activeVideoCodec == "H264" { attemptedHEVC = false; forceH264 = true }
            let decoded = statistics.filter { $0["type"] == "inbound-rtp" && ($0["kind"] == "video" || $0["mediaType"] == "video") }
                .compactMap { Double($0["framesDecoded"] ?? "") }.max() ?? 0
            if decoded != lastDecodedFrames || surface.renderer.isHidden {
                lastDecodedFrames = decoded; peerStartedAt = ProcessInfo.processInfo.systemUptime
            }
            if attemptedHEVC, ProcessInfo.processInfo.systemUptime - peerStartedAt > 6 {
                forceH264 = true; scheduleReconnect(.codec); return
            }
            if !combinesPollFeedback {
                let sample = receiverMetrics.sample(statistics)
                let feedback = currentStreamFeedback(decode: sample.decodeMilliseconds, dropped: sample.droppedFrameRatio)
                await sendFeedback(feedback, mediaID: mediaID, generation: generation)
            }
        } catch {
            guard generation == connectionGeneration, !(error is CancellationError), !Task.isCancelled else { return }
            if report(error, generation: generation) { scheduleReconnect(.signaling) }
            else if (error as? ViewerRequestError)?.status == 403 { endWithError(L(error.localizedDescription)) }
        }
    }
    private func showDisplays(_ displays: [RemoteDisplay], selected: UInt32?) {
        displayMenu.update(sessionUI.display, displays: displays, selected: selected)
    }

    @objc private func restorePhysicalDisplays() {
        guard let mediaID, !restoringDisplays else { return }
        immersive?.stop()
        var showDesktop = false
        if privateDesktopVisible {
            let alert = NSAlert()
            alert.messageText = L("Restore all physical displays")
            alert.informativeText = L("Anyone near the host Mac can see the current desktop after you restore physical displays.")
            alert.addButton(withTitle: L("Lock Mac and restore physical displays"))
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: L("Show desktop on physical displays"))
            let choice = alert.runModal()
            guard choice == .alertFirstButtonReturn || choice == .alertThirdButtonReturn else { return }
            showDesktop = choice == .alertThirdButtonReturn
        }
        guard self.mediaID == mediaID else { return }
        surface.releaseAll()
        restoringDisplays = true; sessionUI.restore.isEnabled = false
        refreshInputAccess()
        let generation = connectionGeneration
        Task {
            guard generation == connectionGeneration else { return }
            defer {
                if generation == connectionGeneration { restoringDisplays = false }
            }
            do {
                _ = try await object("session/restore-displays", body: ["mediaID": mediaID, "showDesktop": showDesktop])
            } catch { report(error, generation: generation) }
        }
    }
    private func refreshInputAccess() {
        let ready = hostAllowsInput && peer?.connectionState == .connected && peer?.inputChannelsReady == true &&
            reconnect.pending == nil && !changingDisplay && !restoringDisplays
        if surface.inputAllowed && !ready { surface.releaseAll() }
        surface.inputAllowed = ready
        refreshImmersiveButton()
    }

    private func sendOrdinaryInput(_ input: RemoteInput) {
        guard let peer, surface.inputAllowed else { return }
        guard !peer.sendInput(input) else { return }
        if input.type == "pointer" && input.action == "move" { return }
        inputChannelFailed()
    }

    private func inputChannelFailed() {
        guard let peer, token != nil, reconnect.pending != .channel else { return }
        hostAllowsInput = false
        surface.inputAllowed = false
        surface.releaseAll()
        sessionUI.secureText.stringValue = ""
        scheduleReconnect(.channel)
        peer.closeInputChannels()
    }

    @discardableResult
    private func report(_ error: Error, generation: UUID) -> Bool {
        guard generation == connectionGeneration, !(error is CancellationError), !Task.isCancelled else { return false }
        let status = (error as? ViewerRequestError)?.status
        if status == 401 {
            _ = endSession()
            welcome.feedback.textColor = .systemRed
            message.stringValue = L(error.localizedDescription)
            return false
        }
        message.stringValue = L(error.localizedDescription)
        return status != 403
    }

    private func endWithError(_ text: String) {
        let previous = endSession()
        welcome.feedback.textColor = .systemRed
        message.stringValue = text
        signaling.logout(previous)
    }

    private func scheduleReconnect(_ reason: ViewerReconnect.Reason) {
        guard token != nil else { return }
        reconnect.cancelChannelWait()
        immersive?.channelFailed()
        if retries >= 5, reconnect.pending == nil {
            endWithError(L("Automatic reconnection failed. Connect again."))
            return
        }
        sessionUI.showWaiting(true, reconnecting: true)
        if reason == .channel { message.stringValue = L("Connection interrupted. Recovering…") }
        let sessionID = signaling.sessionID
        reconnect.schedule(reason) { [weak self] in
            guard let self, self.signaling.sessionID == sessionID, !Task.isCancelled else { return }
            self.retries += 1
            self.closePeer()
            do {
                if let pair = self.cloudPair {
                    try await self.refreshCloudEpoch(pair)
                    try await self.resumeCloudSession()
                }
                guard self.signaling.sessionID == sessionID, !Task.isCancelled else { return }
                try await self.startPeer()
            } catch {
                guard self.signaling.sessionID == sessionID, !(error is CancellationError), !Task.isCancelled else { return }
                if self.report(error, generation: self.connectionGeneration) {
                    self.message.stringValue = L("Reconnection failed: {0}", L(error.localizedDescription))
                    self.scheduleReconnect(.signaling)
                } else if (error as? ViewerRequestError)?.status == 403 {
                    self.endWithError(L(error.localizedDescription))
                }
            }
        }
        refreshInputAccess()
    }

    private func object(_ path: String, body: [String: Any]? = nil,
                        feedback: RemoteStreamReport? = nil) async throws -> [String: Any] {
        let data = try await signaling.request(path, body: body, feedback: feedback)
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func sendFeedback(_ feedback: RemoteStreamFeedback, mediaID: String, generation: UUID) async {
        guard generation == connectionGeneration, self.mediaID == mediaID else { return }
        do {
            let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(feedback))
            _ = try await object("stream-feedback", body: ["mediaID": mediaID, "feedback": payload])
        } catch let error as ViewerRequestError where error.status == 401 {
            report(error, generation: generation)
        } catch { /* The next poll carries a fresh sample. */ }
    }

    private func closePeer() {
        reconnect.cancelChannelWait()
        immersive?.stop()
        sessionUI.setConnected(false)
        sessionUI.closeEditor()
        sessionUI.supportsSwipes = false
        immersiveComputer = nil; immersiveDisplayID = nil; immersiveNotice = nil
        changingDisplay = false; restoringDisplays = false
        displayRevision = UUID()
        refreshImmersiveButton()
        signaling.invalidatePeer()
        pollingGeneration = nil; combinesPollFeedback = false; hostAllowsInput = false
        streamPresentation = nil; renderStreamStatus()
        surface.inputAllowed = false
        surface.releaseAll()
        _ = peer?.sendInput(RemoteInput(type: "release"))
        sessionUI.secureText.stringValue = ""
        sessionUI.text.isHidden = false; sessionUI.secureText.isHidden = true
        sessionUI.restore.isHidden = true
        sessionUI.display.isEnabled = true; sessionUI.quality.isEnabled = true
        timer?.invalidate(); timer = nil
        peer?.remoteVideo?.remove(surface.videoSink)
        surface.resetVideoSession()
        peer?.close(); peer = nil; mediaID = nil
        localCandidateCount = 0; remoteCandidateCount = 0
        surface.renderer.renderFrame(nil)
    }
    private func endSession() -> ViewerTransport {
        reconnect.cancel()
        connecting = false
        closePeer()
        let previous = signaling.endSession()
        textSubmission = ViewerTextSubmission()
        sessionUI.text.stringValue = ""
        sessionUI.options.performClose(nil)
        sessionUI.showWaiting(false)
        if welcome.window == nil { welcome.showRecent(devices.recent) }
        else { welcome.devices.update(devices.recent) }
        window.showWelcome(welcome)
        showDisplays([], selected: nil)
        refreshCloudButtons()
        return previous
    }
    private func disconnect(notify: Bool) async {
        connectTask?.cancel()
        connectTask = nil
        welcome.password.stringValue = ""
        let previous = endSession()
        welcome.feedback.textColor = .secondaryLabelColor
        message.stringValue = L("Disconnected")
        if notify { await signaling.logout(previous)?.value }
    }
    @objc private func disconnectAction() { Task { await disconnect(notify: true) } }
    @objc private func changeDisplay() {
        UserDefaults.standard.set(quality.rawValue, forKey: "velaViewerQuality")
        guard token != nil else { return }
        if immersive?.inSettings != true { immersive?.stop() }
        immersiveDisplayID = nil
        refreshImmersiveButton()
        surface.releaseAll()
        guard let displayID = selectedDisplay, let mediaID else { return }
        let revision = UUID()
        displayRevision = revision
        changingDisplay = true
        surface.losslessAllowed = false
        refreshInputAccess()
        let generation = connectionGeneration
        Task {
            guard displayRevision == revision else { return }
            defer { if displayRevision == revision { changingDisplay = false } }
            do {
                _ = try await object("display", body: ["mediaID": mediaID, "displayID": displayID, "quality": quality.rawValue])
                guard displayRevision == revision else { return }
                surface.displayID = displayID
                surface.requireFreshVideo()
            } catch {
                guard displayRevision == revision else { return }
                report(error, generation: generation)
            }
        }
    }
    private func renderStreamStatus() {
        guard let presentation = streamPresentation else {
            sessionUI.metrics.stringValue = ""
            sessionUI.metrics.toolTip = nil
            return
        }
        let label: String
        switch presentation.reason {
        case "network": label = L("Network limited · Reducing workload")
        case "device": label = L("Device limited · Reducing workload")
        case "recovering": label = L("Recovering stream quality")
        default:
            label = presentation.state == "refining" ? L("Restoring text detail") :
                presentation.state == "idle" ? L("Static desktop · Saving bandwidth") : L("Adaptive streaming")
        }
        sessionUI.metrics.stringValue = L("{0} · {1}", presentation.codec, label)
        sessionUI.metrics.toolTip = sessionUI.metrics.stringValue
    }
    private func currentStreamFeedback(decode: Double? = nil, dropped: Double? = nil) -> RemoteStreamFeedback {
        let scale = surface.window?.backingScaleFactor ?? 1
        let size = viewport.immersive ? surface.bounds.size : viewport.bounds.size
        let fit = viewport.immersive || viewport.zoom == nil
        return RemoteStreamFeedback(preference: RemoteStreamPreference.allCases[max(0, sessionUI.preference.indexOfSelectedItem)], lossless: sessionUI.lossless.state == .on,
            viewportWidth: fit ? max(1, min(16384, Int(size.width * scale))) : nil,
            viewportHeight: fit ? max(1, min(16384, Int(size.height * scale))) : nil,
            decodeMilliseconds: decode, droppedFrameRatio: dropped)
    }
    @objc private func changeZoom() {
        surface.releaseAll()
        viewport.setZoom(Double(sessionUI.zoom.selectedItem?.representedObject as? String ?? "fit"))
        changeStreamPreference()
    }
    @objc private func centerVideo() { surface.releaseAll(); viewport.centerVideo() }
    private func observeLossless(_ peer: RemotePeer, generation: UUID) {
        guard sessionUI.lossless.state == .on else { peer.frameIdentity.observe(nil); return }
        peer.frameIdentity.observe { [weak self, weak peer] marker in
            Task { @MainActor in
                guard let self, let peer, self.peer === peer, self.connectionGeneration == generation else { return }
                guard self.surface.losslessAllowed else { return }
                self.surface.lossless.marker(marker)
            }
        }
    }
    @objc private func changeLosslessPreference() {
        UserDefaults.standard.set(sessionUI.lossless.state == .on, forKey: losslessPreferenceKey)
        surface.losslessAllowed = false
        if let peer { observeLossless(peer, generation: connectionGeneration) }
        if sessionUI.lossless.state == .on && attemptedHEVC { scheduleReconnect(.codec) }
        else if sessionUI.lossless.state == .off && !forceH264 {
            let generation = connectionGeneration
            Task {
                if await DesktopHEVC.capability.value.available, generation == connectionGeneration,
                   sessionUI.lossless.state == .off { scheduleReconnect(.codec) }
            }
        }
        changeStreamPreference()
    }
    @objc private func changeStreamPreference() {
        let feedback = currentStreamFeedback()
        UserDefaults.standard.set(feedback.preference?.rawValue, forKey: "velaStreamPreference")
        guard let mediaID else { return }
        let generation = connectionGeneration
        Task { await sendFeedback(feedback, mediaID: mediaID, generation: generation) }
    }
    @objc private func sendText() {
        let field = sessionUI.secureText.isHidden ? sessionUI.text : sessionUI.secureText
        let allowed = surface.inputAllowed && surface.routing == .ordinary
        switch textSubmission.submit(field, allowed: allowed, send: { peer?.sendInput($0) == true }) {
        case .empty: break
        case .unavailable: message.stringValue = L("Input is unavailable. Check the connection and Accessibility access.")
        case .tooLong: message.stringValue = L("This text is too long to send. Split it into smaller parts.")
        case .rateLimited: message.stringValue = L("Text limit reached. Wait a second and try again.")
        case .rejected: inputChannelFailed()
        case .sent: sessionUI.closeEditor(); window.makeFirstResponder(surface)
        }
    }
    @objc private func fullscreen() { window.toggleFullScreen(nil) }
    @objc private func releaseKeys() { surface.releaseAll(); window.makeFirstResponder(nil) }
    func windowDidResignKey(_ notification: Notification) {
        if immersive?.requesting == true { immersive?.interrupt() }
        surface.releaseAll(); sessionUI.secureText.stringValue = ""
    }
    func windowWillClose(_ notification: Notification) { immersive?.stop(); NSApp.terminate(nil) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        immersive?.stop()
        Task { await disconnect(notify: true); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@MainActor
final class RemoteDesktopViewport: NSView {
    private let scrollView = VelaScrollView(frame: .zero)
    private let surface: RemoteDesktopSurface
    private(set) var zoom: Double?
    private var savedCenter: NSPoint?
    var onImmersiveLayout: ((NSRect) -> Void)?
    var videoFrame: NSRect { surface.renderer.frame }
    var videoSize: CGSize { videoFrame.size }
    var immersive: Bool { savedCenter != nil }
    fileprivate init(surface: RemoteDesktopSurface) {
        self.surface = surface
        super.init(frame: .zero)
        scrollView.hasVerticalScroller = true; scrollView.hasHorizontalScroller = true
        scrollView.drawsBackground = true; scrollView.backgroundColor = .black
        scrollView.documentView = surface; addSubview(scrollView)
        surface.onVideoSizeChange = { [weak self] in self?.updateDocument() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout()
        scrollView.frame = bounds
        updateDocument()
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); updateDocument() }
    func presentVideo(in container: NSView) {
        savedCenter = visibleVideoCenter()
        scrollView.documentView = nil
        surface.zoom = nil
        surface.layer?.cornerRadius = 0
        surface.frame = container.bounds
        surface.autoresizingMask = [.width, .height]
        container.addSubview(surface)
        surface.needsLayout = true
        surface.layoutSubtreeIfNeeded()
    }
    func restoreVideo() {
        guard let center = savedCenter else { return }
        savedCenter = nil
        onImmersiveLayout = nil
        surface.removeFromSuperview()
        surface.autoresizingMask = []
        scrollView.documentView = surface
        updateDocument(center: center)
    }
    func setZoom(_ value: Double?) {
        let center = visibleVideoCenter()
        zoom = value.map { min(4, max(0.25, $0)) }
        updateDocument(center: center)
    }
    private func visibleVideoCenter() -> NSPoint {
        let visible = scrollView.contentView.bounds, video = surface.renderer.frame
        guard video.width > 0, video.height > 0 else { return NSPoint(x: 0.5, y: 0.5) }
        return NSPoint(x: (visible.midX - video.minX) / video.width, y: (visible.midY - video.minY) / video.height)
    }
    private func updateDocument(center: NSPoint? = nil) {
        guard !immersive else {
            surface.needsLayout = true
            surface.layoutSubtreeIfNeeded()
            onImmersiveLayout?(videoFrame)
            return
        }
        let center = center ?? visibleVideoCenter(), visible = scrollView.contentView.bounds.size
        guard visible.width > 0, visible.height > 0 else { return }
        surface.zoom = zoom
        let size = surface.displaySize(in: visible)
        surface.setFrameSize(NSSize(width: max(visible.width, size.width), height: max(visible.height, size.height)))
        surface.needsLayout = true; surface.layoutSubtreeIfNeeded()
        let video = surface.renderer.frame
        let origin = NSPoint(x: video.minX + center.x * video.width - visible.width / 2,
                             y: video.minY + center.y * video.height - visible.height / 2)
        scrollView.contentView.scroll(to: NSPoint(x: min(max(0, origin.x), max(0, surface.bounds.width - visible.width)),
                                                 y: min(max(0, origin.y), max(0, surface.bounds.height - visible.height))))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
    func centerVideo() { updateDocument(center: NSPoint(x: 0.5, y: 0.5)) }
    static func runChecks() -> Bool {
        let viewport = RemoteDesktopViewport(surface: RemoteDesktopSurface())
        // Use the viewport's document view so input checks exercise the actual scrolled hierarchy.
        let document = viewport.surface
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [], backing: .buffered, defer: false)
        window.contentView = viewport
        document.updateVideoSize(NSSize(width: 3840, height: 2160))
        document.renderer.setSize(NSSize(width: 3840, height: 2160))
        viewport.needsLayout = true; viewport.layoutSubtreeIfNeeded()
        var passed = true, count = 0
        func check(_ value: Bool, _ label: String) {
            count += 1; if !value { passed = false }
            print("\(value ? "PASS" : "FAIL"): \(label)")
        }
        check(document.frame.width <= 800 && document.frame.height <= 500, "Fit view stays within the viewport")
        viewport.setZoom(1)
        check(abs(document.renderer.frame.width * window.backingScaleFactor - 3840) < 1, "100 percent maps one source pixel to one backing pixel")
        viewport.setZoom(4)
        check(abs(document.renderer.frame.width * window.backingScaleFactor - 15360) < 1, "400 percent enlarges the source in both dimensions")
        let targets = document.renderer.subviews.compactMap { $0 as? MTKView }
        check(!targets.isEmpty && targets.allSatisfy { !$0.autoResizeDrawable && $0.drawableSize.width <= 3840 && $0.drawableSize.height <= 2160 }, "Zoom keeps Metal drawables at source resolution")
        viewport.centerVideo()
        check(abs(viewport.scrollView.contentView.bounds.midX - document.renderer.frame.midX) < 1, "Center action centers enlarged video")
        viewport.scrollView.contentView.scroll(to: .zero)
        let point = NSPoint(x: 100, y: 100)
        let location = document.convert(point, to: nil)
        var inputs: [RemoteInput] = []
        document.inputAllowed = true; document.displayID = 42; document.onInput = { inputs.append($0) }
        if let event = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            document.mouseDown(with: event)
        }
        let click = inputs.last
        check(click?.type == "pointer" && click?.displayID == 42 && abs((click?.x ?? -1) - Double(100 / document.renderer.frame.width)) < 0.001 && abs((click?.y ?? -1) - Double(100 / document.renderer.frame.height)) < 0.001, "Panned zoom maps clicks to the source without injecting system input")
        if let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 30, wheel2: 20, wheel3: 0),
           let event = NSEvent(cgEvent: wheel) {
            inputs.removeAll(); document.scrollWheel(with: event)
            check(inputs.last?.type == "scroll", "Ordinary scrolling still controls the remote desktop")
            wheel.flags = .maskAlternate
            if let pan = NSEvent(cgEvent: wheel) {
                viewport.centerVideo()
                let origin = viewport.scrollView.contentView.bounds.origin
                inputs.removeAll(); document.scrollWheel(with: pan)
                check(inputs.isEmpty, "Option scrolling stays local")
                check(viewport.scrollView.contentView.bounds.origin != origin, "Option scrolling pans the actual native clip view")
            }
        } else { check(false, "Synthetic scroll event creation") }
        let panned = viewport.visibleVideoCenter()
        let stage = ImmersiveWindow(frame: NSRect(x: -1440, y: 0, width: 1440, height: 932), safeAreaTop: 32)
        document.releaseAll()
        document.routing = .immersive
        inputs.removeAll()
        viewport.presentVideo(in: stage.videoContainer)
        check(!stage.isVisible && stage.canBecomeKey && stage.videoContainer.frame.height == 900,
              "The borderless window reserves the camera inset without activating capture")
        check(viewport.immersive && document.window === stage && document.zoom == nil &&
              document.renderer.frame.size == NSSize(width: 1440, height: 810),
              "Immersive control fits the same video into a standalone full-screen surface")
        let hint = stage.showHint(computer: String(repeating: "W", count: 128))
        stage.contentView?.layoutSubtreeIfNeeded()
        let stack = hint.subviews.compactMap { $0 as? NSStackView }.first
        let shortcut = stack?.arrangedSubviews.last as? NSTextField
        check(!hint.frame.isEmpty && stage.videoContainer.bounds.contains(hint.frame) &&
              shortcut?.stringValue.contains("⌃⌥Esc") == true &&
              (shortcut?.frame.width ?? 0) >= (shortcut?.intrinsicContentSize.width ?? 1) - 1,
              "A long host name leaves the exit shortcut visible")
        if let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                         windowNumber: stage.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1) {
            var delivered = [NSEvent.EventType]()
            stage.pointer = { delivered.append($0.type) }
            stage.sendEvent(event)
            document.mouseDown(with: event)
            check(delivered == [.leftMouseDown] && inputs.isEmpty, "Only the active immersive window delivers the click")
        } else { check(false, "Synthetic immersive mouse event") }
        viewport.restoreVideo()
        document.routing = .waitingForClick
        let restored = viewport.visibleVideoCenter()
        check(!viewport.immersive && document.window === window && document.zoom == 4 &&
              abs(panned.x - restored.x) < 0.001 && abs(panned.y - restored.y) < 0.001,
              "Exiting immersive control restores the original zoom and pan")
        if let move = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, eventNumber: 3, clickCount: 0, pressure: 0),
           let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 50, wheel2: 0, wheel3: 0),
           let scroll = NSEvent(cgEvent: wheel),
           let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 4, clickCount: 1, pressure: 1) {
            document.mouseMoved(with: move)
            document.scrollWheel(with: scroll)
            check(inputs.isEmpty, "Motion and scrolling after exit wait for a new click")
            document.mouseDown(with: down)
            check(inputs.count == 1 && inputs.first?.action == "down", "Clicking the video resumes ordinary control exactly once")
        } else { check(false, "Synthetic post-exit mouse events") }
        document.inputAllowed = false; inputs.removeAll()
        if let event = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
            document.mouseDown(with: event)
        }
        check(inputs.isEmpty, "View-only input remains blocked when zoomed")
        viewport.setZoom(nil)
        check(viewport.scrollView.contentView.bounds.origin == .zero, "Returning to fit clears local panning")
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 128, 72, kCVPixelFormatType_32BGRA, nil, &pixels)
        if let pixels {
            let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels), rotation: ._0, timeStampNs: 1)
            check(!document.hasLiveVideo, "Connection state alone cannot enable capture")
            document.videoSink.renderFrame(frame)
            check(document.hasLiveVideo, "A frame counts even when lossless enhancement is disabled")
            document.displayID = 43
            check(!document.hasLiveVideo, "Changing displays requires a new video frame")
            document.videoSink.renderFrame(frame)
            document.resetVideoSession()
            check(!document.hasLiveVideo, "Reconnecting cannot reuse the previous video frame")
        } else { check(false, "Synthetic video frame creation") }

        // Measure the fitted renderer inside the real window, including its
        // toolbar, clip view and footer. No screen capture or peer is required.
        window.contentView = nil
        let viewer = ViewerWindow(welcome: ViewerWelcome())
        let session = ViewerSessionView(viewport: viewport)
        session.status.stringValue = L("Click the screen to control")
        session.metrics.stringValue = L("{0} · {1}", "H264", L("Adaptive streaming"))
        viewer.showSession(session, computer: "Mac")
        session.setConnected(true)
        viewer.setFrame(NSRect(x: 0, y: 0, width: 1464, height: 879), display: false)
        document.updateVideoSize(NSSize(width: 3420, height: 2214))
        session.superview?.layoutSubtreeIfNeeded()
        let fitted = viewport.videoSize
        print("Fitted renderer: \(Int(fitted.width.rounded())) x \(Int(fitted.height.rounded())) points")
        check(fitted.height >= 780 && abs(fitted.width / fitted.height - 3420.0 / 2214) < 0.001,
              "A 1464 x 879 session fits the remote picture without stretching")
        session.toggleEditor()
        session.layoutSubtreeIfNeeded()
        check(viewport.videoSize.height < fitted.height, "The text drawer uses space only when visible")
        session.closeEditor()
        session.layoutSubtreeIfNeeded()
        check(viewport.videoSize == fitted, "Closing the text drawer restores the complete picture")
        viewer.close()
        print("Viewport checks: \(count), result: \(passed ? "PASS" : "FAIL")")
        return passed
    }
}

@MainActor
private final class DesktopVideoView: RTCMTLNSVideoView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // RTC sets drawableSize from source frames through its public setSize method.
        // Display zoom must not allocate a 400-percent-resolution Metal drawable.
        for case let target as MTKView in subviews { target.autoResizeDrawable = false }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

@MainActor
private final class RemoteDesktopSurface: NSView, RTCVideoViewDelegate {
    let renderer = DesktopVideoView(frame: .zero)
    let lossless = DesktopLosslessReceiver()
    private let enhancement = LosslessTileView()
    var losslessAllowed = false {
        didSet {
            guard oldValue != losslessAllowed else { return }
            videoSink.setIdentityEnabled(losslessAllowed)
            if !losslessAllowed { clearEnhancement() }
        }
    }
    private var videoGeneration = UUID()
    private var enhancementRequiredAfter = -TimeInterval.infinity
    private func clearEnhancement() {
        enhancementRequiredAfter = ProcessInfo.processInfo.systemUptime
        enhancement.present(nil)
        lossless.reset()
    }
    private(set) lazy var videoSink = makeVideoSink()
    private func makeVideoSink() -> DesktopIdentityRenderer {
        let generation = videoGeneration
        return DesktopIdentityRenderer(target: renderer) { [weak self] frame in
            Task { @MainActor in
                guard let self, self.videoGeneration == generation, self.losslessAllowed,
                      frame.receivedAt > self.enhancementRequiredAfter else { return }
                self.enhancement.present(frame)
                self.lossless.present(timestamp: frame.timestamp, width: frame.width, height: frame.height)
            }
        }
    }
    func resetVideoSession() {
        videoGeneration = UUID()
        losslessAllowed = false
        videoSink = makeVideoSink()
    }
    var onInput: ((RemoteInput) -> Void)?
    var onRelease: (() -> Void)?
    var onVideoSizeChange: (() -> Void)?
    var zoom: Double?
    var displayID: UInt32? {
        didSet { if oldValue != displayID { requireFreshVideo() } }
    }
    private var videoRequiredAfter = -TimeInterval.infinity
    func requireFreshVideo() {
        videoRequiredAfter = ProcessInfo.processInfo.systemUptime
        clearEnhancement()
    }
    var hasLiveVideo: Bool {
        let frame = videoSink.lastFrameUptime
        return !renderer.isHiddenOrHasHiddenAncestor && !renderer.frame.isEmpty &&
            frame > videoRequiredAfter && ProcessInfo.processInfo.systemUptime - frame < 3
    }
    var inputAllowed = false
    enum Routing { case ordinary, immersive, waitingForClick }
    var routing: Routing = .ordinary
    private var acceptsOrdinaryInput: Bool { inputAllowed && routing == .ordinary }
    private var videoSize = NSSize(width: 16, height: 9)
    private var sequence: UInt64 = 0
    private var tracking: NSTrackingArea?
    private var modifierState = ModifierKeyState()
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true; layer?.backgroundColor = NSColor.black.cgColor
        addSubview(renderer); renderer.delegate = self
        addSubview(enhancement); enhancement.isHidden = true
        lossless.onChange = { [weak self] tiles, width, height in
            guard let self else { return }
            self.enhancement.update(tiles: tiles, timestamp: self.lossless.selectedTimestamp, width: width, height: height)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }
    override func layout() {
        super.layout()
        let size = displaySize(in: bounds.size)
        renderer.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        enhancement.frame = renderer.frame
    }
    func displaySize(in available: NSSize) -> NSSize {
        let scale = zoom.map { CGFloat($0) / max(1, window?.backingScaleFactor ?? 1) } ??
            min(available.width / max(1, videoSize.width), available.height / max(1, videoSize.height))
        return NSSize(width: videoSize.width * scale, height: videoSize.height * scale)
    }
    nonisolated func videoView(_ videoView: RTCVideoRenderer, didChangeVideoSize size: CGSize) {
        Task { @MainActor [weak self] in self?.updateVideoSize(size) }
    }
    func updateVideoSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }
        videoSize = size; onVideoSizeChange?()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    private var lastMoveSentUptime: TimeInterval = 0
    private var pendingMove: RemoteInput?
    private var pendingMoveScheduled = false

    private func flushPendingMove() {
        pendingMoveScheduled = false
        guard acceptsOrdinaryInput, window?.isKeyWindow == true, let move = pendingMove else {
            pendingMove = nil
            return
        }
        pendingMove = nil
        lastMoveSentUptime = ProcessInfo.processInfo.systemUptime
        onInput?(move)
    }

    private func pointer(_ event: NSEvent, action: String) {
        guard inputAllowed, routing != .immersive, renderer.frame.width > 0, renderer.frame.height > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard action != "down" || renderer.frame.contains(point) else { return }
        if action == "down" { routing = .ordinary; window?.makeFirstResponder(self) }
        guard acceptsOrdinaryInput else { return }
        var input = RemoteInput(type: "pointer")
        input.action = action; input.displayID = displayID
        input.x = min(1, max(0, (point.x - renderer.frame.minX) / renderer.frame.width))
        input.y = min(1, max(0, (point.y - renderer.frame.minY) / renderer.frame.height))
        input.button = event.buttonNumber == 1 ? 2 : event.buttonNumber == 2 ? 1 : 0
        sequence += 1; input.sequence = sequence; input.modifiers = ImmersiveInput.modifiers(event.modifierFlags)
        if action == "move" {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastMoveSentUptime >= 0.008 {
                pendingMove = nil
                lastMoveSentUptime = now
                onInput?(input)
            } else {
                pendingMove = input
                if !pendingMoveScheduled {
                    pendingMoveScheduled = true
                    let delay = max(0.001, 0.008 - (now - lastMoveSentUptime))
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.flushPendingMove()
                    }
                }
            }
            return
        }
        pendingMove = nil
        onInput?(input)
    }
    override func mouseDown(with event: NSEvent) { pointer(event, action: "down") }
    override func mouseUp(with event: NSEvent) { pointer(event, action: "up") }
    override func rightMouseDown(with event: NSEvent) { pointer(event, action: "down") }
    override func rightMouseUp(with event: NSEvent) { pointer(event, action: "up") }
    override func otherMouseDown(with event: NSEvent) { pointer(event, action: "down") }
    override func otherMouseUp(with event: NSEvent) { pointer(event, action: "up") }
    override func mouseMoved(with event: NSEvent) { pointer(event, action: "move") }
    override func mouseDragged(with event: NSEvent) { pointer(event, action: "move") }
    override func rightMouseDragged(with event: NSEvent) { pointer(event, action: "move") }
    override func otherMouseDragged(with event: NSEvent) { pointer(event, action: "move") }
    override func scrollWheel(with event: NSEvent) {
        guard routing != .immersive else { return }
        if event.modifierFlags.contains(.option) {
            releaseAll()
            guard let scrollView = enclosingScrollView else { return }
            let clip = scrollView.contentView, scale = event.hasPreciseScrollingDeltas ? 1.0 : 16.0
            let origin = NSPoint(x: min(max(0, clip.bounds.minX - event.scrollingDeltaX * scale), max(0, bounds.width - clip.bounds.width)),
                                 y: min(max(0, clip.bounds.minY - event.scrollingDeltaY * scale), max(0, bounds.height - clip.bounds.height)))
            clip.scroll(to: origin); scrollView.reflectScrolledClipView(clip)
            return
        }
        guard acceptsOrdinaryInput else { return }
        var input = RemoteInput(type: "scroll")
        let scale = event.hasPreciseScrollingDeltas ? 1.0 : 16.0
        input.deltaX = min(2000, max(-2000, -event.scrollingDeltaX * scale))
        input.deltaY = min(2000, max(-2000, -event.scrollingDeltaY * scale))
        input.displayID = displayID; input.modifiers = ImmersiveInput.modifiers(event.modifierFlags); onInput?(input)
    }
    private func key(_ event: NSEvent, down: Bool) {
        guard acceptsOrdinaryInput, let code = ImmersiveInput.webCodes[event.keyCode] else { return }
        var input = RemoteInput(type: "key")
        input.action = down ? "down" : "up"; input.code = code; input.modifiers = ImmersiveInput.modifiers(event.modifierFlags)
        onInput?(input)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 && event.modifierFlags.contains([.control, .option]) {
            releaseAll(); window?.makeFirstResponder(nil); return
        }
        key(event, down: true)
    }
    override func keyUp(with event: NSEvent) { key(event, down: false) }
    override func flagsChanged(with event: NSEvent) {
        guard acceptsOrdinaryInput, event.keyCode != 57,
              let down = modifierState.update(event.keyCode, flags: event.modifierFlags) else { return }
        key(event, down: down)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, acceptsOrdinaryInput else { return false }
        if event.keyCode == 12 && event.modifierFlags.contains(.command) { return false } // Cmd-Q always exits locally.
        keyDown(with: event); return true
    }
    override func resignFirstResponder() -> Bool { releaseAll(); return super.resignFirstResponder() }
    func releaseAll() {
        pendingMove = nil; modifierState = ModifierKeyState()
        if routing == .ordinary { onRelease?() }
    }
}

@MainActor
func runRemoteViewportChecks() -> Bool { RemoteDesktopViewport.runChecks() }

@MainActor
final class LosslessTileView: NSView {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private var decoded: DesktopDecodedFrame?
    private var tiles: [DesktopLosslessTile] = []
    private(set) var baseImage: CGImage?
    private var pixelSize = NSSize.zero

    func present(_ frame: DesktopDecodedFrame?) {
        // A repeated RTP timestamp still represents a new decoder presentation.
        decoded = frame
        baseImage = nil
        tiles.removeAll()
        if frame == nil { isHidden = true }
    }

    func update(tiles: [DesktopLosslessTile], timestamp: UInt32?, width: Int, height: Int) {
        guard !tiles.isEmpty, let decoded, decoded.timestamp == timestamp,
              decoded.width == width, decoded.height == height, let pixels = decoded.pixels,
              CVPixelBufferGetWidth(pixels) == width, CVPixelBufferGetHeight(pixels) == height else {
            self.tiles.removeAll()
            baseImage = nil
            isHidden = true
            return
        }
        self.tiles = tiles
        pixelSize = NSSize(width: width, height: height)
        isHidden = false
        // AppKit coalesces all tile arrivals before the next draw.
        needsDisplay = true
    }

    func imageForDrawing() -> CGImage? {
        guard !tiles.isEmpty, let decoded, let pixels = decoded.pixels else { return nil }
        if baseImage == nil {
            baseImage = Self.context.createCGImage(CIImage(cvPixelBuffer: pixels), from: CGRect(origin: .zero, size: pixelSize))
        }
        return baseImage
    }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.clear(bounds)
        guard let baseImage = imageForDrawing() else { return }
        NSImage(cgImage: baseImage, size: .zero).draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let sx = bounds.width / pixelSize.width, sy = bounds.height / pixelSize.height
        for tile in tiles {
            let rect = NSRect(x: CGFloat(tile.x) * sx, y: CGFloat(tile.y) * sy,
                width: CGFloat(tile.image.width) * sx, height: CGFloat(tile.image.height) * sy)
            NSImage(cgImage: tile.image, size: .zero).draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
