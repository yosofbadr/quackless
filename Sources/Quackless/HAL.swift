import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import QuacklessCore

struct HALError: Error, CustomStringConvertible {
    let step: String
    let status: OSStatus
    var description: String { "\(step) failed (\(status))" }
}

func check(_ status: OSStatus, _ step: String) throws {
    if status != noErr { throw HALError(step: step, status: status) }
}

enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let virtualMicUID = "io.github.yosofbadr.quackless.mic"
    static let virtualFeedUID = "io.github.yosofbadr.quackless.mic.feed"
    /// Custom property on Quackless Microphone (`'qmut'`) to mute non-exempt clients during dictation.
    static let externalMuteSelector: AudioObjectPropertySelector = 0x716D7574

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, default initial: T) -> T? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        let status = withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!)
        }
        return status == noErr ? value : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func defaultDevice(input: Bool) -> AudioObjectID? {
        let selector = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        guard let id = value(system, selector, default: AudioObjectID(0)), id != 0 else { return nil }
        return id
    }

    static func setDefaultInput(_ device: AudioObjectID) -> OSStatus {
        var address = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = device
        return AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id)
    }

    static func setDefaultOutput(_ device: AudioObjectID) -> OSStatus {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = device
        return AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id)
    }

    static func isHidden(_ device: AudioObjectID) -> Bool {
        (value(device, kAudioDevicePropertyIsHidden, default: UInt32(0)) ?? 0) != 0
    }

    static func outputDevices() -> [AudioDeviceInfo] {
        let defaultID = defaultDevice(input: false)
        return objects(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard !isHidden(id), !isVirtualMic(id),
                  !objects(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty,
                  let deviceUID = uid(id), !deviceUID.hasPrefix("quackless-"),
                  let deviceName = name(id) else { return nil }
            return AudioDeviceInfo(uid: deviceUID, name: deviceName, isDefault: id == defaultID,
                                   isBluetooth: isBluetooth(id), isVirtual: false)
        }
    }

    static func inputDevices() -> [AudioDeviceInfo] {
        let defaultID = defaultDevice(input: true)
        return objects(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard !isHidden(id),
                  !objects(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).isEmpty,
                  let deviceUID = uid(id), !deviceUID.hasPrefix("quackless-"),
                  let deviceName = name(id) else { return nil }
            return AudioDeviceInfo(uid: deviceUID, name: deviceName, isDefault: id == defaultID,
                                   isBluetooth: isBluetooth(id), isVirtual: isVirtualMic(id))
        }
    }

    static func outputVolume(of device: AudioObjectID) -> Double? {
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr else { return nil }
        return Double(volume)
    }

    @discardableResult
    static func setOutputVolume(_ volume: Double, of device: AudioObjectID) -> OSStatus {
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        var level = Float32(min(1.0, max(0.0, volume)))
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &level)
    }

    static func isOutputMuted(_ device: AudioObjectID) -> Bool? {
        var address = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr else { return nil }
        return muted != 0
    }

    @discardableResult
    static func setOutputMuted(_ muted: Bool, of device: AudioObjectID) -> OSStatus {
        var address = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    static func name(_ device: AudioObjectID?) -> String? { device.flatMap { string($0, kAudioObjectPropertyName) } }
    static func uid(_ device: AudioObjectID) -> String? { string(device, kAudioDevicePropertyDeviceUID) }

    /// Finds a device by UID, including hidden devices omitted from `kAudioHardwarePropertyDevices`.
    static func device(forUID uid: String) -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { ptr in
            AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<CFString>.size), ptr, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    static func isVirtualMic(_ device: AudioObjectID) -> Bool {
        guard let id = uid(device) else { return false }
        return id == virtualMicUID || id == virtualFeedUID
    }

    static func isRunningSomewhere(_ device: AudioObjectID) -> Bool {
        value(device, kAudioDevicePropertyDeviceIsRunningSomewhere, default: UInt32(0)) == 1
    }

    static func inputDevices(of process: AudioObjectID) -> [AudioObjectID] {
        objects(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput)
    }

    @discardableResult
    static func setVirtualMicExternalMute(_ device: AudioObjectID, muted: Bool) -> OSStatus {
        var address = address(externalMuteSelector)
        var value = Unmanaged.passUnretained(muted ? kCFBooleanTrue! : kCFBooleanFalse!)
        return withUnsafePointer(to: &value) { ptr in
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CFBoolean>>.size), ptr)
        }
    }

    static func transport(_ device: AudioObjectID) -> UInt32 {
        value(device, kAudioDevicePropertyTransportType, default: UInt32(0)) ?? 0
    }

    static func isBluetooth(_ device: AudioObjectID) -> Bool {
        [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport(device))
    }

    static func availableNominalSampleRates(of device: AudioObjectID) -> [Float64] {
        var address = address(kAudioDevicePropertyAvailableNominalSampleRates)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &ranges) == noErr else { return [] }
        return ranges.prefix(Int(size) / MemoryLayout<AudioValueRange>.size).map(\.mMaximum)
    }

    @discardableResult
    static func setNominalSampleRate(_ rate: Float64, of device: AudioObjectID) -> OSStatus {
        var address = address(kAudioDevicePropertyNominalSampleRate)
        var value = rate
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &value)
    }

    static func isBluetoothMicRunning(for output: AudioObjectID, processes: [AudioProcess]) -> Bool {
        guard let outputUID = uid(output) else { return false }
        for device in objects(system, kAudioHardwarePropertyDevices) where isBluetooth(device) {
            guard !objects(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).isEmpty,
                  let inputUID = uid(device),
                  BluetoothStereoPolicy.sameBluetoothDevice(outputUID: outputUID, inputUID: inputUID)
            else { continue }
            if device == output {
                if processes.contains(where: { $0.usesMicrophone && inputDevices(of: $0.objectID).contains(device) }) {
                    return true
                }
            } else if isRunningSomewhere(device) {
                return true
            }
        }
        return false
    }

    static func builtInMicrophone() -> AudioObjectID? {
        objects(system, kAudioHardwarePropertyDevices).first {
            transport($0) == kAudioDeviceTransportTypeBuiltIn
                && !objects($0, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).isEmpty
        }
    }

    static func firstPhysicalMicrophone() -> AudioObjectID? {
        if let builtIn = builtInMicrophone() { return builtIn }
        return objects(system, kAudioHardwarePropertyDevices).first {
            !isVirtualMic($0) && !objects($0, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).isEmpty
        }
    }

    static func micPermission() -> Permission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .undecided
        @unknown default: return .unavailable
        }
    }

    static func requestMicPermission(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio, completionHandler: done)
    }

    static func isPlaying(_ process: AudioObjectID, on device: AudioObjectID) -> Bool {
        value(process, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) == 1
            && objects(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput).contains(device)
    }

    /// Pass the previous result: a process keeps its PID and bundle ID, and each read is a
    /// round trip to the audio server.
    static func processes(known: [AudioProcess]) -> [AudioProcess] {
        let known = Dictionary(known.map { ($0.objectID, $0) }, uniquingKeysWith: { first, _ in first })
        return objects(system, kAudioHardwarePropertyProcessObjectList).map { id in
            AudioProcess(
                objectID: id,
                pid: known[id]?.pid ?? value(id, kAudioProcessPropertyPID, default: pid_t(-1)) ?? -1,
                bundleID: known[id]?.bundleID ?? string(id, kAudioProcessPropertyBundleID) ?? "",
                usesMicrophone: (value(id, kAudioProcessPropertyIsRunningInput, default: UInt32(0)) ?? 0) != 0,
                playingOutput: (value(id, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) ?? 0) != 0
            )
        }
    }
}

