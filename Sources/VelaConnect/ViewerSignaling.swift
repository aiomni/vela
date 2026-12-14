import Foundation
import RemoteCore
import VelaLocalization

struct ViewerRequestError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

/// A request uses only the credentials and endpoint captured when it began.
/// Responses never have permission to close the viewer or change its token.
struct ViewerTransport {
    let http: URLSession?
    let lan: ViewerLANConnection?
    let cloudData: @Sendable (URLRequest) async throws -> Data
    let baseURL: URL?
    let token: String?
    let pair: CloudPair?
    let epoch: String?

    func request(_ path: String, body: Data? = nil, feedback: RemoteStreamReport? = nil) async throws -> Data {
        let data: Data
        let status: Int
        if let pair {
            guard let epoch else { throw RemoteError.message("Invalid cloud message.") }
            var frame = CloudFrame(epoch: epoch)
            let call = CloudCall(path: path, body: body, token: token,
                                 remembered: path == "device/resume" ? pair.remembered : nil, pollFeedback: feedback)
            try frame.seal(call, key: pair.key, reply: false)
            let reply = try await cloudData(pair.endpoint.request("request", bearer: pair.bearer, body: JSONEncoder().encode(frame)))
            let result = try JSONDecoder().decode(CloudFrame.self, from: reply)
            guard result.id == frame.id, result.epoch == epoch, result.time == frame.time else {
                throw RemoteError.message("Invalid cloud message.")
            }
            let response = try result.open(CloudReply.self, key: pair.key, reply: true)
            data = response.body
            status = response.status
        } else {
            guard let baseURL, let http = lan?.http ?? http else { throw RemoteError.message(L("Enter a remote address first.")) }
            var request = URLRequest(url: baseURL.appendingPathComponent("api/\(path)"))
            request.httpMethod = body == nil ? "GET" : "POST"
            if let body {
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            let (body, response) = try await http.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw RemoteError.message(L("Invalid remote response.")) }
            data = body
            status = http.statusCode
        }
        guard (200...299).contains(status) else {
            let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = pair != nil && status == 401
                ? "Cloud pairing expired. Pair again on the local network."
                : value?["error"] as? String ?? L("Request failed: {0}", String(status))
            throw ViewerRequestError(status: status, message: message)
        }
        return data
    }
}

@MainActor
final class ViewerSignaling {
    private let http: URLSession?
    var lan: ViewerLANConnection? { didSet { baseURL = lan?.endpoint.url } }
    private let cloudData: @Sendable (URLRequest) async throws -> Data
    var baseURL: URL?
    var cloudPair: CloudPair?
    var cloudEpoch: String?
    var token: String?
    private(set) var sessionID = UUID()
    private(set) var generation = UUID()
    private var logouts: [URL: (id: UUID, task: Task<Void, Never>)] = [:]

    init(http: URLSession? = nil, cloudData: @escaping @Sendable (URLRequest) async throws -> Data = { try await CloudHTTP.data($0) }) {
        self.http = http
        self.cloudData = cloudData
    }

    private var transport: ViewerTransport {
        ViewerTransport(http: http, lan: lan, cloudData: cloudData, baseURL: baseURL, token: token, pair: cloudPair, epoch: cloudEpoch)
    }

    func invalidatePeer() { generation = UUID() }

    /// Clear live credentials synchronously. Logout may still be in flight when
    /// a new login starts, and must always address the previous host.
    func endSession() -> ViewerTransport {
        let previous = transport
        sessionID = UUID()
        invalidatePeer()
        token = nil
        cloudPair = nil
        cloudEpoch = nil
        lan = nil
        baseURL = nil
        return previous
    }

    /// The host may reuse a session token when a device resumes. A fast click
    /// on the same Mac must not race logout and immediately lose the new session.
    private func destination(_ baseURL: URL?, _ pair: CloudPair?) -> URL? {
        if let pair { return pair.endpoint.url.appendingPathComponent(pair.endpoint.hostID.uuidString) }
        return baseURL
    }

    @discardableResult
    func logout(_ previous: ViewerTransport) -> Task<Void, Never>? {
        guard previous.token != nil, let destination = destination(previous.baseURL, previous.pair) else { return nil }
        let id = UUID()
        let pending = logouts[destination]?.task
        let task = Task { [weak self] in
            await pending?.value
            _ = try? await previous.request("logout", body: Data("{}".utf8))
            if self?.logouts[destination]?.id == id { self?.logouts[destination] = nil }
        }
        logouts[destination] = (id, task)
        return task
    }

    func waitForLogout(baseURL: URL? = nil, pair: CloudPair? = nil) async throws {
        let owner = generation
        if let destination = destination(baseURL, pair) { await logouts[destination]?.task.value }
        try requireCurrent(owner)
    }

    func requireCurrent(_ generation: UUID) throws {
        guard self.generation == generation, !Task.isCancelled else { throw CancellationError() }
    }

    func request(_ path: String, body: [String: Any]? = nil, feedback: RemoteStreamReport? = nil) async throws -> Data {
        let generation = generation
        let destination = transport
        try Task.checkCancellation()
        let result: Result<Data, Error>
        do {
            let payload = try body.map { try JSONSerialization.data(withJSONObject: $0) }
            result = .success(try await destination.request(path, body: payload, feedback: feedback))
        } catch {
            result = .failure(error)
        }
        try requireCurrent(generation)
        guard destination.token == token, destination.baseURL == baseURL,
              destination.pair?.endpoint == cloudPair?.endpoint, destination.pair?.key == cloudPair?.key,
              destination.epoch == cloudEpoch else {
            throw CancellationError()
        }
        return try result.get()
    }
}

/// A single cancellable task owns the delay and the entire asynchronous retry.
/// A transport recovery only supersedes an outstanding network interruption.
@MainActor
final class ViewerReconnect {
    enum Reason { case network, signaling, channel, codec }
    private var task: Task<Void, Never>?
    private var channelWait: Task<Void, Never>?
    private var revision = UUID()
    private(set) var pending: Reason?
    var active: Bool { task != nil }
    private(set) var running = false

    // A connected video transport does not guarantee that SCTP will open.
    func waitForChannels(delay: Duration = .seconds(10), timeout: @escaping @MainActor () -> Void) {
        guard channelWait == nil else { return }
        channelWait = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.channelWait = nil
            timeout()
        }
    }

    func cancelChannelWait() {
        channelWait?.cancel()
        channelWait = nil
    }

    func cancel() {
        cancelChannelWait()
        revision = UUID()
        task?.cancel()
        task = nil
        pending = nil
        running = false
    }

    func recovered() {
        guard pending == .network else { return }
        if running { pending = nil } else { cancel() }
    }

    func schedule(_ reason: Reason, delay: Duration = .seconds(3),
                  attempt: @escaping @MainActor () async -> Void) {
        if pending == nil || pending == .network { pending = reason }
        guard task == nil else { return }
        let revision = revision
        task = Task { [weak self] in
            guard let self else { return }
            while self.pending != nil {
                do { try await Task.sleep(for: delay) } catch { return }
                guard revision == self.revision, !Task.isCancelled else { return }
                self.pending = nil
                self.running = true
                await attempt()
                guard revision == self.revision, !Task.isCancelled else { return }
                self.running = false
            }
            self.task = nil
        }
    }
}
