import AppKit
import RemoteCore
import Security
import VelaLocalization

private final class CertificateTrust: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    @MainActor private(set) var fingerprint: String?
    @MainActor private(set) var mismatch = false
    private let requiredPin: String?
    private let defaults: UserDefaults

    init(requiredPin: String?, defaults: UserDefaults) {
        self.requiredPin = requiredPin
        self.defaults = defaults
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let certificate = chain.first else {
            completionHandler(.performDefaultHandling, nil); return
        }
        let fingerprint = RemoteSecurity.hash(SecCertificateCopyData(certificate) as Data)
        let endpoint = "\(challenge.protectionSpace.host):\(challenge.protectionSpace.port)"
        let key = "remoteCertificate.\(endpoint)"
        // Even when pinned, validate the certificate's hostname and validity using the leaf as its explicit anchor.
        SecTrustSetAnchorCertificates(trust, [certificate] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        guard SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        Task { @MainActor in
            let saved = self.defaults.string(forKey: key)
            // Never offer a saved credential or an active session to a replacement
            // certificate, even if the user would approve it for a new login.
            if let expected = self.fingerprint ?? self.requiredPin {
                guard expected == fingerprint, saved == fingerprint else {
                    self.mismatch = true
                    completionHandler(.cancelAuthenticationChallenge, nil)
                    return
                }
            }
            if saved == fingerprint {
                self.fingerprint = fingerprint
                completionHandler(.useCredential, URLCredential(trust: trust))
                return
            }
            let alert = NSAlert()
            alert.messageText = saved == nil ? L("Confirm the remote computer's certificate") : L("The remote computer's certificate has changed")
            alert.informativeText = L("Address: {0}\n\nCompare this fingerprint with the one in Vela Settings on the host Mac.\n\nSHA-256: {1}\n\n{2}", "\(endpoint)", "\(fingerprint)", "\(saved == nil ? L("After confirmation, this certificate will be checked automatically next time.") : L("A network address or certificate update may cause this change. Cancel if the fingerprints do not match."))")
            alert.addButton(withTitle: L("Fingerprints match, continue"))
            alert.addButton(withTitle: L("Cancel"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                self.defaults.set(fingerprint, forKey: key)
                self.fingerprint = fingerprint
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else { completionHandler(.cancelAuthenticationChallenge, nil) }
        }
    }
}

enum ViewerQuickAccessError: LocalizedError {
    case expired, changedCertificate
    var errorDescription: String? {
        switch self {
        case .expired: L("Quick sign-in expired. Enter the password again.")
        case .changedCertificate: L("The certificate changed. Check the fingerprint and sign in again.")
        }
    }
}

struct ViewerLogin {
    let token: String
    let grant: ViewerGrant?
}

/// Each LAN login has a fresh TLS session. Keep this object alive through
/// logout, including when another login has already started.
final class ViewerLANConnection: @unchecked Sendable {
    let endpoint: ViewerEndpoint
    let http: URLSession
    private let trust: CertificateTrust
    private let requiredPin: String?

    init(_ endpoint: ViewerEndpoint, requiredPin: String? = nil, defaults: UserDefaults = .standard) {
        self.endpoint = endpoint
        self.requiredPin = requiredPin
        trust = CertificateTrust(requiredPin: requiredPin, defaults: defaults)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        http = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
    }

    deinit { http.finishTasksAndInvalidate() }

    @MainActor
    func authenticate(password: String?, remember: Bool, previous: ViewerGrant?,
                      progress: (_ account: String?) -> Void = { _ in }) async throws -> ViewerLogin {
        let (data, _) = try await request("authentication")
        guard let pin = trust.fingerprint else { throw ViewerQuickAccessError.changedCertificate }
        guard let auth = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mode = auth["mode"] as? String, ["customPassword", "macOSAccount"].contains(mode),
              let generation = auth["generation"] as? String else {
            throw RemoteError.message(L("The host's authentication method is invalid. Update Vela on the host Mac."))
        }
        let valid = previous.flatMap { $0.belongs(to: endpoint) && $0.fingerprint == pin ? $0 : nil }
        var body: [String: Any] = ["mode": mode, "generation": generation]
        let path: String
        if let password {
            progress(mode == "macOSAccount" ? auth["account"] as? String ?? "" : nil)
            path = "login"
            body["password"] = password
            if remember || valid != nil { body["rememberDevice"] = remember }
        } else {
            guard valid != nil, pin == requiredPin else { throw ViewerQuickAccessError.expired }
            path = "device/resume"
        }
        let result: (Data, HTTPURLResponse)
        do {
            result = try await request(path, body: body, grant: valid)
        } catch let error as ViewerRequestError where password == nil && [401, 404, 409].contains(error.status) {
            throw ViewerQuickAccessError.expired
        }
        guard let login = try JSONSerialization.jsonObject(with: result.0) as? [String: Any],
              let token = login["token"] as? String, !token.isEmpty else {
            throw RemoteError.message(L("Invalid login response."))
        }
        if password == nil { return ViewerLogin(token: token, grant: valid) }
        var grant: ViewerGrant?
        if remember, login["remembered"] as? Bool == true,
           let header = result.1.value(forHTTPHeaderField: "Set-Cookie"),
           let credential = RememberedBrowserCookie.read(header, port: endpoint.port) {
            grant = ViewerGrant(address: endpoint.address, fingerprint: pin, credential: credential,
                                expires: Date().addingTimeInterval(RememberedBrowsers.lifetime))
        }
        return ViewerLogin(token: token, grant: grant)
    }

    @MainActor
    func revoke(_ grant: ViewerGrant) async throws {
        guard grant.belongs(to: endpoint), requiredPin == grant.fingerprint else { throw ViewerQuickAccessError.expired }
        _ = try await request("device/forget", body: [:], grant: grant, timeout: 5)
    }

    @MainActor
    private func request(_ path: String, body: [String: Any]? = nil, grant: ViewerGrant? = nil,
                         timeout: TimeInterval = 20) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let url = endpoint.url.appendingPathComponent("api/" + path)
        var request = URLRequest(url: url, timeoutInterval: timeout)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(endpoint.url.absoluteString, forHTTPHeaderField: "Origin")
        }
        if let grant {
            guard ["login", "device/resume", "device/forget"].contains(path),
                  grant.belongs(to: endpoint), grant.fingerprint == (trust.fingerprint ?? requiredPin) else {
                throw ViewerQuickAccessError.expired
            }
            let cookie = RememberedBrowserCookie.name(port: endpoint.port) + "=" + grant.credential
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let result: (Data, URLResponse)
        do {
            result = try await http.data(for: request)
        } catch {
            if trust.mismatch { throw ViewerQuickAccessError.changedCertificate }
            throw error
        }
        try Task.checkCancellation()
        guard let response = result.1 as? HTTPURLResponse, response.url == url else {
            throw RemoteError.message(L("Invalid remote response."))
        }
        guard (200...299).contains(response.statusCode) else {
            let value = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any]
            let message = value?["error"] as? String ?? L("Request failed: {0}", String(response.statusCode))
            throw ViewerRequestError(status: response.statusCode, message: message)
        }
        return (result.0, response)
    }
}
