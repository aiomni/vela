import VelaLocalization
import AppKit
import RemoteServer
import RemoteCore

@MainActor
final class RemoteSettingsController: NSObject {
    let view = NSStackView()
    private let enabledButton = SettingsStyle.compactSwitch()
    private let portField = NSTextField(string: "8443")
    private let applyPortButton = NSButton(title: L("Apply port"), target: nil, action: nil)
    private let listenModeButton = NSPopUpButton()
    private let authenticationButton = NSPopUpButton()
    private let privacyButton = NSPopUpButton()
    private let privacyLabel = SettingsStyle.note("")
    private let accountLabel = NSTextField(wrappingLabelWithString: "")
    private let authenticator = RemoteAuthenticator()
    private let passwordButton = NSButton(title: L("Set access password…"), target: nil, action: nil)
    private let permissionButton = NSButton(title: L("Open settings…"), target: nil, action: nil)
    private let disconnectButton = NSButton(title: L("Disconnect all sessions"), target: nil, action: nil)
    private let cloudButton = NSButton(title: L("Configure cloud service…"), target: nil, action: nil)
    private let pairButton = NSButton(title: L("Allow pairing for one minute"), target: nil, action: nil)
    private let relayButton = NSButton(title: L("Test TURN"), target: nil, action: nil)
    private var checkingRelay = false
    private var relayResult: String?
    private let cloudStatus = SettingsStyle.note("")
    private let statusLabel = NSTextField(wrappingLabelWithString: L("Remote control is off"))
    let addressPicker = NSPopUpButton()
    let copyButton = NSButton(title: L("Copy address"), target: nil, action: nil)
    let browserButton = NSButton(title: L("Connect in browser"), target: nil, action: nil)
    private var copiedUntil = Date.distantPast
    private let recordingLabel = NSTextField(wrappingLabelWithString: "")
    private let permissionLabel = NSTextField(wrappingLabelWithString: "")
    private let certificateLabel = NSTextField(wrappingLabelWithString: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let helpLabel = SettingsStyle.note("")
    private let files: RemoteFiles
    private let service: RemoteHostService?
    private var timer: Timer?
    private var busy = false
    private var lastGeneration: String?
    private var lastEnabled: Bool?

    init(files: RemoteFiles = RemoteFiles(), service: RemoteHostService? = nil) {
        self.files = files
        self.service = service
        super.init()
        view.orientation = .vertical; view.alignment = .leading
        enabledButton.setAccessibilityLabel(L("Enable local network remote control"))
        enabledButton.target = self; enabledButton.action = #selector(toggle)
        authenticationButton.addItems(withTitles: [L("Custom password"), L("macOS account")])
        authenticationButton.target = self; authenticationButton.action = #selector(changeAuthentication)
        authenticationButton.setAccessibilityLabel(L("Remote authentication method"))
        authenticationButton.widthAnchor.constraint(equalToConstant: 190).isActive = true
        portField.widthAnchor.constraint(equalToConstant: 75).isActive = true
        portField.setAccessibilityLabel(L("Remote control port"))
        applyPortButton.target = self; applyPortButton.action = #selector(applyPort)
        passwordButton.target = self; passwordButton.action = #selector(changePassword)
        let portControls = NSStackView(views: [portField, applyPortButton]); portControls.spacing = 8
        listenModeButton.addItems(withTitles: [L("LAN interfaces only"), L("All interfaces (IPv4 and IPv6)")])
        listenModeButton.setAccessibilityLabel(L("Remote listening scope"))
        listenModeButton.widthAnchor.constraint(equalToConstant: 240).isActive = true
        listenModeButton.target = self; listenModeButton.action = #selector(changeListenMode)
        for (mode, title) in [(RemotePrivacyMode.off, L("Off")), (.lockedOrAsleep, L("When locked or displays are asleep")), (.always, L("Always"))] {
            privacyButton.addItem(withTitle: title)
            privacyButton.lastItem?.representedObject = mode.rawValue
        }
        privacyButton.target = self; privacyButton.action = #selector(changePrivacyMode)
        privacyButton.setAccessibilityLabel(L("Automatic private connection"))
        for popup in [authenticationButton, listenModeButton, privacyButton] {
            popup.isBordered = false; popup.alignment = .right; popup.cell?.alignment = .right
        }
        for label in [statusLabel, recordingLabel, permissionLabel, certificateLabel, errorLabel, accountLabel] {
            label.font = .systemFont(ofSize: 11); label.textColor = .secondaryLabelColor
            label.isSelectable = true
        }
        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        addressPicker.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        addressPicker.setAccessibilityLabel(L("Connection address"))
        addressPicker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addressPicker.target = self; addressPicker.action = #selector(addressChanged)
        certificateLabel.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        errorLabel.textColor = .systemOrange
        permissionButton.target = self; permissionButton.action = #selector(requestPermissions)
        permissionButton.setAccessibilityLabel(L("Open remote control permission settings"))
        disconnectButton.target = self; disconnectButton.action = #selector(disconnect)
        disconnectButton.toolTip = L("Also revokes remembered browser access.")
        copyButton.target = self; copyButton.action = #selector(copyAddress)
        browserButton.target = self; browserButton.action = #selector(openBrowser)
        let recording = NSButton(title: L("Open settings…"), target: self, action: #selector(requestRecording))
        recording.setAccessibilityLabel(L("Open Screen Recording settings"))
        let viewer = NSButton(title: L("Open Vela Connect…"), target: self, action: #selector(openViewer))
        let connections = NSStackView(views: [copyButton, browserButton, NSView()]); connections.spacing = 8
        let trust = NSButton(title: L("View / trust local certificate…"), target: self, action: #selector(openCertificate))
        let export = NSButton(title: L("Export public certificate…"), target: self, action: #selector(exportCertificate))
        cloudButton.target = self; cloudButton.action = #selector(configureCloud)
        pairButton.target = self; pairButton.action = #selector(allowPairing)
        relayButton.target = self; relayButton.action = #selector(checkRelay)
        SettingsStyle.addSections([
            SettingsStyle.heading("Connection"),
            SettingsStyle.group([SettingsStyle.row(L("Remote control"), enabledButton),
                                 SettingsStyle.block([statusLabel, addressPicker, connections]),
                                 SettingsStyle.row(L("Native controller"), viewer),
                                 SettingsStyle.row(L("Sessions"), disconnectButton)]),
            SettingsStyle.heading("Permissions"),
            SettingsStyle.group([SettingsStyle.row(L("Screen Recording"), recording,
                                    detail: recordingLabel, symbol: "rectangle.dashed.badge.record"),
                                 SettingsStyle.row(SettingsPrivacy.controlTitle, permissionButton,
                                    detail: permissionLabel, symbol: "keyboard")]),
            SettingsStyle.heading("Access and network"),
            SettingsStyle.group([SettingsStyle.row(L("Authentication"), authenticationButton),
                                 SettingsStyle.block([accountLabel]),
                                 SettingsStyle.row(L("Access password"), passwordButton)]),
            SettingsStyle.group([SettingsStyle.row(L("Port"), portControls),
                                 SettingsStyle.row(L("Listen on"), listenModeButton)]),
            SettingsStyle.note(L("All interfaces allows LAN and VPN connections. Use this Mac's actual connection address.")),
            SettingsStyle.group([SettingsStyle.row(L("Automatic private connection"), privacyButton),
                                 SettingsStyle.block([privacyLabel])]),
            SettingsStyle.heading("Internet access"),
            SettingsStyle.group([SettingsStyle.row(L("Cloud signaling"), cloudButton),
                                 SettingsStyle.row(L("Vela Connect pairing"), pairButton), SettingsStyle.row(L("Relay"), relayButton),
                                 SettingsStyle.block([cloudStatus])]),
            SettingsStyle.heading("Certificates"),
            SettingsStyle.group([SettingsStyle.block([certificateLabel]),
                                 SettingsStyle.row(L("Certificate"), trust),
                                 SettingsStyle.row(L("Public certificate"), export)]),
            errorLabel, helpLabel
        ], to: view)
        refresh()
    }

    var pollingActive: Bool { timer?.isValid == true }

    func setPollingActive(_ active: Bool, refresh: Bool = false) {
        if active {
            if timer == nil || refresh { self.refresh() }
            guard timer == nil else { return }
            let next = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            next.tolerance = 0.25
            timer = next
        } else {
            timer?.invalidate()
            timer = nil
        }
    }
    @objc private func checkRelay() {
        guard let service, service.cloudOnline, !checkingRelay else { return }
        checkingRelay = true; relayResult = nil; refresh()
        Task {
            defer { checkingRelay = false; refresh() }
            do {
                try await service.checkCloudRelay()
                relayResult = "TURN relay allocation verified."
            } catch { relayResult = error.localizedDescription }
        }
    }
    @objc private func allowPairing() {
        service?.allowCloudPairing()
        errorLabel.stringValue = L("Select Pair for internet access in the connected Vela Connect window within one minute.")
    }
    @objc private func configureCloud() {
        guard let service, !busy else { return }
        let alert = NSAlert()
        if service.cloudEnabled {
            alert.messageText = L("Remove this cloud connection?")
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: L("Remove"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            Task {
                do { try await service.disableCloud() } catch { errorLabel.stringValue = L(error.localizedDescription) }
                refresh()
            }
            return
        }
        alert.messageText = L("Configure cloud service…")
        let address = NSTextField(string: "")
        address.placeholderString = "https://vela-signaling.example.workers.dev"
        let code = NSSecureTextField(string: "")
        code.placeholderString = L("One-time host enrollment code")
        let fields = NSStackView(views: [address, code])
        fields.orientation = .vertical; fields.alignment = .width
        fields.frame = NSRect(x: 0, y: 0, width: 340, height: 58)
        alert.accessoryView = fields
        alert.addButton(withTitle: L("Enable")); alert.addButton(withTitle: L("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn, let url = URL(string: address.stringValue) else { return }
        busy = true
        Task {
            defer { busy = false; refresh() }
            do { try await service.enableCloud(url: url, code: code.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) }
            catch { errorLabel.stringValue = L(error.localizedDescription) }
        }
    }
    func refresh() {
        cloudButton.isEnabled = service != nil && !busy
        cloudButton.title = service?.cloudEnabled == true ? L("Remove cloud connection…") : L("Configure cloud service…")
        pairButton.isEnabled = service?.canPairCloud == true
        relayButton.isEnabled = service?.cloudOnline == true && !checkingRelay
        if service?.cloudOnline != true { relayResult = nil }
        cloudStatus.stringValue = service?.cloudOnline == true ? L("Cloud service online") :
            (service?.cloudEnabled == true ? L("Cloud host is offline.") : L("Internet access is off."))
        permissionLabel.stringValue = CGPreflightPostEventAccess() ? L("Granted") : L("Not granted")
        recordingLabel.stringValue = CGPreflightScreenCaptureAccess() ? L("Granted") : L("Not granted")
        guard !busy else { return }
        if checkingRelay { cloudStatus.stringValue = L("Checking TURN relay…") }
        else if let relayResult, service?.cloudOnline == true { cloudStatus.stringValue = L("{0} · {1}", L("Cloud service online"), L(relayResult)) }
        helpLabel.stringValue = L("Connect using IP:port and the password for the selected authentication method. System authentication accepts only the local account running Vela and does not itself unlock the screen. Grant Vela Screen Recording and {0} access, then quit and reopen it if macOS requests it. Remote control starts and stops with Vela; its enabled setting is saved. Hiding the companion or closing Settings keeps Vela running. Browsers require certificate trust; Vela Connect asks you to verify its fingerprint.", SettingsPrivacy.controlTitle)
        do {
            let config = try files.load()
            enabledButton.state = config.enabled ? .on : .off
            if lastGeneration != config.generation {
                portField.stringValue = String(config.port)
                lastGeneration = config.generation
            }
            listenModeButton.selectItem(at: config.listenOnAllInterfaces ? 1 : 0)
            authenticationButton.selectItem(at: config.authenticationMode == .customPassword ? 0 : 1)
            passwordButton.isEnabled = config.authenticationMode == .customPassword
            accountLabel.stringValue = config.authenticationMode == .macOSAccount
                ? L("Only local account {0}, which runs Vela, is allowed. Use that account's login password. The password is not saved; other accounts and Touch ID are not supported. The system lock screen accepts password entry over an established connection.", "\(config.systemAccount?.shortName ?? L("Unknown"))")
                : L("Use a separate Vela password. Changing authentication disconnects and revokes sessions; it does not automatically enable remote control.")
            passwordButton.title = config.password == nil ? L("Set access password…") : L("Change access password…")
            let status = service?.status ?? files.status()
            privacyButton.selectItem(at: RemotePrivacyMode.allCases.firstIndex(of: config.privacyMode) ?? 0)
            switch (config.enabled, config.privacyMode, status?.privacyReadiness) {
            case (_, .off, _):
                privacyLabel.stringValue = L("Use a virtual display and turn off physical displays before starting remote video.")
            case (false, _, _):
                privacyLabel.stringValue = L("Enable remote control and leave the host awake and unlocked so Vela can prepare a virtual display.")
            case (_, _, "prepared"):
                privacyLabel.stringValue = L("Virtual display prepared · Preview. Verify lock-screen video and physical displays on this Mac before relying on it remotely.")
            case (_, _, "permissions"):
                privacyLabel.stringValue = L("Grant Screen Recording, remote input access, and Input Monitoring on the host Mac.")
            case (_, _, "unsupported"):
                privacyLabel.stringValue = L("Automatic private connection is unavailable on this Mac.")
            case (_, _, "failed"):
                privacyLabel.stringValue = L("Vela could not prepare the private display. Check the host Mac's display configuration.")
            default:
                privacyLabel.stringValue = L("Unlock the host Mac and keep its physical display awake until the private display is prepared.")
            }
            statusLabel.stringValue = config.enabled
                ? (status.map { L($0.message) } ?? L("Waiting for the Vela remote service…"))
                : L("Remote control is off")
            updateAddresses(config.enabled ? status?.addresses ?? [] : [], enabled: config.enabled)
            if let fingerprint = status?.fingerprint {
                certificateLabel.stringValue = L("Certificate SHA-256:\n{0}", "\(fingerprint)")
            } else { certificateLabel.stringValue = L("The TLS certificate is generated when the service starts.") }
            disconnectButton.isEnabled = config.enabled
            if lastEnabled != config.enabled { lastEnabled = config.enabled }
        } catch {
            updateAddresses([], enabled: false)
            statusLabel.stringValue = L(error.localizedDescription)
        }
    }
    private func ensureHost() throws {
        guard service != nil else { throw RemoteError.message(L("The remote service is not running. Quit and reopen Vela.")) }
    }
    @objc private func toggle() {
        errorLabel.stringValue = ""
        do {
            var config = try files.load()
            let enable = enabledButton.state == .on
            if enable && config.authenticationMode == .customPassword && config.password == nil {
                enabledButton.state = .off
                setPassword(enableAfterSaving: true)
                return
            }
            if enable { try ensureHost() }
            config.enabled = enable; config.generation = UUID().uuidString
            try files.save(config)
            refresh()
        } catch { errorLabel.stringValue = L(error.localizedDescription); refresh() }
    }
    @objc private func applyPort() {
        do {
            guard let port = Int(portField.stringValue) else { throw RemoteError.message(L("Enter a valid port number.")) }
            var config = try files.load(); config.port = port; config.generation = UUID().uuidString
            try files.save(config); errorLabel.stringValue = ""; refresh()
        } catch { errorLabel.stringValue = L(error.localizedDescription) }
    }
    @objc private func changeListenMode() {
        do {
            var config = try files.load()
            config.listenOnAllInterfaces = listenModeButton.indexOfSelectedItem == 1
            config.generation = UUID().uuidString
            try files.save(config)
            errorLabel.stringValue = L("Listening scope saved. Use an actual connection address shown below.")
            refresh()
        } catch { errorLabel.stringValue = L(error.localizedDescription); refresh() }
    }
    @objc private func changePrivacyMode() {
        guard let value = privacyButton.selectedItem?.representedObject as? String,
              let mode = RemotePrivacyMode(rawValue: value) else { return }
        do {
            var config = try files.load()
            config.privacyMode = mode
            try files.save(config)
            errorLabel.stringValue = ""
        } catch { errorLabel.stringValue = L(error.localizedDescription) }
        refresh()
    }
    @objc private func changeAuthentication() {
        let mode: RemoteAuthenticationMode = authenticationButton.indexOfSelectedItem == 1 ? .macOSAccount : .customPassword
        busy = true; authenticationButton.isEnabled = false; enabledButton.isEnabled = false; passwordButton.isEnabled = false
        Task {
            defer { busy = false; authenticationButton.isEnabled = true; enabledButton.isEnabled = true; refresh() }
            do {
                let authenticator = self.authenticator
                let account = mode == .macOSAccount
                    ? try await Task.detached { try authenticator.selectableSystemAccount() }.value : nil
                var config = try files.load()
                try config.selectAuthentication(mode, account: account)
                try files.save(config)
                errorLabel.stringValue = L("Authentication method saved. Existing logins and connections will be revoked.")
            } catch { errorLabel.stringValue = L("Unable to change authentication. Check the local account. Existing settings were preserved.") }
        }
    }
    @objc private func changePassword() { setPassword(enableAfterSaving: false) }
    private func setPassword(enableAfterSaving: Bool) {
        guard (try? files.load().authenticationMode) == .customPassword else { return }
        let alert = NSAlert()
        alert.messageText = L("Set remote access password")
        alert.informativeText = L("At least 10 characters. Changing it disconnects all sessions. The password is never stored as plain text.")
        alert.addButton(withTitle: L("Save")); alert.addButton(withTitle: L("Cancel"))
        let password = NSSecureTextField(frame: NSRect(x: 0, y: 38, width: 320, height: 24))
        password.placeholderString = L("New access password")
        let confirmation = NSSecureTextField(frame: NSRect(x: 0, y: 4, width: 320, height: 24))
        confirmation.placeholderString = L("Confirm password")
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 68))
        accessory.addSubview(password); accessory.addSubview(confirmation); alert.accessoryView = accessory
        alert.window.initialFirstResponder = password
        while true {
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let fieldToCorrect: NSSecureTextField
            do {
                try PasswordVerifier.validatePassword(password.stringValue)
                if password.stringValue == confirmation.stringValue { break }
                alert.informativeText = L("The passwords do not match.")
                fieldToCorrect = confirmation
            } catch {
                alert.informativeText = L(error.localizedDescription)
                fieldToCorrect = password
            }
            alert.window.initialFirstResponder = fieldToCorrect
            alert.window.makeFirstResponder(fieldToCorrect)
            fieldToCorrect.selectText(nil)
        }
        let secret = password.stringValue
        password.stringValue = ""; confirmation.stringValue = ""
        busy = true; enabledButton.isEnabled = false; passwordButton.isEnabled = false; authenticationButton.isEnabled = false
        Task {
            defer { busy = false; enabledButton.isEnabled = true; passwordButton.isEnabled = true; authenticationButton.isEnabled = true; refresh() }
            do {
                let verifier = try await Task.detached(priority: .userInitiated) { try PasswordVerifier(password: secret) }.value
                var config = try files.load()
                config.password = verifier; config.generation = UUID().uuidString
                if enableAfterSaving { try ensureHost(); config.enabled = true }
                try files.save(config); errorLabel.stringValue = ""
            } catch { errorLabel.stringValue = L(error.localizedDescription) }
        }
    }
    @objc private func requestRecording() {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        SettingsPrivacy.open("Privacy_ScreenCapture")
    }
    @objc private func requestPermissions() {
        if !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
        SettingsPrivacy.open("Privacy_Accessibility")
        errorLabel.stringValue = L("Grant Vela screen and remote control access in System Settings → Privacy & Security. Quit and reopen Vela if macOS requests it.")
    }
    @objc private func disconnect() {
        do { var config = try files.load(); config.disconnectGeneration += 1; try files.save(config) }
        catch { errorLabel.stringValue = L(error.localizedDescription) }
    }
    private var selectedAddress: String? { addressPicker.selectedItem?.representedObject as? String }

    private func updateAddresses(_ addresses: [String], enabled: Bool) {
        let previous = selectedAddress
        if addresses.isEmpty {
            let placeholder = enabled ? L("Addresses appear after the service starts") : L("Enable to show connection addresses")
            if previous != nil || addressPicker.title != placeholder {
                addressPicker.removeAllItems()
                addressPicker.addItem(withTitle: placeholder)
            }
        } else if addressPicker.itemArray.compactMap({ $0.representedObject as? String }) != addresses {
            addressPicker.removeAllItems()
            for address in addresses {
                addressPicker.addItem(withTitle: address)
                addressPicker.lastItem?.representedObject = address
            }
            addressPicker.selectItem(at: previous.flatMap { addresses.firstIndex(of: $0) } ?? 0)
        }
        addressPicker.isEnabled = !addresses.isEmpty
        copyButton.isEnabled = selectedAddress != nil
        browserButton.isEnabled = selectedAddress != nil
        if previous != selectedAddress { addressChanged() }
        copyButton.title = Date() < copiedUntil ? L("Copied") : L("Copy address")
    }

    @objc private func addressChanged() {
        copiedUntil = .distantPast
        copyButton.title = L("Copy address")
        addressPicker.toolTip = selectedAddress
    }

    // An interface can disappear between a poll and a click. Never substitute another address.
    func currentAddress() -> String? {
        guard let address = selectedAddress, !busy else { return nil }
        refresh()
        return selectedAddress == address ? address : nil
    }

    @objc private func copyAddress() {
        guard let address = currentAddress() else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(address, forType: .string) {
            copiedUntil = Date().addingTimeInterval(1.5)
            copyButton.title = L("Copied")
        }
    }
    @objc private func openBrowser() {
        guard let address = currentAddress(), let url = URL(string: address), url.scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }
    @objc private func openViewer() {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Applications/VelaConnect.app")
        guard FileManager.default.fileExists(atPath: url.path) else { errorLabel.stringValue = L("Vela Connect is missing from this bundle. Rebuild the app."); return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, _ in }
    }
    @objc private func openCertificate() {
        guard FileManager.default.fileExists(atPath: files.certificateURL.path) else { errorLabel.stringValue = L("Enable the service first to generate a certificate."); return }
        NSWorkspace.shared.open(files.certificateURL)
        errorLabel.stringValue = L("Verify the certificate fingerprint in Keychain Access. Trust it only on controller devices you trust.")
    }
    @objc private func exportCertificate() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "Vela-Remote.crt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(contentsOf: files.certificateURL).write(to: url, options: .atomic); errorLabel.stringValue = L("Public certificate exported. It does not include the private key.") }
        catch { errorLabel.stringValue = L(error.localizedDescription) }
    }
    func reset() throws {
        try service?.resetCloudSettings()
        var config = RemoteConfiguration()
        config.generation = UUID().uuidString
        try files.save(config)
        refresh()
    }
}
