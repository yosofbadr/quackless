import Foundation

public struct Config: Codable, Equatable, Sendable {
    public var mode: Mode
    public var micLock: Bool
    public var menuIcon: Bool
    public var ignoredApps: [String]
    public var dictationMute: Bool
    public var dictationApps: [String]

    public init(mode: Mode = .off, micLock: Bool = false, menuIcon: Bool = true, ignoredApps: [String] = [],
                dictationMute: Bool = false, dictationApps: [String] = []) {
        self.menuIcon = menuIcon
        self.mode = mode
        self.micLock = micLock
        self.ignoredApps = ignoredApps
        self.dictationMute = dictationMute
        self.dictationApps = dictationApps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .off
        micLock = try c.decodeIfPresent(Bool.self, forKey: .micLock) ?? false
        menuIcon = try c.decodeIfPresent(Bool.self, forKey: .menuIcon) ?? true
        ignoredApps = try c.decodeIfPresent([String].self, forKey: .ignoredApps) ?? []
        dictationMute = try c.decodeIfPresent(Bool.self, forKey: .dictationMute) ?? false
        dictationApps = try c.decodeIfPresent([String].self, forKey: .dictationApps) ?? []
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

    public init(mode: Mode? = nil, micLock: Bool? = nil, menuIcon: Bool? = nil,
                dictationMute: Bool? = nil, openAtLogin: Bool? = nil) {
        self.mode = mode
        self.micLock = micLock
        self.menuIcon = menuIcon
        self.dictationMute = dictationMute
        self.openAtLogin = openAtLogin
    }

    public func apply(to config: Config) -> Config {
        var next = config
        if let mode { next.mode = mode }
        if let micLock { next.micLock = micLock }
        if let menuIcon { next.menuIcon = menuIcon }
        if let dictationMute { next.dictationMute = dictationMute }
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

    public init(version: String, mode: Mode, micLock: Bool, menuIcon: Bool, openAtLogin: Bool,
                permission: Permission, protecting: Bool,
                callApps: [String], output: String?, input: String?, skips: Int = 0, gaps: Int = 0, error: String?,
                dictationMute: Bool = false, micDriverInstalled: Bool = false,
                micPermission: Permission = .undecided, dictationMuting: Bool = false,
                dictationError: String? = nil) {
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
    }
}
