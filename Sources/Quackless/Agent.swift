import CoreAudio
import Foundation
import os
import QuacklessCore
import ServiceManagement

/// Compares what should be running with what is, whenever the audio setup changes. Main queue only.
final class Agent {
    static let version = "0.1.0"
    private let log = Logger(subsystem: "io.github.yosofbadr.quackless", category: "agent")
    /// Called on the main queue after every check, whether or not anything changed.
    var onUpdate: (() -> Void)?
    private let configURL: URL
    private var config: Config
    private let engine = ReplayEngine()
    private var hold = CallHold()
    private var processes: [AudioProcess] = []
    private var callers: [AudioProcess] = []
    private var error: String?
    private var retryAfter: TimeInterval = 0
    private var failures = 0
    private var startWait = StartWait()
    private var checkedAt: TimeInterval = 0
    private var reported = (skips: UInt32(0), gaps: UInt32(0))
    private var asking = false
    private var pending = false
    private var watched: Set<AudioObjectID> = []
    private var timer: DispatchSourceTimer?

    init(directory: URL) {
        configURL = directory.appendingPathComponent("config.json")
        config = (try? JSONDecoder().decode(Config.self, from: Data(contentsOf: configURL))) ?? Config()
    }

    func start() {
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice,
                         kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices] {
            listen(HAL.system, selector)
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in self?.checkHealth(); self?.reconcile() }
        timer.resume()
        self.timer = timer
        reconcile()
    }

    func stop() { engine.stop() }

    func handle(_ request: Request) -> Status {
        // Listeners and the timer keep the state current, so reading it needs no new scan.
        guard request != Request() else { return status() }
        let next = request.apply(to: config)
        if next != config {
            config = next
            retryAfter = 0
            failures = 0
            do {
                try JSONEncoder().encode(config).write(to: configURL, options: .atomic)
            } catch {
                log.error("Saving settings failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        if let openAtLogin = request.openAtLogin { setOpenAtLogin(openAtLogin) }
        if request.mode != nil, config.mode != .off { askForPermission() }
        reconcile()
        return status()
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            log.error("Changing the login item failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func status() -> Status {
        Status(version: Self.version, mode: config.mode, micLock: config.micLock,
               menuIcon: config.menuIcon, openAtLogin: SMAppService.mainApp.status == .enabled,
               permission: PrivateAPI.permission(), protecting: engine.target != nil,
               callApps: Array(Set(callers.map(\.bundleID))).sorted(),
               output: HAL.name(HAL.defaultDevice(input: false)), input: HAL.name(HAL.defaultDevice(input: true)),
               skips: Int(engine.dropouts.skips), gaps: Int(engine.dropouts.gaps), error: error)
    }

    private func askForPermission() {
        guard !asking, PrivateAPI.permission() == .undecided else { return }
        asking = true
        PrivateAPI.requestPermission { [weak self] _ in
            DispatchQueue.main.async { self?.asking = false; self?.reconcile() }
        }
    }

    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        var address = HAL.address(selector)
        AudioObjectAddPropertyListenerBlock(object, &address, .main) { [weak self] _, _ in self?.changed() }
    }

    /// Device switches arrive as bursts of notifications; handle each burst once.
    private func changed() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.pending = false
            self?.reconcile()
        }
    }

    private func logDropouts() {
        guard let rate = engine.target?.sampleRate, rate > 0 else { return }
        let meter = engine.dropouts
        if meter.skips != reported.skips {
            log.notice("Skipped audio: \(meter.skips) so far, last \(meter.lastSkipFrames / rate * 1000, format: .fixed(precision: 0)) ms")
        }
        if meter.gaps != reported.gaps {
            log.notice("Gap in app audio: \(meter.gaps) so far, last \(Double(meter.lastGapFrames) / rate * 1000, format: .fixed(precision: 0)) ms")
        }
        reported = (meter.skips, meter.gaps)
    }

    private func checkHealth() {
        logDropouts()
        guard let target = engine.target else { return }
        guard engine.hasStarted else {
            let appIsPlaying = processes.contains {
                !target.excluded.contains($0.objectID) && HAL.isPlaying($0.objectID, on: target.device)
            }
            if startWait.hasFailed(appIsPlaying: appIsPlaying, now: now()) {
                fail("Audio did not start, so protection was paused")
            }
            return
        }
        // After a busy spell two checks can run back to back, too close together to see audio move.
        guard now() - checkedAt > 1 else { return }
        checkedAt = now()
        if engine.isFlowing() { failures = 0 } else { fail("Audio stopped flowing, so protection was paused") }
    }

    private func fail(_ message: String) {
        engine.stop()
        error = message
        retryAfter = now() + CallPolicy.retryDelay(failures: failures)
        failures += 1
        log.error("\(message, privacy: .public)")
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func reconcile() {
        defer { onUpdate?() }
        processes = HAL.processes(known: processes)
        let current = Set(processes.map(\.objectID))
        for id in current.subtracting(watched) { listen(id, kAudioProcessPropertyIsRunningInput) }
        watched = current

        lockMicrophone()

        callers = CallPolicy.callers(in: processes, ownPID: getpid(),
                                     ignored: CallPolicy.defaultIgnored + config.ignoredApps)
        let wanted = hold.shouldProtect(mode: config.mode, inCall: !callers.isEmpty, now: now())
        // Without permission macOS hands over silence while still muting the apps, so never start.
        guard wanted, PrivateAPI.permission() == .granted, let device = HAL.defaultDevice(input: false) else {
            if engine.target != nil { log.info("Protection off") }
            engine.stop()
            engine.resetDropouts()
            reported = (0, 0)
            if !wanted { error = nil }
            return
        }
        guard now() >= retryAfter else { return }

        // During the grace period keep the previous exclusions instead of rebuilding.
        var excluded = callers.map(\.objectID)
        if excluded.isEmpty, config.mode == .calls, let previous = engine.target {
            excluded = previous.excluded.filter { current.contains($0) }
        }
        guard let own = processes.first(where: { $0.pid == getpid() })?.objectID else {
            fail("macOS has not registered Quackless as an audio app yet")
            return
        }
        excluded = Array(Set(excluded + [own])).sorted()

        let target = ReplayEngine.Target(
            device: device,
            sampleRate: HAL.value(device, kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 0,
            excluded: excluded)
        guard target != engine.target else { return }
        if engine.update(target) {
            log.notice("Updated the call apps without restarting, \(self.callers.count) call process(es)")
            return
        }
        do {
            try engine.start(target)
            startWait = StartWait()
            checkedAt = now()
            error = nil
            log.notice("Protection on, \(self.callers.count) call process(es), \(target.sampleRate) Hz")
        } catch {
            fail("\(error)")
        }
    }

    private func lockMicrophone() {
        guard config.micLock, let input = HAL.defaultDevice(input: true), HAL.isBluetooth(input),
              let builtIn = HAL.builtInMicrophone() else { return }
        let status = HAL.setDefaultInput(builtIn)
        if status != noErr { log.error("Switching to the built-in microphone failed: \(status)") }
    }
}
