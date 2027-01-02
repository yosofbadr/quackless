import CoreAudio
import Foundation
import os
import QuacklessCore
import ServiceManagement

/// Compares what should be running with what is, whenever the audio setup changes. Main queue only.
final class Agent {
    static let version = "0.2.4"
    private let log = Logger(subsystem: "io.github.yosofbadr.quackless", category: "agent")
    /// Called on the main queue after every check, whether or not anything changed.
    var onUpdate: (() -> Void)?
    private let configURL: URL
    private let pulse: AppPulse
    private var config: Config
    private let engine = ReplayEngine()
    private let perAppMixer = PerAppMixer()
    private let micGate = MicGateEngine()
    private var hold = CallHold()
    private var dictationGate = DictationGate()
    private var processes: [AudioProcess] = []
    private var callers: [AudioProcess] = []
    private var error: String?
    private var dictationError: String?
    private var preferredPhysicalMicUID: String?
    private var retryAfter: TimeInterval = 0
    private var failures = 0
    private var startWait = StartWait()
    private var checkedAt: TimeInterval = 0
    private var reported = (skips: UInt32(0), gaps: UInt32(0))
    private var asking = false
    private var askingMic = false
    private var pending = false
    private var watched: Set<AudioObjectID> = []
    private var watchedMicDevice: AudioObjectID = 0
    private var watchedOutputDevices: Set<AudioObjectID> = []
    private var lastStereoRestore: (device: AudioObjectID, at: TimeInterval)?
    private var timer: DispatchSourceTimer?
    private var dictationReleaseWork: DispatchWorkItem?
    private var trackedSessionFeatures: Set<String> = []
    private var lastTrackedAudioPermission: Permission?
    private var lastTrackedMicPermission: Permission?
    private var reportedAudioPermissionError: Permission?
    private var reportedMicPermissionError: Permission?
    private var reportedReplayErrorKind: String?
    private var reportedMixerErrorKind: String?
    private var reportedDictationErrorKind: String?

