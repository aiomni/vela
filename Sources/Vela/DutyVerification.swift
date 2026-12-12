import VelaLocalization
import AppKit
import IOKit.pwr_mgt
import LidServiceShared

func verifyDutyEngine() {
    for separator in [" ", "   ", "\t"] {
        for newline in ["\n", "\r\n"] {
            for (setting, expected) in [("0", false as Bool?), ("1", true), ("unknown", nil)] {
                let row = [separator + "SleepDisabled", setting].joined(separator: separator)
                let other = " standby 1"
                for fields in [[row, other], [other, row], [other]] {
                    let output = (["System-wide power settings:"] + fields).joined(separator: newline)
                    precondition(LidPmsetOutput.sleepDisabled(output) == (fields.contains(row) ? expected : false))
                    precondition(LidPmsetOutput.sleepDisabled(fields.joined(separator: newline)) == nil)
                }
            }
        }
    }
    func observation(_ seconds: TimeInterval, busy: String = "", battery: DutyBattery? = nil,
                     heat: DutyHeat = .nominal, held: Bool = false, mode: KeepAwakeMode? = nil,
                     lid: Bool = false, lidReady: Bool = true) -> DutyObservation {
        DutyObservation(now: 1_000 + seconds, busyAgents: busy,
                        battery: battery, heat: heat, assertionHeld: held,
                        assertionMode: mode, lidHeld: lid, lidAvailable: lidReady)
    }

    for source: DutySource in [.manual, .agent] {
        for mode: KeepAwakeMode in [.display, .system, .lid] {
            for floor in [5, 20, 50, 80] {
                for delta in [-1, 0, 1] {
                    for heat: DutyHeat in [.nominal, .fair, .serious, .critical] {
                        var policy = DutyEngine()
                        policy.batteryFloor = floor
                        let battery = DutyBattery(percent: floor + delta, onBattery: true)
                        let effects = policy.select(source, mode: mode, observation: observation(
                            0, busy: "Codex", battery: battery, heat: heat, held: true, mode: mode, lid: mode == .lid))
                        let context = "\(source), \(mode), floor \(floor), delta \(delta), \(heat)"
                        if delta <= 0 || heat == .critical {
                            precondition(effects.first == .release, context)
                            precondition(effects.contains(.restoreLid) == (mode == .lid), context)
                            precondition(!effects.contains(.enableLid) && !effects.contains(.acquire(mode)), context)
                            precondition(policy.phase == (delta <= 0 ? .lowBatteryStopped : .thermalPaused), context)
                        } else {
                            precondition(policy.phase.holdsAssertion && !effects.contains(.release), context)
                        }
                    }
                }
            }
        }
    }

    for grace in [1.0, 10, 60, 300, 600] {
        for mode: KeepAwakeMode in [.display, .system, .lid] {
            var policy = DutyEngine()
            policy.graceSeconds = grace
            let lid = mode == .lid
            _ = policy.select(.agent, mode: mode, observation: observation(0, busy: "Codex", held: true, mode: mode, lid: lid))
            precondition(policy.tick(observation(1, held: true, mode: mode, lid: lid)).isEmpty)
            precondition(policy.tick(observation(1 + grace - 0.01, held: true, mode: mode, lid: lid)).isEmpty)
            let stopped = policy.tick(observation(1 + grace, held: true, mode: mode, lid: lid))
            precondition(stopped == (lid ? [.release, .restoreLid] : [.release]) && policy.phase == .agentStandby,
                         "\(mode) grace \(grace)")
        }
    }

    for source: DutySource in [.manual, .agent] {
        var policy = DutyEngine()
        let work = source == .agent ? "Codex" : ""
        _ = policy.select(source, mode: .display, observation: observation(0, busy: work, held: true, mode: .display))
        _ = policy.tick(observation(1, busy: work, heat: .critical, held: true, mode: .display))
        _ = policy.tick(observation(2, busy: work, heat: .fair))
        precondition(policy.select(source, mode: .system, observation: observation(3, busy: work, heat: .fair)).isEmpty)
        precondition(policy.changeMode(.system, observation: observation(121.9, busy: work, heat: .fair)).isEmpty)
        precondition(policy.phase == .thermalPaused)
        precondition(policy.tick(observation(122, busy: work, heat: .fair)).contains(.acquire(.system)))
    }
    var gracePolicy = DutyEngine()
    _ = gracePolicy.select(.agent, mode: .display, observation: observation(0, busy: "Codex", held: true, mode: .display))
    _ = gracePolicy.tick(observation(1, held: true, mode: .display))
    let changed = gracePolicy.changeMode(.system, observation: observation(11, held: true, mode: .display))
    precondition(changed == [.release, .acquire(.system)] && gracePolicy.graceRemaining(at: 1_011) == 290)
    precondition(gracePolicy.changeMode(.system, observation: observation(300.9, held: true, mode: .system)).isEmpty)
    precondition(gracePolicy.tick(observation(301, held: true, mode: .system)) == [.release])
    var pendingLid = DutyEngine()
    precondition(pendingLid.select(.manual, mode: .lid, observation: observation(0)) == [.enableLid])
    precondition(pendingLid.changeMode(.system, observation: observation(1)) == [.acquire(.system)])
    precondition(pendingLid.tick(observation(2, held: true, mode: .system, lid: true)) == [.restoreLid])
    _ = pendingLid.tick(observation(3))
    _ = pendingLid.changeMode(.display, observation: observation(4))
    precondition(pendingLid.phase == .fault)
    precondition(pendingLid.changeMode(.system, observation: observation(5)).isEmpty && pendingLid.phase == .fault)

    var engine = DutyEngine()
    precondition(engine.select(.agent, mode: .system, observation: observation(0)).isEmpty)
    precondition(engine.phase == .agentStandby)
    precondition(engine.tick(observation(5, busy: "Codex")) == [.acquire(.system)])
    precondition(engine.phase == .agentActive)
    precondition(engine.tick(observation(10, held: true, mode: .system)).isEmpty)
    precondition(engine.phase == .grace)
    precondition(engine.tick(observation(250, held: true, mode: .system)).isEmpty)
    precondition(engine.tick(observation(300, busy: "Codex", held: true, mode: .system)).isEmpty)
    precondition(engine.phase == .agentActive)
    precondition(engine.tick(observation(305, held: true, mode: .system)).isEmpty)
    precondition(engine.tick(observation(606, held: true, mode: .system)) == [.release])
    precondition(engine.phase == .agentStandby)

    precondition(engine.select(.manual, mode: .display, observation: observation(700)) == [.acquire(.display)])
    let low = DutyBattery(percent: 20, onBattery: true)
    let effects = engine.tick(observation(705, battery: low, held: true, mode: .display))
    precondition(effects.first == .release && engine.phase == .lowBatteryStopped)
    precondition(engine.tick(observation(710)).isEmpty && engine.source == .off)

    _ = engine.select(.manual, mode: .system, observation: observation(800))
    let overheated = engine.tick(observation(801, heat: .critical, held: true, mode: .system))
    precondition(overheated.first == .release && engine.phase == .thermalPaused)
    precondition(engine.tick(observation(820, heat: .fair)).isEmpty)
    let cool = engine.tick(observation(941, heat: .fair))
    precondition(cool.contains(.acquire(.system)) && engine.phase == .manual)

    _ = engine.tick(observation(950, heat: .critical, held: true, mode: .system))
    precondition(engine.phase == .thermalPaused)
    precondition(engine.tick(observation(960, heat: .fair)).isEmpty)
    precondition(engine.tick(observation(1_050, heat: .serious)).isEmpty)
    precondition(engine.tick(observation(1_060, heat: .fair)).isEmpty)
    precondition(engine.tick(observation(1_179, heat: .fair)).isEmpty)
    precondition(engine.phase == .thermalPaused)
    precondition(engine.tick(observation(1_180, heat: .fair)).contains(.acquire(.system)))

    engine = DutyEngine()
    let lidStart = engine.select(.manual, mode: .lid, observation: observation(1_000))
    precondition(lidStart == [.enableLid])
    precondition(engine.tick(observation(1_001, lid: true)) == [.acquire(.lid)])
    let stopped = engine.select(.off, mode: .lid, observation: observation(1_002, held: true, mode: .lid, lid: true))
    precondition(stopped == [.release, .restoreLid])

    let switchMode = engine.select(.manual, mode: .display,
                                   observation: observation(1_005, held: true, mode: .lid, lid: true))
    precondition(switchMode == [.restoreLid, .release, .acquire(.display)])
    precondition(engine.tick(observation(1_006, held: true, mode: .lid)) == [.release, .acquire(.display)])

    precondition(engine.tick(observation(1_007, held: true, mode: .display)).isEmpty)
    precondition(engine.select(.manual, mode: .lid, observation: observation(1_010)) == [.enableLid])
    precondition(engine.tick(observation(1_011, lid: true)) == [.acquire(.lid)])
    let disconnected = engine.fail(L("Closed-lid recovery monitor failed"), observation: observation(1_012, held: true, mode: .lid))
    precondition(disconnected.first == .release && engine.phase == .fault)
    precondition(engine.tick(observation(1_013, lidReady: true)).isEmpty)

    _ = engine.select(.manual, mode: .lid, observation: observation(1_020))
    let simultaneous = engine.tick(observation(1_021, battery: low, heat: .critical,
                                               held: true, mode: .lid, lid: true))
    precondition(simultaneous.prefix(2) == [.release, .restoreLid])
    precondition(engine.phase == .lowBatteryStopped && engine.source == .off)

    _ = engine.select(.manual, mode: .lid, observation: observation(1_030))
    let heatStop = engine.tick(observation(1_031, heat: .critical, held: true, mode: .lid, lid: true))
    precondition(heatStop.prefix(2) == [.release, .restoreLid] && engine.phase == .thermalPaused)
    precondition(engine.tick(observation(1_032, heat: .fair)).isEmpty)
    let safeResume = engine.tick(observation(1_153, heat: .fair))
    precondition(safeResume.contains(.acquire(.system)) && !safeResume.contains(.enableLid))
    precondition(engine.effectiveMode == .system)

    precondition(engine.select(.agent, mode: .lid, observation: observation(1_200)).isEmpty)
    precondition(engine.tick(observation(1_201, busy: "Codex")) == [.enableLid])
    precondition(engine.tick(observation(1_202, busy: "Codex", lid: true)) == [.acquire(.lid)])
    precondition(engine.tick(observation(1_203, held: true, mode: .lid, lid: true)).isEmpty)
    let standby = engine.tick(observation(1_504, held: true, mode: .lid, lid: true))
    precondition(standby == [.release, .restoreLid] && engine.phase == .agentStandby)
    engine.finishLidSession()
    precondition(engine.tick(observation(1_505, busy: "Codex")) == [.acquire(.system)])

    _ = engine.select(.manual, mode: .display, observation: observation(1_100))
    _ = engine.tick(observation(1_101, held: true, mode: .display))
    precondition(engine.tick(observation(1_102)) == [.acquire(.display)])
    let failed = engine.tick(observation(1_103))
    precondition(engine.phase == .fault && failed.contains(.record("Fault: Unable to maintain the wake assertion")))
    print("PASS: DutyEngine agent grace, low battery, heat pause, lid ordering, assertion fault")
}

