import AppKit
import Foundation
import SwiftUI

extension AppPulse {
    static let shared: AppPulse = {
        let bundleVersion = AppPulseConfig.defaultAppVersion()
        let version = bundleVersion == "0.0.0" ? Agent.version : bundleVersion
        return AppPulse(
            config: AppPulseConfig(
                app: "quackless",
                processName: "Quackless",
                appVersion: version,
                defaultTelemetryEnabled: false
            )
        )
    }()
}

enum QuacklessPulseError: Error, LocalizedError {
    case permissionDenied(String)
    case permissionUnavailable
    case driverError(kind: String, message: String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied(let kind):
            return "\(kind) permission denied"
        case .permissionUnavailable:
            return "Audio capture permission unavailable on this macOS version"
        case .driverError(_, let message):
            return message
        }
    }
}

enum PulseDiagnostics {
    static func driverErrorKind(for error: Error, fallback: String) -> String {
        guard let hal = error as? HALError else { return fallback }
        switch hal.step {
        case "Reading the output device", "Reading output device":
            return "output_device_read_failed"
        case "Creating the audio tap":
            return "audio_tap_create_failed"
        case "Creating the replay device":
            return "replay_device_create_failed"
        case "Finding AudioDeviceDuck", "AudioDeviceDuck":
            return "audio_device_duck_failed"
        case "Preparing the replay":
            return "replay_prepare_failed"
        case "Starting the replay":
            return "replay_start_failed"
        case "Creating app audio tap":
            return "app_tap_create_failed"
        case "Creating app mixer device":
            return "app_mixer_device_create_failed"
        case "Preparing app mixer":
            return "app_mixer_prepare_failed"
        case "Starting app mixer":
            return "app_mixer_start_failed"
        case "Reading microphone devices":
            return "mic_device_read_failed"
        case "Creating the mic gate device":
            return "mic_gate_create_failed"
        case "Preparing the mic gate":
            return "mic_gate_prepare_failed"
        case "Starting the mic gate":
            return "mic_gate_start_failed"
        case "Switching default microphone":
            return "default_input_switch_failed"
        default:
            return fallback
        }
    }

    static func sanitizeErrorMessage(_ message: String) -> String {
        if message.hasPrefix("Switch "), message.hasSuffix(" to Quackless Microphone") {
            return "Call app is bypassing Quackless Microphone"
        }
        return AppPulse.sanitize(message, preserveNewlines: false)
    }
}

@MainActor
final class FeedbackWindowPresenter: NSObject, NSWindowDelegate {
    private let pulse: AppPulse
    private var window: NSWindow?

    init(pulse: AppPulse) {
        self.pulse = pulse
    }

    func show(errorContext: String? = nil) {
        if let existing = window {
            existing.close()
            window = nil
        }

        let sanitizedContext = errorContext.map { PulseDiagnostics.sanitizeErrorMessage($0) }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = sanitizedContext == nil ? "Send Feedback — Quackless" : "Report Error — Quackless"
        window.isReleasedWhenClosed = false
        window.delegate = self

        let rootView = AppPulseFeedbackSheet(
            pulse: pulse,
            initialErrorContext: sanitizedContext
        ) { [weak window] in
            window?.close()
        }
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = .intrinsicContentSize
        window.contentViewController = hosting
        window.setContentSize(hosting.view.fittingSize)
        window.center()

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === window {
            window = nil
        }
    }
}