    init(directory: URL, pulse: AppPulse = .shared) {
        self.pulse = pulse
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

    func stop() {
        dictationReleaseWork?.cancel()
        dictationReleaseWork = nil
        perAppMixer.stopAll()
        engine.stop()
        micGate.stop()
        micGate.clearMute(on: HAL.device(forUID: HAL.virtualMicUID))
        restorePhysicalInputIfNeeded()
    }

    func handle(_ request: Request) -> Status {
        // Listeners and the timer keep the state current, so reading it needs no new scan.
        guard request != Request() else { return status() }
        var next = request.apply(to: config)

        if let outputUID = request.setOutput, let dev = HAL.device(forUID: outputUID) {
            _ = HAL.setDefaultOutput(dev)
        }
        if let inputUID = request.setInput, let dev = HAL.device(forUID: inputUID) {
            if HAL.isBluetooth(dev), next.micLock { next.micLock = false }
            if !HAL.isVirtualMic(dev) { preferredPhysicalMicUID = inputUID }
            if !(next.dictationMute && isMicDriverInstalled() && HAL.micPermission() == .granted) {
                _ = HAL.setDefaultInput(dev)
            }
        }
        if let volume = request.setOutputVolume, let out = HAL.defaultDevice(input: false) {
            HAL.setOutputVolume(volume, of: out)
            if volume > 0, HAL.isOutputMuted(out) == true { HAL.setOutputMuted(false, of: out) }
        }
        if let muted = request.setOutputMuted, let out = HAL.defaultDevice(input: false) {
            HAL.setOutputMuted(muted, of: out)
        }

        let previous = config
        if next != config {
            config = next
            retryAfter = 0
            failures = 0
            do {
                try JSONEncoder().encode(config).write(to: configURL, options: .atomic)
            } catch {
                log.error("Saving settings failed: \(error.localizedDescription, privacy: .public)")
            }
            if next.mode != previous.mode, next.mode != .off {
                pulse.track("feature_used", properties: ["feature": "anti_ducking"])
            }
            if next.micLock, !previous.micLock {
                pulse.track("feature_used", properties: ["feature": "mic_lock"])
            }
            if next.dictationMute, !previous.dictationMute {
                pulse.track("feature_used", properties: ["feature": "mute_dictation"])
            }
        }
        if let update = request.setAppVolume {
            let key = AppIdentity.normalize(update.app)
            if let entry = config.appVolumes[key] {
                perAppMixer.setGainIfRunning(entry.muted ? 0 : Float32(entry.volume), for: key)
                trackFeatureOncePerSession("per_app_volume")
                if !entry.muted, entry.volume > 1.0 {
                    trackFeatureOncePerSession("boost")
                }
            } else if update.volume != nil || update.muted != nil {
                trackFeatureOncePerSession("per_app_volume")
            }
            askForPermission()
        }
        if let openAtLogin = request.openAtLogin { setOpenAtLogin(openAtLogin) }
        if request.mode != nil, config.mode != .off { askForPermission() }
        if request.dictationMute == true { askForMicPermission() }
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
        let defaultOut = HAL.defaultDevice(input: false)
        let defaultIn = HAL.defaultDevice(input: true)
        return Status(
            version: Self.version, mode: config.mode, micLock: config.micLock,
            menuIcon: config.menuIcon, openAtLogin: SMAppService.mainApp.status == .enabled,
            permission: PrivateAPI.permission(), protecting: engine.target != nil,
            callApps: Array(Set(callers.map(\.bundleID))).sorted(),
            output: HAL.name(defaultOut), input: HAL.name(defaultIn),
            skips: Int(engine.dropouts.skips), gaps: Int(engine.dropouts.gaps), error: error,
            dictationMute: config.dictationMute, micDriverInstalled: isMicDriverInstalled(),
            micPermission: HAL.micPermission(),
            dictationMuting: micGate.target != nil && micGate.isMuted,
            dictationError: dictationError,
            dictationApps: config.dictationApps,
            outputVolume: defaultOut.flatMap(HAL.outputVolume(of:)),
            outputMuted: defaultOut.flatMap(HAL.isOutputMuted),
            apps: appAudioStates(),
            outputs: HAL.outputDevices(),
            inputs: HAL.inputDevices()
        )
    }

    var activePhysicalMicUID: String? {
        resolvePhysicalMic().flatMap(HAL.uid)
    }

    private func appAudioStates() -> [AppAudioState] {
        let grouped = AppIdentity.groupedProcesses(in: processes, ownPID: getpid())
        var keys = Set(config.appVolumes.keys)
        for (key, procs) in grouped where procs.contains(where: \.playingOutput) {
            keys.insert(key)
        }
        return keys.map { key in
            let playing = grouped[key]?.contains(where: \.playingOutput) ?? false
            let saved = config.appVolumes[key]
            return AppAudioState(
                bundleID: key,
                playing: playing,
                volume: saved?.volume ?? 1.0,
                muted: saved?.muted ?? false,
                custom: saved != nil
            )
        }.sorted { lhs, rhs in
            if lhs.playing != rhs.playing { return lhs.playing }
            return lhs.bundleID < rhs.bundleID
        }
    }

    private func askForPermission() {
        guard !asking, PrivateAPI.permission() == .undecided else { return }
        asking = true
        PrivateAPI.requestPermission { [weak self] _ in
            DispatchQueue.main.async { self?.asking = false; self?.reconcile() }
        }
    }

    private func askForMicPermission() {
        guard !askingMic, HAL.micPermission() == .undecided else { return }
        askingMic = true
        HAL.requestMicPermission { [weak self] _ in
            DispatchQueue.main.async { self?.askingMic = false; self?.reconcile() }
        }
    }

    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        var address = HAL.address(selector)
        AudioObjectAddPropertyListenerBlock(object, &address, .main) { [weak self] _, _ in self?.changed() }
    }

    private func listenProcess(_ id: AudioObjectID) {
        var inputAddress = HAL.address(kAudioProcessPropertyIsRunningInput)
        AudioObjectAddPropertyListenerBlock(id, &inputAddress, .main) { [weak self] _, _ in
            self?.processInputChanged(id)
        }
        var outputAddress = HAL.address(kAudioProcessPropertyIsRunningOutput)
        AudioObjectAddPropertyListenerBlock(id, &outputAddress, .main) { [weak self] _, _ in
            self?.changed()
        }
    }