@MainActor
func verifyPowerModes() throws {
    let power = PowerController()
    for mode in [KeepAwakeMode.display, .system, .lid] {
        try power.enable(mode)
        guard let id = power.assertion else { preconditionFailure(L("Assertion not created")) }
        precondition(power.isActuallyHeld() && power.mode == mode)
        let values = IOPMAssertionCopyProperties(id)!.takeRetainedValue() as! [String: Any]
        precondition(values[kIOPMAssertionTypeKey as String] as? String == mode.assertionType as String)
        let displayID = power.displayAssertion
        if mode == .lid {
            guard let displayID else { preconditionFailure(L("Closed-lid mode did not create a display assertion")) }
            let displayValues = IOPMAssertionCopyProperties(displayID)!.takeRetainedValue() as! [String: Any]
            precondition(displayValues[kIOPMAssertionTypeKey as String] as? String ==
                         kIOPMAssertionTypePreventUserIdleDisplaySleep as String)
            try power.enable(mode)
            precondition(power.assertion == id && power.displayAssertion == displayID)
        } else { precondition(displayID == nil) }
        power.disable()
        precondition(IOPMAssertionCopyProperties(id) == nil)
        if let displayID { precondition(IOPMAssertionCopyProperties(displayID) == nil) }
    }
    try power.enable(.lid)
    let oldDisplayID = power.displayAssertion!
    try power.enable(.system)
    precondition(power.isActuallyHeld() && power.displayAssertion == nil)
    precondition(IOPMAssertionCopyProperties(oldDisplayID) == nil)
    power.disable()
    print("PASS: display/system assertions and both lid assertions exist, remain idempotent and release cleanly")
    try verifyKeepAwakeControls()
}

