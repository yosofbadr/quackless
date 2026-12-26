import Foundation

public enum CLIAction: Equatable, Sendable {
    case help
    case send(Request, json: Bool)
}

public struct UsageError: Error, Equatable {
    public let message: String
}

public enum CLI {
    public static let help = """
    quackless: keep other apps at full volume during calls and control per-app audio.

    Usage: quackless <command> [--json]

      status                 Show the current state (changes nothing)
      on                     Protect other apps while an app uses a microphone
      always                 Protect all the time, so the start of a call is covered too
      off                    Stop protecting
      mic-lock               Keep the Mac's own microphone selected over Bluetooth ones
      mic-unlock             Stop doing that
      dictation-mute         Mute calls automatically while dictating
      dictation-unmute       Stop doing that
      dictation-app add <id> Add a custom dictation app bundle ID
      dictation-app remove <id> Remove a custom dictation app bundle ID
      volume <app> <%|reset> Set an app's volume (0-400) or reset it to 100%
      mute <app>             Mute one app
      unmute <app>           Unmute one app
      show-icon              Show the menu bar icon
      hide-icon              Hide it; protection keeps working
      login-on               Open Quackless at login
      login-off              Stop doing that
      help                   Show this text

    Every command except status opens Quackless if it is not running.
    Every command prints the resulting state. --json prints it as one JSON object.

    Exit codes:
      0  Done
      1  Quackless gave no usable answer
      2  Unknown command or option
      3  Quackless is not running
      4  Request received, but macOS is blocking it (see "permission", "error" and "openAtLogin")
    """

    public static func parse(_ arguments: [String]) throws -> CLIAction {
        if arguments.contains(where: { ["help", "--help", "-h"].contains($0) }) { return .help }
        let json = arguments.contains("--json")
        let words = arguments.filter { $0 != "--json" }
        guard let command = words.first else {
            if json { throw UsageError(message: "Missing command") }
            return .help
        }
        let request: Request
        switch command {
        case "volume":
            guard words.count == 3 else {
                throw UsageError(message: "Usage: quackless volume <bundle-id> <0-400|reset>")
            }
            if words[2].lowercased() == "reset" {
                request = Request(resetAppVolume: words[1])
            } else {
                let raw = words[2].hasSuffix("%") ? String(words[2].dropLast()) : words[2]
                guard let percent = Double(raw), percent >= 0, percent <= 400 else {
                    throw UsageError(message: "Volume must be between 0 and 400 (or reset)")
                }
                request = Request(setAppVolume: AppVolumeUpdate(app: words[1], volume: percent / 100.0))
            }
        case "mute":
            guard words.count == 2 else { throw UsageError(message: "Usage: quackless mute <bundle-id>") }
            request = Request(setAppVolume: AppVolumeUpdate(app: words[1], muted: true))
        case "unmute":
            guard words.count == 2 else { throw UsageError(message: "Usage: quackless unmute <bundle-id>") }
            request = Request(setAppVolume: AppVolumeUpdate(app: words[1], muted: false))
        case "dictation-app":
            guard words.count == 3 else {
                throw UsageError(message: "Usage: quackless dictation-app <add|remove> <bundle-id>")
            }
            switch words[1] {
            case "add": request = Request(addDictationApp: words[2])
            case "remove": request = Request(removeDictationApp: words[2])
            default: throw UsageError(message: "Usage: quackless dictation-app <add|remove> <bundle-id>")
            }
        default:
            guard words.count == 1 else { throw UsageError(message: "Unexpected argument: \(words[1])") }
            switch command {
            case "status": request = Request()
            case "on": request = Request(mode: .calls)
            case "always": request = Request(mode: .always)
            case "off": request = Request(mode: .off)
            case "mic-lock": request = Request(micLock: true)
            case "mic-unlock": request = Request(micLock: false)
            case "dictation-mute": request = Request(dictationMute: true)
            case "dictation-unmute": request = Request(dictationMute: false)
            case "show-icon": request = Request(menuIcon: true)
            case "hide-icon": request = Request(menuIcon: false)
            case "login-on": request = Request(openAtLogin: true)
            case "login-off": request = Request(openAtLogin: false)
            default: throw UsageError(message: "Unknown command: \(command)")
            }
        }
        return .send(request, json: json)
    }

    /// Reports a change that macOS did not allow to take effect.
    public static func exitCode(for request: Request, _ status: Status) -> Int32 {
        if let wanted = request.openAtLogin, wanted != status.openAtLogin { return 4 }
        if request.dictationMute == true {
            guard status.micDriverInstalled, status.micPermission == .granted, status.dictationError == nil else { return 4 }
        }
        if request.setAppVolume != nil, status.permission != .granted { return 4 }
        guard let mode = request.mode, mode != .off else { return 0 }
        return status.permission == .granted && status.error == nil ? 0 : 4
    }

    public static func describe(_ status: Status) -> String {
        let setting: String
        switch status.mode {
        case .off: setting = "off"
        case .calls: setting = "during calls"
        case .always: setting = "always"
        }
        let dictationState: String
        if !status.dictationMute {
            dictationState = "off"
        } else if !status.micDriverInstalled {
            dictationState = "on (mic driver not installed)"
        } else if status.micPermission != .granted {
            dictationState = "on (microphone permission: \(status.micPermission.rawValue))"
        } else if status.dictationMuting {
            dictationState = "on (muting calls now)"
        } else {
            dictationState = "on (ready)"
        }
        var lines = [
            "Protection:  \(setting) (\(status.protecting ? "active now" : "not active now"))",
            "Permission:  \(status.permission.rawValue)",
            "Mic in use:  \(status.callApps.isEmpty ? "no" : status.callApps.map { $0.isEmpty ? "unknown app" : $0 }.joined(separator: ", "))",
            "Mic lock:    \(status.micLock ? "on" : "off")",
            "Dictation:   \(dictationState)",
            "At login:    \(status.openAtLogin ? "opens" : "does not open")",
            "Output:      \(status.output ?? "none")",
            "Microphone:  \(status.input ?? "none")",
        ]
        if status.protecting { lines.append("Cutoffs:     \(status.skips) skipped by Quackless, \(status.gaps) gaps from apps") }
        if !status.apps.isEmpty {
            let summary = status.apps.map { app in
                let level = app.muted ? "muted" : "\(Int((app.volume * 100).rounded()))%"
                return "\(app.bundleID)=\(level)"
            }.joined(separator: ", ")
            lines.append("Apps:        \(summary)")
        }
        if let error = status.error { lines.append("Problem:     \(error)") }
        if let dictationError = status.dictationError { lines.append("Mic gate:    \(dictationError)") }
        if status.mode != .off, status.permission != .granted {
            lines.append("Allow Quackless in System Settings > Privacy & Security > Screen & System Audio Recording.")
        }
        if status.dictationMute, status.micPermission != .granted {
            lines.append("Allow Quackless in System Settings > Privacy & Security > Microphone.")
        }
        return lines.joined(separator: "\n")
    }
}