    /// Bypasses the 50 ms debounce for dictation apps so call muting engages immediately.
    private func processInputChanged(_ id: AudioObjectID) {
        if config.dictationMute, let index = processes.firstIndex(where: { $0.objectID == id }),
           isDictationBundle(processes[index].bundleID) {
            let usesMic = (HAL.value(id, kAudioProcessPropertyIsRunningInput, default: UInt32(0)) ?? 0) != 0
            processes[index] = AudioProcess(objectID: id, pid: processes[index].pid,
                                            bundleID: processes[index].bundleID, usesMicrophone: usesMic,
                                            playingOutput: processes[index].playingOutput)
            if let micDevice = HAL.device(forUID: HAL.virtualMicUID) {
                updateDictationMute(micDevice: micDevice)
                onUpdate?()
            }
        }
        changed()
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

    func refreshTelemetryState() {
        trackPermissionStatusIfChanged()
    }

    private func trackFeatureOncePerSession(_ feature: String) {
        guard pulse.isTelemetryEnabled else { return }
        guard trackedSessionFeatures.insert(feature).inserted else { return }
        pulse.track("feature_used", properties: ["feature": feature])
    }

    private func reportDriverError(
        _ error: Error,
        kind: String,
        slot: ReferenceWritableKeyPath<Agent, String?>
    ) {
        guard self[keyPath: slot] != kind else { return }
        self[keyPath: slot] = kind
        pulse.track("driver_error", properties: ["error_kind": kind])
        pulse.captureError(error, context: "audio_driver", properties: ["error_kind": kind])
    }

    private func trackPermissionStatusIfChanged() {
        let audioPerm = PrivateAPI.permission()
        if pulse.isTelemetryEnabled, audioPerm != lastTrackedAudioPermission {
            lastTrackedAudioPermission = audioPerm
            pulse.track("permission_status", properties: [
                "granted": audioPerm == .granted ? "true" : "false",
                "kind": "audio_capture",
            ])
        }
        if config.mode != .off {
            if audioPerm == .denied, reportedAudioPermissionError != .denied {
                reportedAudioPermissionError = .denied
                pulse.captureError(
                    QuacklessPulseError.permissionDenied("audio_capture"),
                    context: "permission",
                    properties: ["kind": "audio_capture"]
                )
            } else if audioPerm == .unavailable, reportedAudioPermissionError != .unavailable {
                reportedAudioPermissionError = .unavailable
                pulse.captureError(
                    QuacklessPulseError.permissionUnavailable,
                    context: "permission",
                    properties: ["kind": "audio_capture"]
                )
            } else if audioPerm == .granted {
                reportedAudioPermissionError = nil
            }
        } else {
            reportedAudioPermissionError = nil
        }

        if config.dictationMute {
            let micPerm = HAL.micPermission()
            if pulse.isTelemetryEnabled, micPerm != lastTrackedMicPermission {
                lastTrackedMicPermission = micPerm
                pulse.track("permission_status", properties: [
                    "granted": micPerm == .granted ? "true" : "false",
                    "kind": "microphone",
                ])
            }
            if micPerm == .denied, reportedMicPermissionError != .denied {
                reportedMicPermissionError = .denied
                pulse.captureError(
                    QuacklessPulseError.permissionDenied("microphone"),
                    context: "permission",
                    properties: ["kind": "microphone"]
                )
            } else if micPerm == .granted {
                reportedMicPermissionError = nil
            }
        } else {
            reportedMicPermissionError = nil
        }
    }

    private func checkHealth() {
        logDropouts()
        guard let target = engine.target else { return }
        guard engine.hasStarted else {
            let appIsPlaying = processes.contains {
                !target.excluded.contains($0.objectID) && HAL.isPlaying($0.objectID, on: target.device)
            }
            if startWait.hasFailed(appIsPlaying: appIsPlaying, now: now()) {
                fail("Audio did not start, so protection was paused", errorKind: "replay_did_not_start")
            }
            return
        }
        // After a busy spell two checks can run back to back, too close together to see audio move.
        guard now() - checkedAt > 1 else { return }
        checkedAt = now()
        if engine.isFlowing() {
            failures = 0
        } else {
            fail("Audio stopped flowing, so protection was paused", errorKind: "replay_stopped_flowing")
        }
    }

    private func fail(_ message: String, underlyingError: Error? = nil, errorKind: String) {
        engine.stop()
        error = message
        retryAfter = now() + CallPolicy.retryDelay(failures: failures)
        failures += 1
        log.error("\(message, privacy: .public)")
        let reportedError = underlyingError ?? QuacklessPulseError.driverError(kind: errorKind, message: message)
        reportDriverError(reportedError, kind: errorKind, slot: \.reportedReplayErrorKind)
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func reconcile() {
        defer { onUpdate?() }
        trackPermissionStatusIfChanged()
        processes = HAL.processes(known: processes)
        let current = Set(processes.map(\.objectID))
        for id in current.subtracting(watched) { listenProcess(id) }
        watched = current

        let routingVirtualMic = reconcileMicGate()
        if !routingVirtualMic { lockMicrophone() }
        restoreBluetoothStereoIfNeeded()

        callers = CallPolicy.callers(in: processes, ownPID: getpid(),
                                     ignored: CallPolicy.defaultIgnored + config.ignoredApps + config.dictationApps)
        if routingVirtualMic, let micDevice = HAL.device(forUID: HAL.virtualMicUID) {
            checkCallersBypassingVirtualMic(micDevice: micDevice)
        }

        reconcilePerAppMixer()

        let wanted = hold.shouldProtect(mode: config.mode, inCall: !callers.isEmpty, now: now())
        // Without permission macOS hands over silence while still muting the apps, so never start.
        guard wanted, PrivateAPI.permission() == .granted, let device = HAL.defaultDevice(input: false) else {
            if engine.target != nil { log.info("Protection off") }
            engine.stop()
            engine.resetDropouts()
            reported = (0, 0)
            if !wanted {
                error = nil
                reportedReplayErrorKind = nil
            }
            return
        }
        guard now() >= retryAfter else { return }

        // During the grace period keep the previous exclusions instead of rebuilding.
        var excluded = callers.map(\.objectID)
        if excluded.isEmpty, config.mode == .calls, let previous = engine.target {
            excluded = previous.excluded.filter { current.contains($0) }
        }
        guard let own = processes.first(where: { $0.pid == getpid() })?.objectID else {
            fail("macOS has not registered Quackless as an audio app yet", errorKind: "audio_process_unregistered")
            return
        }
        // Exclude apps owned by PerAppMixer so they are never played twice.
        excluded = Array(Set(excluded + perAppMixer.tappedProcesses + [own])).sorted()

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
            reportedReplayErrorKind = nil
            log.notice("Protection on, \(self.callers.count) call process(es), \(target.sampleRate) Hz")
        } catch {
            fail("\(error)", underlyingError: error,
                 errorKind: PulseDiagnostics.driverErrorKind(for: error, fallback: "replay_start_failed"))
        }
    }

    private func reconcilePerAppMixer() {
        guard PrivateAPI.permission() == .granted, let device = HAL.defaultDevice(input: false) else {
            perAppMixer.stopAll()
            reportedMixerErrorKind = nil
            return
        }
        let grouped = AppIdentity.groupedProcesses(in: processes, ownPID: getpid())
        var desired: [PerAppMixer.Desired] = []
        for (bundleID, entry) in config.appVolumes where !entry.isDefault {
            guard let procs = grouped[bundleID], !procs.isEmpty else { continue }
            desired.append(PerAppMixer.Desired(
                bundleID: bundleID,
                processes: procs.map(\.objectID).sorted(),
                gain: entry.muted ? 0 : Float32(entry.volume)
            ))
        }
        let rate = HAL.value(device, kAudioDevicePropertyNominalSampleRate, default: Float64(48_000)) ?? 48_000
        if let mixerError = perAppMixer.sync(desired: desired, device: device, sampleRate: rate) {
            log.error("Per-app mixer error: \(String(describing: mixerError), privacy: .public)")
            let kind = PulseDiagnostics.driverErrorKind(for: mixerError, fallback: "per_app_mixer_error")
            reportDriverError(mixerError, kind: kind, slot: \.reportedMixerErrorKind)
        } else {
            reportedMixerErrorKind = nil
        }
    }

    private func isMicDriverInstalled() -> Bool {
        HAL.device(forUID: HAL.virtualMicUID) != nil && HAL.device(forUID: HAL.virtualFeedUID) != nil
    }

    private func dictationPrefixes() -> [String] {
        DictationPolicy.defaultApps + config.dictationApps
    }

    private func isDictationBundle(_ bundleID: String) -> Bool {
        DictationPolicy.matches(bundleID, prefixes: dictationPrefixes())
    }

    private func resolvePhysicalMic() -> AudioObjectID? {
        if config.micLock { return HAL.builtInMicrophone() ?? HAL.firstPhysicalMicrophone() }
        if let uid = preferredPhysicalMicUID, let device = HAL.device(forUID: uid), !HAL.isVirtualMic(device) {
            return device
        }
        return HAL.builtInMicrophone() ?? HAL.firstPhysicalMicrophone()
    }

    private func restorePhysicalInputIfNeeded() {
        guard let current = HAL.defaultDevice(input: true), HAL.isVirtualMic(current),
              let physical = resolvePhysicalMic() else { return }
        let status = HAL.setDefaultInput(physical)
        if status != noErr { log.error("Restoring physical microphone failed: \(status)") }
    }

    /// Returns true when macOS Default Input is routed through Quackless Microphone.
    private func reconcileMicGate() -> Bool {
        let micDevice = HAL.device(forUID: HAL.virtualMicUID)
        let feedDevice = HAL.device(forUID: HAL.virtualFeedUID)
        if let micDevice, micDevice != watchedMicDevice {
            listen(micDevice, kAudioDevicePropertyDeviceIsRunningSomewhere)
            watchedMicDevice = micDevice
        } else if micDevice == nil {
            watchedMicDevice = 0
        }

        if let currentInput = HAL.defaultDevice(input: true), !HAL.isVirtualMic(currentInput) {
            if !(config.micLock && HAL.isBluetooth(currentInput)) {
                preferredPhysicalMicUID = HAL.uid(currentInput)
            }
        }

        guard config.dictationMute else {
            dictationReleaseWork?.cancel()
            dictationReleaseWork = nil
            micGate.stop()
            micGate.clearMute(on: micDevice)
            dictationGate.reset()
            dictationError = nil
            reportedDictationErrorKind = nil
            restorePhysicalInputIfNeeded()
            return false
        }

        guard let micDevice, let feedDevice else {
            micGate.stop()
            micGate.clearMute(on: nil)
            dictationGate.reset()
            dictationError = "Quackless Microphone driver is not installed"
            reportDriverError(
                QuacklessPulseError.driverError(kind: "mic_driver_missing", message: "Quackless Microphone driver is not installed"),
                kind: "mic_driver_missing",
                slot: \.reportedDictationErrorKind
            )
            return false
        }

        guard HAL.micPermission() == .granted else {
            micGate.stop()
            micGate.clearMute(on: micDevice)
            dictationGate.reset()
            dictationError = nil
            reportedDictationErrorKind = nil
            restorePhysicalInputIfNeeded()
            return false
        }

        guard let sourceMic = resolvePhysicalMic() else {
            micGate.stop()
            micGate.clearMute(on: micDevice)
            dictationGate.reset()
            dictationError = "No physical microphone available"
            reportDriverError(
                QuacklessPulseError.driverError(kind: "no_physical_mic", message: "No physical microphone available"),
                kind: "no_physical_mic",
                slot: \.reportedDictationErrorKind
            )
            return false
        }

        if HAL.defaultDevice(input: true) != micDevice {
            let status = HAL.setDefaultInput(micDevice)
            if status != noErr {
                dictationError = "Switching default microphone failed (\(status))"
                reportDriverError(
                    HALError(step: "Switching default microphone", status: status),
                    kind: "default_input_switch_failed",
                    slot: \.reportedDictationErrorKind
                )
                return false
            }
        }

        updateDictationMute(micDevice: micDevice)

        // Only open the physical microphone when another app is listening to Quackless Microphone.
        guard HAL.isRunningSomewhere(micDevice) else {
            if micGate.target != nil {
                micGate.stop()
                log.info("Mic gate idle")
            }
            if dictationError == nil { reportedDictationErrorKind = nil }
            return true
        }

        let target = MicGateEngine.Target(
            source: sourceMic,
            feed: feedDevice,
            sampleRate: HAL.value(feedDevice, kAudioDevicePropertyNominalSampleRate, default: Float64(48_000)) ?? 48_000)
        if target != micGate.target {
            do {
                try micGate.start(target)
                dictationError = nil
                reportedDictationErrorKind = nil
                log.notice("Mic gate active, source=\(HAL.name(sourceMic) ?? "unknown", privacy: .public)")
            } catch {
                micGate.stop()
                dictationError = "\(error)"
                let kind = PulseDiagnostics.driverErrorKind(for: error, fallback: "mic_gate_error")
                reportDriverError(error, kind: kind, slot: \.reportedDictationErrorKind)
            }
        }
        return true
    }

    private func updateDictationMute(micDevice: AudioObjectID) {
        let active = DictationPolicy.activeApps(in: processes, ownPID: getpid(), apps: dictationPrefixes())
        let usingVirtualMic = active.contains { HAL.inputDevices(of: $0.objectID).contains(micDevice) }
        if usingVirtualMic {
            dictationReleaseWork?.cancel()
            dictationReleaseWork = nil
            dictationGate.reset()
            micGate.setMuted(false, on: micDevice)
            dictationError = "Set your dictation app to use your Mac microphone, not Quackless Microphone"
            return
        }
        if dictationError?.contains("dictation app") == true || dictationError?.contains("driver") == true {
            dictationError = nil
        }
        let muted = dictationGate.shouldMute(dictating: !active.isEmpty, now: now())
        micGate.setMuted(muted, on: micDevice)
        if !active.isEmpty {
            dictationReleaseWork?.cancel()
            dictationReleaseWork = nil
        } else if muted, dictationReleaseWork == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.dictationReleaseWork = nil
                if let mic = HAL.device(forUID: HAL.virtualMicUID) {
                    self.updateDictationMute(micDevice: mic)
                    self.onUpdate?()
                }
            }
            dictationReleaseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + dictationGate.releaseHold + 0.01, execute: work)
        }
    }

    /// Warns when an active call app is reading a physical mic directly instead of Quackless Microphone.
    private func checkCallersBypassingVirtualMic(micDevice: AudioObjectID) {
        let bypassing = callers.filter { caller in
            let inputs = HAL.inputDevices(of: caller.objectID)
            return !inputs.isEmpty && !inputs.contains(micDevice)
        }
        if let first = bypassing.first {
            let label = first.bundleID.split(separator: ".").last.map(String.init) ?? "Your call app"
            dictationError = "Switch \(label) to Quackless Microphone"
        } else if dictationError?.hasPrefix("Switch ") == true || dictationError?.contains("driver") == true {
            dictationError = nil
        }
    }

    private func lockMicrophone() {
        guard config.micLock, let input = HAL.defaultDevice(input: true), HAL.isBluetooth(input),
              let builtIn = HAL.builtInMicrophone() else { return }
        let status = HAL.setDefaultInput(builtIn)
        if status != noErr { log.error("Switching to the built-in microphone failed: \(status)") }
    }

    /// Recovers Bluetooth outputs left in mono HFP/SCO (e.g. 16 kHz) when VoiceProcessingIO
    /// restores a stale physical format after a call ends.
    private func restoreBluetoothStereoIfNeeded() {
        guard let output = HAL.defaultDevice(input: false), HAL.isBluetooth(output) else { return }
        if watchedOutputDevices.insert(output).inserted {
            listen(output, kAudioDevicePropertyNominalSampleRate)
        }
        guard config.micLock else { return }
        let currentRate = HAL.value(output, kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 0
        guard let targetRate = BluetoothStereoPolicy.recoverySampleRate(
            currentRate: currentRate,
            availableMaxRates: HAL.availableNominalSampleRates(of: output)
        ) else { return }
        guard !HAL.isBluetoothMicRunning(for: output, processes: processes) else { return }
        let timestamp = now()
        if let last = lastStereoRestore, last.device == output, timestamp - last.at < 2 { return }
        lastStereoRestore = (output, timestamp)
        let status = HAL.setNominalSampleRate(targetRate, of: output)
        if status == noErr {
            log.notice("Restored Bluetooth output sample rate from \(currentRate) Hz to \(targetRate) Hz")
        } else {
            log.error("Restoring Bluetooth output sample rate to \(targetRate) Hz failed: \(status)")
        }
    }
}
