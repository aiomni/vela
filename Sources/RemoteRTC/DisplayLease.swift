import Darwin
import Foundation
import RemoteCore

/// The watchdog owns the clock. Neither a wall-clock correction nor rereading
/// the same file is evidence that the parent made progress.
struct DisplayLeaseMonitor {
    private var lastToken: Data?
    private var lastRenewal: TimeInterval
    private(set) var maximumInterval: TimeInterval = 0

    init(now: TimeInterval) { lastRenewal = now }

    mutating func expired(token: Data?, now: TimeInterval) -> Bool {
        let elapsed = now - lastRenewal
        maximumInterval = max(maximumInterval, elapsed)
        if let token, !token.isEmpty, token != lastToken {
            lastToken = token
            lastRenewal = now
            return false
        }
        return elapsed > 8
    }
}

@MainActor
enum DisplayLease {
    // Run independently of asynchronous service work, but never renew from a
    // background queue that could outlive an unresponsive main actor.
    static func start(url: URL, interval: Duration = .seconds(1),
                      active: @escaping @MainActor () -> Bool) -> Task<Void, Never> {
        Task {
            var sequence: UInt64 = 0
            while !Task.isCancelled, active() {
                sequence &+= 1
                try? Data(String(sequence).utf8).write(to: url, options: .atomic)
                do { try await Task.sleep(for: interval) } catch { break }
            }
        }
    }
}

/// A restarted host can outlive the old host's service lock. Keep the watchdog
/// and a new recovery mutually exclusive until the last readback and result write.
enum DisplayRecoveryLock {
    static func acquire(_ layout: URL, timeout: Duration = .seconds(20)) async throws -> Int32 {
        let deadline = ContinuousClock.now + timeout
        while true {
            try Task.checkCancellation()
            let fd = open(layout.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { throw RemoteError.message("Invalid display recovery record.") }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
            let busy = errno == EWOULDBLOCK
            close(fd)
            guard busy, ContinuousClock.now < deadline else {
                throw RemoteError.message("Physical display restoration is incomplete. Retrying.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
