import CoreAudio
import Foundation
import QuacklessCore

/// Bridges a physical microphone into the hidden Quackless Microphone Feed device.
/// Per-client muting is handled inside `QuacklessMic.driver` so dictation apps on Quackless
/// Microphone keep receiving live audio while every other app is faded to silence.
final class MicGateEngine {
    struct Target: Equatable {
        let source: AudioObjectID
        let feed: AudioObjectID
        let sampleRate: Float64
    }

    private(set) var target: Target?
    private var aggregate = AudioObjectID(0)
    private var ioProc: AudioDeviceIOProcID?
    private(set) var isMuted = false

    deinit { stop() }

    func setMuted(_ muted: Bool, on micDevice: AudioObjectID) {
        if muted == isMuted { return }
        isMuted = muted
        HAL.setVirtualMicExternalMute(micDevice, muted: muted)
    }

    func clearMute(on micDevice: AudioObjectID?) {
        isMuted = false
        if let micDevice { HAL.setVirtualMicExternalMute(micDevice, muted: false) }
    }

    func start(_ target: Target) throws {
        stop()
        do { try build(target) } catch { stop(); throw error }
    }

    private func build(_ target: Target) throws {
        guard let sourceUID = HAL.uid(target.source), let feedUID = HAL.uid(target.feed) else {
            throw HALError(step: "Reading microphone devices", status: -1)
        }
        self.target = target

        // When the physical mic already runs at 48 kHz (e.g. MacBook Pro Microphone), keep it as
        // the aggregate main clock so CoreAudio passes its samples through with zero resampling.
        let sourceRate = HAL.value(target.source, kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 0
        let feedRate = HAL.value(target.feed, kAudioDevicePropertyNominalSampleRate, default: Float64(48_000)) ?? 48_000
        let sameRate = abs(sourceRate - feedRate) < 1
        let mainUID = sameRate ? sourceUID : feedUID
        let subDevices: [[String: Any]] = sameRate
            ? [
                [kAudioSubDeviceUIDKey: sourceUID],
                [kAudioSubDeviceUIDKey: feedUID, kAudioSubDeviceDriftCompensationKey: true],
            ]
            : [
                [kAudioSubDeviceUIDKey: feedUID],
                [kAudioSubDeviceUIDKey: sourceUID, kAudioSubDeviceDriftCompensationKey: true],
            ]
        let settings: [String: Any] = [
            kAudioAggregateDeviceUIDKey: "quackless-micgate-\(UUID().uuidString)",
            kAudioAggregateDeviceNameKey: "Quackless Mic Gate",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: mainUID,
            kAudioAggregateDeviceSubDeviceListKey: subDevices,
        ]
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate), "Creating the mic gate device")

        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, nil) { _, input, _, output, _ in
            let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            let destination = UnsafeMutableAudioBufferListPointer(output)
            ChannelCopy.replay(from: source, firstInput: 0, to: destination)
        }, "Preparing the mic gate")
        try check(AudioDeviceStart(aggregate, ioProc), "Starting the mic gate")
    }

    func stop() {
        if aggregate != 0 {
            if let ioProc {
                AudioDeviceStop(aggregate, ioProc)
                AudioDeviceDestroyIOProcID(aggregate, ioProc)
            }
            AudioHardwareDestroyAggregateDevice(aggregate)
        }
        ioProc = nil
        aggregate = 0
        target = nil
    }
}
