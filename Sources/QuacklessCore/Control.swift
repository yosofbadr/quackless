import Foundation

public struct AppVolume: Codable, Equatable, Sendable {
    /// Gain multiplier: 0.0 (silent) through 1.0 (100%) up to 4.0 (400% boost).
    public var volume: Double
    public var muted: Bool

    public static let maxVolume: Double = 4.0
    public static let `default` = AppVolume(volume: 1.0, muted: false)

    public init(volume: Double = 1.0, muted: Bool = false) {
        self.volume = Self.clamp(volume)
        self.muted = muted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        volume = Self.clamp(try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1.0)
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
    }

    public var isDefault: Bool { !muted && abs(volume - 1.0) < 0.005 }

    public static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(maxVolume, max(0.0, value))
    }
}

public struct AppVolumeUpdate: Codable, Equatable, Sendable {
    public var app: String
    public var volume: Double?
    public var muted: Bool?

    public init(app: String, volume: Double? = nil, muted: Bool? = nil) {
        self.app = app
        self.volume = volume
        self.muted = muted
    }
}

public struct AppAudioState: Codable, Equatable, Sendable {
    public var bundleID: String
    public var playing: Bool
    public var volume: Double
    public var muted: Bool
    public var custom: Bool

    public init(bundleID: String, playing: Bool, volume: Double, muted: Bool, custom: Bool) {
        self.bundleID = bundleID
        self.playing = playing
        self.volume = volume
        self.muted = muted
        self.custom = custom
    }
}

public struct AudioDeviceInfo: Codable, Equatable, Sendable {
    public var uid: String
    public var name: String
    public var isDefault: Bool
    public var isBluetooth: Bool
    public var isVirtual: Bool

    public init(uid: String, name: String, isDefault: Bool, isBluetooth: Bool = false, isVirtual: Bool = false) {
        self.uid = uid
        self.name = name
        self.isDefault = isDefault
        self.isBluetooth = isBluetooth
        self.isVirtual = isVirtual
    }
}

public struct Config: Codable, Equatable, Sendable {
    public var mode: Mode
    public var micLock: Bool
    public var menuIcon: Bool
    public var ignoredApps: [String]
    public var dictationMute: Bool
    public var dictationApps: [String]
    public var appVolumes: [String: AppVolume]

    public init(mode: Mode = .off, micLock: Bool = false, menuIcon: Bool = true, ignoredApps: [String] = [],
                dictationMute: Bool = false, dictationApps: [String] = [],
                appVolumes: [String: AppVolume] = [:]) {
        self.menuIcon = menuIcon
        self.mode = mode
        self.micLock = micLock
        self.ignoredApps = ignoredApps
        self.dictationMute = dictationMute
        self.dictationApps = dictationApps
        self.appVolumes = appVolumes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .off
        micLock = try c.decodeIfPresent(Bool.self, forKey: .micLock) ?? false
        menuIcon = try c.decodeIfPresent(Bool.self, forKey: .menuIcon) ?? true
        ignoredApps = try c.decodeIfPresent([String].self, forKey: .ignoredApps) ?? []
        dictationMute = try c.decodeIfPresent(Bool.self, forKey: .dictationMute) ?? false
        dictationApps = try c.decodeIfPresent([String].self, forKey: .dictationApps) ?? []
        appVolumes = try c.decodeIfPresent([String: AppVolume].self, forKey: .appVolumes) ?? [:]
    }
}

/// One JSON object per line. A request with no fields only reads the status.
public struct Request: Codable, Equatable, Sendable {
    public var mode: Mode?
    public var micLock: Bool?
    public var menuIcon: Bool?
    public var dictationMute: Bool?
    /// macOS stores this one, so it is not part of `Config`.
    public var openAtLogin: Bool?
    public var setAppVolume: AppVolumeUpdate?
    public var resetAppVolume: String?
    public var setOutput: String?
    public var setInput: String?
    public var setOutputVolume: Double?
    public var setOutputMuted: Bool?
    public var addDictationApp: String?
    public var removeDictationApp: String?