@MainActor
private func verifyKeepAwakeControls() throws {
    let suite = "Vela.keep-awake-controls.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    var battery = DutyBattery(percent: 100, onBattery: false)
    let delegate = AppDelegate(defaults: defaults, readWatchSafety: { (battery, .nominal) })
    defer {
        delegate.power.disable()
        delegate.pet?.hide()
        defaults.removePersistentDomain(forName: suite)
    }
    delegate.keepAwakeMode = .system
    delegate.wakeDuration = .unlimited
    delegate.idleTimer.setDuration(.unlimited, at: 0)
    let pet = try PetController(defaults: defaults)
    delegate.pet = pet
    pet.onToggle = { [weak delegate] in delegate?.toggle() }

    func observation(_ now: TimeInterval, busy: String = "") -> DutyObservation {
        DutyObservation(now: now, busyAgents: busy, battery: nil, heat: .nominal,
            assertionHeld: delegate.power.isActuallyHeld(), assertionMode: delegate.power.mode,
            lidHeld: false, lidAvailable: true)
    }

    func check(manual: Bool, agent: Bool, awake: Bool) {
        delegate.updateMenu()
        precondition(pet.powerButton.state == (manual ? .on : .off))
        precondition(pet.agentButton.state == (agent ? .on : .off))
        precondition(delegate.toggleItem.state == pet.powerButton.state && delegate.agentWatchItem.state == pet.agentButton.state)
        let title = manual ? L("Turn off keep-awake") : L("Turn on keep-awake")
        precondition(delegate.toggleItem.title == title && pet.powerButton.accessibilityLabel() == title)
        precondition(pet.view.isAwake == awake && delegate.power.isActuallyHeld() == awake)
    }

    delegate.applyDutyEffects(delegate.duty.select(.agent, mode: .system, observation: observation(0)))
    precondition(delegate.duty.phase == .agentStandby)
    check(manual: false, agent: true, awake: false)
    delegate.applyDutyEffects(delegate.duty.tick(observation(1, busy: "Codex")))
    precondition(delegate.duty.phase == .agentActive)
    check(manual: false, agent: true, awake: true)
    delegate.applyDutyEffects(delegate.duty.tick(observation(2)))
    precondition(delegate.duty.phase == .grace)
    check(manual: false, agent: true, awake: true)

    let agentAssertion = delegate.power.assertion
    pet.powerButton.performClick(nil)
    precondition(delegate.duty.source == .manual && delegate.power.assertion == agentAssertion)
    check(manual: true, agent: false, awake: true)
    pet.powerButton.performClick(nil)
    precondition(delegate.duty.source == .off)
    check(manual: false, agent: false, awake: false)
    print("PASS: Agent activity and grace keep the Mac awake with only Agent highlighted; manual keep-awake takes over on click")

    let menus = [delegate.durationItem, delegate.petDurationItem].map { item in
        verifyDurationMenuLabels(item)
        return item.submenu!
    }
    let presets = [30, 60, 120, 240, 480, 840, 1440].map(WakeDuration.minutes) + [.unlimited]
    for menu in menus {
        precondition(menu.items.compactMap { $0.representedObject as? WakeDuration } == presets)
        precondition(menu.items.allSatisfy { $0.state == .off })
    }
    delegate.setWakeDuration(.minutes(17))
    for (index, preset) in presets.enumerated() {
        let previous = delegate.power.assertion
        menus[index % 2].performActionForItem(at: index)
        check(manual: true, agent: false, awake: true)
        precondition(delegate.power.mode == .system && (previous == nil || delegate.power.assertion == previous))
        precondition(!delegate.physicalInput.isRunning && WakeDuration.load(from: defaults) == .minutes(17))
        for menu in menus {
            precondition(menu.items.filter { $0.state == .on } == [menu.items[index]])
        }
        let start = delegate.idleTimer.armedAt!
        precondition(!delegate.idleTimer.recordPhysicalInput(at: start + 10))
        precondition(delegate.idleTimer.remaining(at: start) == preset.interval)
        if let interval = preset.interval {
            precondition(abs(delegate.wakeDeadline!.timeIntervalSinceNow - interval) < 2)
        } else {
            precondition(delegate.wakeDeadline == nil && delegate.idleTimer.phase == .unlimited)
            delegate.refreshWakeCountdown(uptime: start + 90_000)
            precondition(delegate.power.isActuallyHeld())
        }
    }
    menus[1].performActionForItem(at: 0)
    let start = delegate.idleTimer.armedAt!
    delegate.setWakeDuration(.minutes(12))
    delegate.setIdleThreshold(IdleThreshold(minutes: 7))
    precondition(delegate.idleTimer.countdownStartedAt == start && !delegate.physicalInput.isRunning)
    delegate.refreshWakeCountdown(uptime: start + 1799)
    precondition(delegate.power.isActuallyHeld())
    delegate.refreshWakeCountdown(uptime: start + 1800)
    check(manual: false, agent: false, awake: false)
    precondition(delegate.wakeDeadline == nil && delegate.idleTimer.preset == nil)
    precondition(menus.allSatisfy { $0.items.allSatisfy { $0.state == .off } })
    precondition(delegate.idleTimer.interval == 12 * 60 && delegate.idleTimer.threshold.minutes == 7)
    print("PASS: both duration menus start and retime manual keep-awake, preserve defaults and expire on schedule")

    battery = DutyBattery(percent: delegate.duty.batteryFloor, onBattery: true)
    menus[0].performActionForItem(at: 0)
    check(manual: false, agent: false, awake: false)
    precondition(delegate.duty.phase == .lowBatteryStopped && delegate.idleTimer.preset == nil)
    precondition(delegate.wakeDeadline == nil && !delegate.physicalInput.isRunning)
    print("PASS: starting a preset at the battery floor releases the assertion and cancels the countdown")
}

@MainActor
func verifyDurationMenuLabels(_ item: NSMenuItem) {
    precondition(item.title == L("Keep awake for"))
    let labels = item.submenu!.items.map(\.title)
    precondition(labels == [L("{0} minutes", "30"), L("1 hour"), L("{0} hours", "2"), L("{0} hours", "4"),
                            L("{0} hours", "8"), L("{0} hours", "14"), L("{0} hours", "24"), L("Indefinitely")])
}
