import CoreAudio
import Foundation
import QuacklessCore

/// Captures every app except the call, mutes the originals and replays them to the same device
/// from this process, which holds the ducking exemption. If this process dies, macOS unmutes them.
final class ReplayEngine {
    struct Target: Equatable {
        let device: AudioObjectID
        let sampleRate: Float64
        let excluded: [AudioObjectID]
    }

    private(set) var target: Target?
    private var tap = AudioObjectID(0)
    private var description: CATapDescription?
    private var aggregate = AudioObjectID(0)
    private var ioProc: AudioDeviceIOProcID?
    /// Written by the audio thread and only read elsewhere.
    private let meter = UnsafeMutablePointer<DropoutMeter>.allocate(capacity: 1)
    private var lastCycles: UInt64 = 0
    var dropouts: DropoutMeter { meter.pointee }

    init() { meter.initialize(to: DropoutMeter()) }
    deinit { stop(); meter.deallocate() }

    /// Changes which apps are left alone while the sound keeps playing. False means a full start is needed.
    func update(_ next: Target) -> Bool {
        guard let target, let description, target.device == next.device, target.sampleRate == next.sampleRate else { return false }
        description.processes = next.excluded
        var address = HAL.address(kAudioTapPropertyDescription)
        var reference = description
        let status = withUnsafeMutablePointer(to: &reference) {
            AudioObjectSetPropertyData(tap, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        }
        guard status == noErr else { return false }
        self.target = next
        return true
    }

    func start(_ target: Target) throws {
        stop()
        do { try build(target) } catch { stop(); throw error }
    }

    private func build(_ target: Target) throws {
        guard let deviceUID = HAL.string(target.device, kAudioDevicePropertyDeviceUID) else {
            throw HALError(step: "Reading the output device", status: -1)
        }
        self.target = target

        let description = CATapDescription(excludingProcesses: target.excluded, deviceUID: deviceUID, stream: 0)
        description.name = "Quackless"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        try check(AudioHardwareCreateProcessTap(description, &tap), "Creating the audio tap")
        self.description = description

        let settings: [String: Any] = [
            kAudioAggregateDeviceUIDKey: "quackless-\(UUID().uuidString)",
            kAudioAggregateDeviceNameKey: "Quackless",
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
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate), "Creating the replay device")

        try PrivateAPI.duck(target.device, level: 0.999)

        meter.pointee.restart()
        lastCycles = 0
        let meter = meter
        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, nil) { _, input, inputTime, output, _ in
            let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            // The tap is the last input; anything before it belongs to the device itself.
            let tapIndex = max(0, source.count - 1)
            ChannelCopy.replay(from: source, firstInput: tapIndex, to: UnsafeMutableAudioBufferListPointer(output))
            guard tapIndex < source.count else { return }
            let buffer = source[tapIndex]
            let channels = max(1, Int(buffer.mNumberChannels))
            let time = inputTime.pointee
            meter.pointee.cycle(
                sampleTime: time.mFlags.contains(.sampleTimeValid) ? time.mSampleTime : nil,
                samples: buffer.mData.map { UnsafePointer($0.assumingMemoryBound(to: Float32.self)) },
                stride: channels, frames: Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels))
        }, "Preparing the replay")
        try check(AudioDeviceStart(aggregate, ioProc), "Starting the replay")
    }

    /// macOS mutes the other apps only once audio starts, so a slow start is safe to wait for.
    var hasStarted: Bool { meter.pointee.cycles > 0 }

    /// Call when a call ends and the replay is stopped, so the next one counts from zero.
    func resetDropouts() { meter.pointee = DropoutMeter() }

    /// False when audio stopped flowing since the last check. Other apps are muted while the tap
    /// runs, so a stalled engine must be torn down.
    func isFlowing() -> Bool {
        let count = meter.pointee.cycles
        defer { lastCycles = count }
        return count != lastCycles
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
        if let target { try? PrivateAPI.duck(target.device, level: 1) }
        ioProc = nil
        aggregate = 0
        tap = 0
        description = nil
        target = nil
    }
}