    public init(mode: Mode? = nil, micLock: Bool? = nil, menuIcon: Bool? = nil,
                dictationMute: Bool? = nil, openAtLogin: Bool? = nil,
                setAppVolume: AppVolumeUpdate? = nil, resetAppVolume: String? = nil,
                setOutput: String? = nil, setInput: String? = nil,
                setOutputVolume: Double? = nil, setOutputMuted: Bool? = nil,
                addDictationApp: String? = nil, removeDictationApp: String? = nil) {
        self.mode = mode
        self.micLock = micLock
        self.menuIcon = menuIcon
        self.dictationMute = dictationMute
        self.openAtLogin = openAtLogin
        self.setAppVolume = setAppVolume
        self.resetAppVolume = resetAppVolume
        self.setOutput = setOutput
        self.setInput = setInput
        self.setOutputVolume = setOutputVolume
        self.setOutputMuted = setOutputMuted
        self.addDictationApp = addDictationApp
        self.removeDictationApp = removeDictationApp
    }

    public func apply(to config: Config) -> Config {
        var next = config
        if let mode { next.mode = mode }
        if let micLock { next.micLock = micLock }
        if let menuIcon { next.menuIcon = menuIcon }
        if let dictationMute { next.dictationMute = dictationMute }
        if let add = addDictationApp {
            let key = AppIdentity.normalize(add)
            if !key.isEmpty, !next.dictationApps.contains(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) {
                next.dictationApps.append(key)
                next.dictationApps.sort()
            }
        }
        if let remove = removeDictationApp {
            let key = AppIdentity.normalize(remove)
            next.dictationApps.removeAll { $0.caseInsensitiveCompare(key) == .orderedSame }
        }
        if let resetAppVolume {
            let key = AppIdentity.normalize(resetAppVolume)
            next.appVolumes.removeValue(forKey: key)
        }
        if let update = setAppVolume {
            let key = AppIdentity.normalize(update.app)
            if !key.isEmpty {
                var entry = next.appVolumes[key] ?? .default
                if let volume = update.volume { entry.volume = AppVolume.clamp(volume) }
                if let muted = update.muted { entry.muted = muted }
                if entry.isDefault {
                    next.appVolumes.removeValue(forKey: key)
                } else {
                    next.appVolumes[key] = entry
                }
            }
        }
        return next
    }
}

public enum Permission: String, Codable, Sendable { case granted, denied, undecided, unavailable }

public struct Status: Codable, Equatable, Sendable {
    public var version: String
    public var mode: Mode
    public var micLock: Bool
    public var menuIcon: Bool
    public var openAtLogin: Bool
    public var permission: Permission
    public var protecting: Bool
    public var callApps: [String]
    public var output: String?
    public var input: String?
    /// Cutoffs since the call started. See `DropoutMeter`.
    public var skips: Int
    public var gaps: Int
    public var error: String?
    public var dictationMute: Bool
    public var micDriverInstalled: Bool
    public var micPermission: Permission
    public var dictationMuting: Bool
    public var dictationError: String?
    public var dictationApps: [String]
    public var outputVolume: Double?
    public var outputMuted: Bool?
    public var apps: [AppAudioState]
    public var outputs: [AudioDeviceInfo]
    public var inputs: [AudioDeviceInfo]

    public init(version: String, mode: Mode, micLock: Bool, menuIcon: Bool, openAtLogin: Bool,
                permission: Permission, protecting: Bool,
                callApps: [String], output: String?, input: String?, skips: Int = 0, gaps: Int = 0, error: String?,
                dictationMute: Bool = false, micDriverInstalled: Bool = false,
                micPermission: Permission = .undecided, dictationMuting: Bool = false,
                dictationError: String? = nil, dictationApps: [String] = [],
                outputVolume: Double? = nil, outputMuted: Bool? = nil,
                apps: [AppAudioState] = [], outputs: [AudioDeviceInfo] = [], inputs: [AudioDeviceInfo] = []) {
        self.version = version
        self.mode = mode
        self.micLock = micLock
        self.menuIcon = menuIcon
        self.openAtLogin = openAtLogin
        self.permission = permission
        self.protecting = protecting
        self.callApps = callApps
        self.output = output
        self.input = input
        self.skips = skips
        self.gaps = gaps
        self.error = error
        self.dictationMute = dictationMute
        self.micDriverInstalled = micDriverInstalled
        self.micPermission = micPermission
        self.dictationMuting = dictationMuting
        self.dictationError = dictationError
        self.dictationApps = dictationApps
        self.outputVolume = outputVolume
        self.outputMuted = outputMuted
        self.apps = apps
        self.outputs = outputs
        self.inputs = inputs
    }
}
