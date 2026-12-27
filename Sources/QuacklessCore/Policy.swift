import Foundation

public enum Mode: String, Codable, Sendable {
    /// Never touch audio.
    case off
    /// Protect other apps only while an app is using a microphone.
    case calls
    /// Protect all the time, so the start of a call is covered too.
    case always
}

public struct AudioProcess: Equatable, Sendable {
    public let objectID: UInt32
    public let pid: Int32
    public let bundleID: String
    public let usesMicrophone: Bool
    public let playingOutput: Bool

    public init(objectID: UInt32, pid: Int32, bundleID: String, usesMicrophone: Bool, playingOutput: Bool = false) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.usesMicrophone = usesMicrophone
        self.playingOutput = playingOutput
    }
}

/// Groups multi-process apps (such as browser helpers) under one app identifier and maps
/// piecewise volume slider positions (0..0.65 -> 0%..100%, 0.65..1.0 -> 100%..400%).
public enum AppIdentity {
    public static let unitySliderPosition: Double = 0.65

    public static func normalize(_ bundleID: String) -> String {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let range = trimmed.range(of: ".helper", options: .caseInsensitive) {
            return String(trimmed[..<range.lowerBound])
        }
        return trimmed
    }

    public static func sliderPosition(forVolume volume: Double) -> Double {
        let clamped = AppVolume.clamp(volume)
        if clamped <= 1.0 {
            return clamped * unitySliderPosition
        }
        let boostFraction = (clamped - 1.0) / (AppVolume.maxVolume - 1.0)
        return unitySliderPosition + boostFraction * (1.0 - unitySliderPosition)
    }

    public static func volume(forSliderPosition position: Double) -> Double {
        let clamped = min(1.0, max(0.0, position))
        if clamped <= unitySliderPosition {
            return clamped / unitySliderPosition
        }
        let boostFraction = (clamped - unitySliderPosition) / (1.0 - unitySliderPosition)
        return 1.0 + boostFraction * (AppVolume.maxVolume - 1.0)
    }

    /// Groups running audio processes by normalized app ID for per-app mixing and UI display.
    public static func groupedProcesses(in processes: [AudioProcess], ownPID: Int32) -> [String: [AudioProcess]] {
        var grouped: [String: [AudioProcess]] = [:]
        for process in processes where process.pid != ownPID {
            let key = normalize(process.bundleID)
            guard !key.isEmpty, !key.hasPrefix("io.github.yosofbadr.quackless") else { continue }
            grouped[key, default: []].append(process)
        }
        return grouped
    }
}

public enum CallPolicy {
    /// A busy Mac can be slow to start audio, so the first retry comes quickly. Repeated failures wait up to 10 seconds.
    public static func retryDelay(failures: Int) -> TimeInterval {
        min(10, TimeInterval(1 << min(max(failures, 0), 4)))
    }

    /// Bundle ID prefixes that use the microphone without being a call.
    public static let defaultIgnored = [
        "com.apple.CoreSpeech", "com.apple.corespeech", "com.apple.Siri", "com.apple.assistant",
        "com.apple.VoiceMemos", "com.apple.MediaRemoteUIService", "com.raycast.",
        "io.github.yosofbadr.quackless",
    ] + DictationPolicy.defaultApps

    public static func callers(in processes: [AudioProcess], ownPID: Int32, ignored: [String]) -> [AudioProcess] {
        let prefixes = ignored.map { $0.lowercased() }
        return processes
            .filter { process in
                let lower = process.bundleID.lowercased()
                return process.usesMicrophone && process.pid != ownPID
                    && !prefixes.contains { lower.hasPrefix($0) }
            }
            .sorted { $0.objectID < $1.objectID }
    }
}

public enum DictationPolicy {
    /// Verified bundle ID prefixes for popular macOS dictation apps and built-in macOS Dictation.
    public static let defaultApps = [
        "com.superduper.superwhisper",
        "com.electron.wispr-flow",
        "com.wispr.flowapp",
        "com.goodsnooze.MacWhisper",
        "com.prakashjoshipax.VoiceInk",
        "app.spokenly",
        "com.electron.aqua-voice",
        "com.seewillow.WillowMac",
        "com.zeitalabs.jottleai",
        "com.bradenwong.whispering",
        "so.epicenter.whispering",
        "com.pais.handy",
        "com.apple.SpeechRecognitionCore",
    ]

    public static func matches(_ bundleID: String, prefixes: [String]) -> Bool {
        let lower = bundleID.lowercased()
        guard !lower.isEmpty else { return false }
        return prefixes.contains { !$0.isEmpty && lower.hasPrefix($0.lowercased()) }
    }

    public static func activeApps(in processes: [AudioProcess], ownPID: Int32, apps: [String]) -> [AudioProcess] {
        processes
            .filter { process in
                process.usesMicrophone && process.pid != ownPID && matches(process.bundleID, prefixes: apps)
            }
            .sorted { $0.objectID < $1.objectID }
    }
}

/// Mutes immediately when dictation starts and holds briefly after it ends so the tail of a word does not leak.
public struct DictationGate: Sendable {
    public let releaseHold: TimeInterval
    private var lastDictating: TimeInterval?

    public init(releaseHold: TimeInterval = 0.15) { self.releaseHold = releaseHold }

    public mutating func shouldMute(dictating: Bool, now: TimeInterval) -> Bool {
        if dictating {
            lastDictating = now
            return true
        }
        guard let lastDictating else { return false }
        return now - lastDictating < releaseHold
    }

    public mutating func reset() { lastDictating = nil }
}

/// Decides when protection that has not started counts as broken. macOS starts it only once another app plays
/// sound, so silence is not a failure.
public struct StartWait: Sendable {
    public let limit: TimeInterval
    private var playingSince: TimeInterval?

    public init(limit: TimeInterval = 10) { self.limit = limit }

    public mutating func hasFailed(appIsPlaying: Bool, now: TimeInterval) -> Bool {
        guard appIsPlaying else {
            playingSince = nil
            return false
        }
        let since = playingSince ?? now
        playingSince = since
        return now - since > limit
    }
}

/// Keeps protection on briefly after a call, so a dropped microphone does not cause a rebuild.
public struct CallHold: Sendable {
    public let grace: TimeInterval
    private var lastCall: TimeInterval?

    public init(grace: TimeInterval = 3) { self.grace = grace }

    public mutating func shouldProtect(mode: Mode, inCall: Bool, now: TimeInterval) -> Bool {
        if inCall { lastCall = now }
        switch mode {
        case .off: return false
        case .always: return true
        case .calls:
            guard let lastCall else { return false }
            return now - lastCall < grace
        }
    }
}

/// Decides when a Bluetooth output is stuck in low-rate HFP/SCO mode and can be restored to stereo A2DP.
public enum BluetoothStereoPolicy {
    public static let stereoRateFloor: Double = 44_100

    public static func recoverySampleRate(currentRate: Double, availableMaxRates: [Double]) -> Double? {
        guard currentRate > 0, currentRate < stereoRateFloor else { return nil }
        guard let best = availableMaxRates.max(), best >= stereoRateFloor else { return nil }
        return best
    }

    public static func sameBluetoothDevice(outputUID: String, inputUID: String) -> Bool {
        let base: (String) -> String = { uid in
            if uid.hasSuffix(":output") { return String(uid.dropLast(":output".count)) }
            if uid.hasSuffix(":input") { return String(uid.dropLast(":input".count)) }
            return uid
        }
        let lhs = base(outputUID)
        return !lhs.isEmpty && lhs == base(inputUID)
    }
}
