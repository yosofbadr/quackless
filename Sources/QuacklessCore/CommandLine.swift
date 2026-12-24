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
    quackless: keep other apps at full volume during calls.

    Usage: quackless <command> [--json]

      status        Show the current state (changes nothing)
      on            Protect other apps while an app uses a microphone
      always        Protect all the time, so the start of a call is covered too
      off           Stop protecting
      mic-lock      Keep the Mac's own microphone selected over Bluetooth ones
      mic-unlock    Stop doing that
      show-icon     Show the menu bar icon
      hide-icon     Hide it; protection keeps working
      login-on      Open Quackless at login
      login-off     Stop doing that
      help          Show this text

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
        guard words.count == 1 else { throw UsageError(message: "Unexpected argument: \(words[1])") }
        let request: Request
        switch command {
        case "status": request = Request()
        case "on": request = Request(mode: .calls)
        case "always": request = Request(mode: .always)
        case "off": request = Request(mode: .off)
        case "mic-lock": request = Request(micLock: true)
        case "mic-unlock": request = Request(micLock: false)
        case "show-icon": request = Request(menuIcon: true)
        case "hide-icon": request = Request(menuIcon: false)
        case "login-on": request = Request(openAtLogin: true)
        case "login-off": request = Request(openAtLogin: false)
        default: throw UsageError(message: "Unknown command: \(command)")
        }
        return .send(request, json: json)
    }

    /// Reports a change that macOS did not allow to take effect.
    public static func exitCode(for request: Request, _ status: Status) -> Int32 {
        if let wanted = request.openAtLogin, wanted != status.openAtLogin { return 4 }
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
        var lines = [
            "Protection:  \(setting) (\(status.protecting ? "active now" : "not active now"))",
            "Permission:  \(status.permission.rawValue)",
            "Mic in use:  \(status.callApps.isEmpty ? "no" : status.callApps.map { $0.isEmpty ? "unknown app" : $0 }.joined(separator: ", "))",
            "Mic lock:    \(status.micLock ? "on" : "off")",
            "At login:    \(status.openAtLogin ? "opens" : "does not open")",
            "Output:      \(status.output ?? "none")",
            "Microphone:  \(status.input ?? "none")",
        ]
        if status.protecting { lines.append("Cutoffs:     \(status.skips) skipped by Quackless, \(status.gaps) gaps from apps") }
        if let error = status.error { lines.append("Problem:     \(error)") }
        if status.mode != .off, status.permission != .granted {
            lines.append("Allow Quackless in System Settings > Privacy & Security > Screen & System Audio Recording.")
        }
        return lines.joined(separator: "\n")
    }
}
