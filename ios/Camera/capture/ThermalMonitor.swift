import AVFoundation
import Foundation
import os

/**
 * Feeds `ThermalPolicy` from the two things iOS reports about heat: the camera's own `systemPressureState` (observed on
 * the active lens' device, so it follows a lens switch) and `ProcessInfo.thermalState`, and ticks it once a second
 * while the phone is warm (the cool-down and the recording grace are timed). Main actor: the KVO and notification
 * callbacks hop to it.
 */
@MainActor
final class ThermalMonitor {
    private static let log = Logger(subsystem: "app.rawboy", category: "RawBoyCamera")

    private(set) var policy = ThermalPolicy()
    /** Set by the owner: a video is being recorded (the rules finish it when it gets too hot). */
    var recording = false
    /** Called when the level, and so the actions, changed, and for every event. */
    var onChange: ((ThermalActions, [ThermalEvent]) -> Void)?
    /** The clock, replaceable in tests. */
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private var device: AVCaptureDevice?
    private var pressureObservation: NSKeyValueObservation?
    private var thermalObserver: NSObjectProtocol?
    private var ticker: Task<Void, Never>?
    private var thermal = ThermalLevel.nominal
    private var pressure = ThermalLevel.nominal
    private var cameraStrain = false
    /** The camera pressure as iOS reported it (level and factors), for the log. */
    private var pressureDetail = "none"
    private var lastLogged = ""
    private var lastActions = ThermalActions()
    /**
     * Between `start()` and `stop()`. A KVO reading queued onto the main actor just before `stop()` arrives after it:
     * without this, its `update()` would start the ticker again and report levels nobody is watching.
     */
    private var running = false

    deinit {
        if let thermalObserver { NotificationCenter.default.removeObserver(thermalObserver) }
    }

    func start() {
        guard thermalObserver == nil else { return }
        running = true
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.readThermal() }
        }
        readThermal()
    }

    /**
     * Stops watching and ticking, and emits nothing. It must not call `update()`: the faked nominal readings would only
     * start the cool-down, whose ticker then runs on after the stop and reports a "cooled" nobody measured (and the next
     * `start()` raises the level again). The policy starts over, since its cool-down and recording-grace timers mean
     * nothing across a background period; the next `start()` reads the real state and reports it. `lastActions` stays,
     * so the owner still hears about the change if the phone has cooled down meanwhile.
     */
    func stop() {
        running = false
        if let thermalObserver { NotificationCenter.default.removeObserver(thermalObserver) }
        thermalObserver = nil
        pressureObservation = nil
        device = nil
        ticker?.cancel()
        ticker = nil
        thermal = .nominal
        pressure = .nominal
        cameraStrain = false
        pressureDetail = "none"
        lastLogged = ""
        policy = ThermalPolicy()
    }

    /** Watches [device]'s system pressure (nil: none). Called again when a lens switch changes the device. */
    func attach(device newDevice: AVCaptureDevice?) {
        guard newDevice !== device else { return }
        device = newDevice
        pressureObservation = newDevice?.observe(\.systemPressureState, options: [.initial, .new]) { [weak self] d, _ in
            let state = d.systemPressureState
            let level = Self.level(of: state)
            let strain = Self.level(of: state.level) >= .serious
            let detail = "\(state.level.rawValue) factors \(Self.names(of: state.factors))"
            Task { @MainActor [weak self] in
                // Queued before a stop: dropped, so the reading `stop()` reset doesn't come back stale.
                guard let self, self.running else { return }
                self.pressureDetail = detail
                self.feed(pressure: level, cameraStrain: strain)
            }
        }
        if newDevice == nil {
            pressureDetail = "none"
            feed(pressure: .nominal, cameraStrain: false)
        }
    }

    /** The two readings arrive here (also what tests call). */
    func feed(thermal: ThermalLevel? = nil, pressure: ThermalLevel? = nil, cameraStrain: Bool? = nil) {
        if let cameraStrain { self.cameraStrain = cameraStrain }
        if let thermal { self.thermal = thermal }
        if let pressure { self.pressure = pressure }
        update()
    }

    #if DEBUG
    /**
     * Debug builds only: a heat level forced on top of the real readings (the hotter one wins), so the reactions can be
     * tried without heating the phone. Set from Settings › Debug or at launch with the environment variable
     * `RAWBOY_FAKE_THERMAL=fair|serious|critical|shutdown`. It goes through the same policy as a real reading.
     */
    var fakeLevel: ThermalLevel? = ThermalMonitor.launchFakeLevel {
        didSet { update() }
    }

    static let launchFakeLevel: ThermalLevel? = {
        switch ProcessInfo.processInfo.environment["RAWBOY_FAKE_THERMAL"]?.lowercased() {
        case "fair": .fair
        case "serious": .serious
        case "critical": .critical
        case "shutdown": .shutdown
        default: nil
        }
    }()
    #endif

    /** Re-evaluates now, e.g. after `recording` changed. */
    func update() {
        // Stopped: readings still arriving (KVO hops, the debug fake level) are kept for the next start, not acted on.
        guard running else { return }
        var thermal = self.thermal
        #if DEBUG
        if let fakeLevel { thermal = max(thermal, fakeLevel) }
        #endif
        policy.set(thermal: thermal, pressure: pressure, cameraStrain: cameraStrain)
        let events = policy.evaluate(now: clock(), recording: recording)
        let actions = policy.actions
        // One line per change of a source or of the level: says afterwards what put a heat warning on the screen.
        var line = "heat: level \(policy.level), thermalState \(self.thermal), camera pressure \(pressureDetail)"
        #if DEBUG
        if let fakeLevel { line += ", fake \(fakeLevel)" }
        #endif
        if line != lastLogged {
            lastLogged = line
            Self.log.notice("\(line, privacy: .public)")
        }
        if actions != lastActions || !events.isEmpty {
            lastActions = actions
            onChange?(actions, events)
        }
        if policy.needsTicks {
            if ticker == nil {
                ticker = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(1))
                        guard let self, !Task.isCancelled else { return }
                        self.update()
                        if !self.policy.needsTicks {
                            self.ticker = nil
                            return
                        }
                    }
                }
            }
        }
    }

    private func readThermal() {
        feed(thermal: Self.level(of: ProcessInfo.processInfo.thermalState))
    }

    nonisolated static func level(of state: ProcessInfo.ThermalState) -> ThermalLevel {
        switch state {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .serious
        }
    }

    nonisolated static func level(of state: AVCaptureDevice.SystemPressureState) -> ThermalLevel {
        level(of: state.level).asHeat(factors: state.factors.rawValue)
    }

    nonisolated static func names(of factors: AVCaptureDevice.SystemPressureState.Factors) -> String {
        let known: [(AVCaptureDevice.SystemPressureState.Factors, String)] = [
            (.systemTemperature, "systemTemperature"), (.peakPower, "peakPower"),
            (.depthModuleTemperature, "depthModuleTemperature"), (.cameraTemperature, "cameraTemperature"),
            (.init(rawValue: 1 << 4), "batteryStress"), // the SDK names it from iOS 27 only
        ]
        let names = known.filter { factors.contains($0.0) }.map(\.1).joined(separator: "+")
        return "\(names.isEmpty ? "none" : names) (\(factors.rawValue))"
    }

    nonisolated static func level(of level: AVCaptureDevice.SystemPressureState.Level) -> ThermalLevel {
        switch level {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        case .shutdown: .shutdown
        default: .serious
        }
    }
}
