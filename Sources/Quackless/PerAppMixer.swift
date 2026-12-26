import CoreAudio
import Foundation
import QuacklessCore

/// Manages independent CoreAudio process taps for apps with custom volume, mute, or boost.
/// Dragging a slider updates a lock-free gain pointer on the audio thread without rebuilding the tap.
final class PerAppMixer {
    struct Desired: Equatable {
        let bundleID: String
        let processes: [AudioObjectID]
        let gain: Float32
    }

    private final class AppTap {
        let bundleID: String
        let device: AudioObjectID
        let sampleRate: Float64
        private(set) var processes: [AudioObjectID]
        private var tap = AudioObjectID(0)
        private var description: CATapDescription?
        private var aggregate = AudioObjectID(0)
        private var ioProc: AudioDeviceIOProcID?
        private let targetGain = UnsafeMutablePointer<Float32>.allocate(capacity: 1)
        private let ramp = UnsafeMutablePointer<VolumeRamp>.allocate(capacity: 1)

        init(bundleID: String, device: AudioObjectID, sampleRate: Float64,
             processes: [AudioObjectID], initialGain: Float32) throws {
            self.bundleID = bundleID
            self.device = device
            self.sampleRate = sampleRate
            self.processes = processes
            targetGain.initialize(to: initialGain)
            ramp.initialize(to: VolumeRamp(sampleRate: sampleRate > 0 ? sampleRate : 48_000,
                                           initialGain: initialGain))
            do { try build() } catch { stop(); throw error }
        }

        deinit {
            stop()
            targetGain.deallocate()
            ramp.deallocate()
        }

        func setGain(_ gain: Float32) {
            targetGain.pointee = gain
        }

        func updateProcesses(_ next: [AudioObjectID]) -> Bool {
            guard next != processes else { return true }
            guard let description else { return false }
            description.processes = next
            var address = HAL.address(kAudioTapPropertyDescription)
            var reference = description
            let status = withUnsafeMutablePointer(to: &reference) {
                AudioObjectSetPropertyData(tap, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
            }
            guard status == noErr else { return false }
            processes = next
            return true
        }

        private func build() throws {
            guard let deviceUID = HAL.uid(device) else {
                throw HALError(step: "Reading output device", status: -1)
            }
            let description = CATapDescription(stereoMixdownOfProcesses: processes)
            description.name = "Quackless-\(bundleID)"
            description.isPrivate = true
            description.muteBehavior = .mutedWhenTapped
            try check(AudioHardwareCreateProcessTap(description, &tap), "Creating app audio tap")
            self.description = description

            let settings: [String: Any] = [
                kAudioAggregateDeviceUIDKey: "quackless-app-\(UUID().uuidString)",
                kAudioAggregateDeviceNameKey: "Quackless App",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
                kAudioAggregateDeviceSubDeviceListKey: [
                    [kAudioSubDeviceUIDKey: deviceUID, kAudioSubDeviceInputChannelsKey: 0],
                ],
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true],
                ],
            ]
            try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate), "Creating app mixer device")

            let targetGain = targetGain
            let ramp = ramp
            try check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, nil) { _, input, _, output, _ in
                let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                let destination = UnsafeMutableAudioBufferListPointer(output)
                let tapIndex = max(0, source.count - 1)
                ChannelCopy.replay(from: source, firstInput: tapIndex, to: destination)
                ramp.pointee.apply(target: targetGain.pointee, to: destination)
            }, "Preparing app mixer")
            try check(AudioDeviceStart(aggregate, ioProc), "Starting app mixer")
        }

        func stop() {
            if aggregate != 0 {
                if let ioProc {
                    AudioDeviceStop(aggregate, ioProc)
                    AudioDeviceDestroyIOProcID(aggregate, ioProc)
                }
                AudioHardwareDestroyAggregateDevice(aggregate)
            }
            if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
            ioProc = nil
            aggregate = 0
            tap = 0
            description = nil
        }
    }

    private var taps: [String: AppTap] = [:]

    deinit { stopAll() }

    /// Process IDs currently owned by per-app taps so ReplayEngine excludes them to avoid double audio.
    var tappedProcesses: [AudioObjectID] {
        taps.values.flatMap(\.processes)
    }

    /// Updates gain for an already-tapped app immediately (no reconcile wait while dragging a slider).
    func setGainIfRunning(_ gain: Float32, for bundleID: String) {
        taps[bundleID]?.setGain(gain)
    }

    func sync(desired: [Desired], device: AudioObjectID, sampleRate: Float64) -> String? {
        let wantedByID = Dictionary(uniqueKeysWithValues: desired.map { ($0.bundleID, $0) })

        for bundleID in Array(taps.keys) where wantedByID[bundleID] == nil {
            taps.removeValue(forKey: bundleID)?.stop()
        }

        var firstError: String?
        for item in desired {
            guard !item.processes.isEmpty else {
                taps.removeValue(forKey: item.bundleID)?.stop()
                continue
            }
            if let existing = taps[item.bundleID],
               existing.device == device, existing.sampleRate == sampleRate,
               existing.updateProcesses(item.processes) {
                existing.setGain(item.gain)
                continue
            }
            taps.removeValue(forKey: item.bundleID)?.stop()
            do {
                taps[item.bundleID] = try AppTap(bundleID: item.bundleID, device: device,
                                                 sampleRate: sampleRate, processes: item.processes,
                                                 initialGain: item.gain)
            } catch {
                if firstError == nil { firstError = "\(error)" }
            }
        }
        return firstError
    }

    func stopAll() {
        for tap in taps.values { tap.stop() }
        taps.removeAll()
    }
}
