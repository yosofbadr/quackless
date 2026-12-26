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

    public init(objectID: UInt32, pid: Int32, bundleID: String, usesMicrophone: Bool) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.usesMicrophone = usesMicrophone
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
        "com.apple.SpeechRecognitionCore", "com.apple.VoiceMemos", "com.apple.MediaRemoteUIService", "com.raycast.",
        "com.superduper.superwhisper",
        "io.github.yosofbadr.quackless",
    ]

    public static func callers(in processes: [AudioProcess], ownPID: Int32, ignored: [String]) -> [AudioProcess] {
        processes
            .filter { process in
                process.usesMicrophone && process.pid != ownPID
                    && !ignored.contains { process.bundleID.hasPrefix($0) }
            }
            .sorted { $0.objectID < $1.objectID }
    }
}

public enum DictationPolicy {
    /// Bundle ID prefixes that trigger call-microphone muting while active.
    public static let defaultApps = [
        "com.superduper.superwhisper",
        "com.apple.SpeechRecognitionCore",
    ]

    public static func activeApps(in processes: [AudioProcess], ownPID: Int32, apps: [String]) -> [AudioProcess] {
        processes
            .filter { process in
                process.usesMicrophone && process.pid != ownPID && !process.bundleID.isEmpty
                    && apps.contains { process.bundleID.hasPrefix($0) }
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