/// Undocumented system functions, looked up at runtime so a macOS that drops them fails safely.
enum PrivateAPI {
    private typealias Duck = @convention(c) (AudioDeviceID, Float32, UnsafePointer<AudioTimeStamp>?, Float32) -> OSStatus
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Ask = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static func lookup<T>(_ name: String, in path: String, as type: T.Type) -> T? {
        guard let library = dlopen(path, RTLD_NOW), let symbol = dlsym(library, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    private static let tcc = "/System/Library/PrivateFrameworks/TCC.framework/TCC"
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let duckFunction = lookup("AudioDeviceDuck", in: "/System/Library/Frameworks/CoreAudio.framework/CoreAudio", as: Duck.self)
    private static let preflight = lookup("TCCAccessPreflight", in: tcc, as: Preflight.self)
    private static let ask = lookup("TCCAccessRequest", in: tcc, as: Ask.self)

    /// macOS never lowers an app that is itself lowering others. 0.999 is an inaudible request
    /// that earns that exemption; exactly 1 withdraws it.
    static func duck(_ device: AudioDeviceID, level: Float32) throws {
        guard let duckFunction else { throw HALError(step: "Finding AudioDeviceDuck", status: -1) }
        try check(duckFunction(device, level, nil, 0), "AudioDeviceDuck")
    }

    static func permission() -> Permission {
        guard let preflight else { return .unavailable }
        switch preflight(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .undecided
        }
    }

    static func requestPermission(_ done: @escaping (Bool) -> Void) {
        ask?(service, nil, done)
    }
}
