import Foundation

struct IdleThreshold: Equatable {
    static let preferenceKey = "idleThresholdMinutes"
    static let defaultValue = IdleThreshold(minutes: 4)
    let minutes: Int

    init(minutes: Int) { self.minutes = min(1440, max(0, minutes)) }

    static func load(from defaults: UserDefaults) -> IdleThreshold {
        guard let saved = defaults.object(forKey: preferenceKey) as? Int,
              (0...1440).contains(saved) else { return .defaultValue }
        return IdleThreshold(minutes: saved)
    }

    func save(to defaults: UserDefaults) {
        if self == .defaultValue { defaults.removeObject(forKey: Self.preferenceKey) }
        else { defaults.set(minutes, forKey: Self.preferenceKey) }
    }

    var interval: TimeInterval { TimeInterval(minutes) * 60 }
}

/// The saved duration measures continuous inactivity. Menu presets count from
/// selection instead. Both use uptime so clock adjustments cannot change them.
struct IdleWakeTimer {
    enum Phase { case off, waiting, counting, unlimited }

    var duration: WakeDuration
    var threshold: IdleThreshold
    private(set) var preset: WakeDuration?
    private(set) var armedAt: TimeInterval?
    private(set) var lastPhysicalInputAt: TimeInterval?
    private(set) var countdownStartedAt: TimeInterval?

    var interval: TimeInterval? { (preset ?? duration).interval }
    var usesIdleCountdown: Bool { preset == nil && duration.interval != nil }

    var phase: Phase {
        guard armedAt != nil else { return .off }
        if interval == nil { return .unlimited }
        return countdownStartedAt == nil ? .waiting : .counting
    }

    mutating func arm(at uptime: TimeInterval, preset: WakeDuration? = nil) {
        self.preset = preset
        armedAt = uptime
        lastPhysicalInputAt = uptime
        countdownStartedAt = preset?.interval == nil ? nil : uptime
    }

    mutating func disarm() {
        preset = nil
        armedAt = nil
        lastPhysicalInputAt = nil
        countdownStartedAt = nil
    }

    /// Returns true when physical input cancels an active countdown.
    @discardableResult mutating func recordPhysicalInput(at uptime: TimeInterval) -> Bool {
        guard preset == nil, let armedAt, uptime >= armedAt,
              uptime >= (lastPhysicalInputAt ?? armedAt) else { return false }
        let wasCounting = countdownStartedAt != nil
        lastPhysicalInputAt = uptime
        countdownStartedAt = nil
        return wasCounting
    }

    /// Returns true once the current countdown has elapsed.
    mutating func tick(at uptime: TimeInterval) -> Bool {
        guard let armedAt, let interval else { return false }
        if countdownStartedAt == nil {
            let lastInput = max(armedAt, lastPhysicalInputAt ?? armedAt)
            guard uptime - lastInput >= threshold.interval else { return false }
            countdownStartedAt = lastInput + threshold.interval
        }
        return uptime - countdownStartedAt! >= interval
    }

    mutating func setDuration(_ value: WakeDuration, at uptime: TimeInterval) {
        duration = value
        guard preset == nil else { return }
        if countdownStartedAt != nil { countdownStartedAt = value.interval == nil ? nil : uptime }
    }

    mutating func setThreshold(_ value: IdleThreshold) { threshold = value }

    mutating func resumeCountdown(remaining: TimeInterval, at uptime: TimeInterval) {
        guard preset == nil, armedAt != nil, let duration = duration.interval else { return }
        countdownStartedAt = uptime - max(0, duration - max(0, remaining))
    }

    func remaining(at uptime: TimeInterval) -> TimeInterval? {
        guard let interval, let countdownStartedAt else { return nil }
        return max(0, interval - (uptime - countdownStartedAt))
    }
}
