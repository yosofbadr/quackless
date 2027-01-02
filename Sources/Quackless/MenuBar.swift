import AppKit
import QuacklessCore
import SwiftUI

/// The menu bar icon and its SwiftUI audio control popover.
@MainActor
final class MenuBar: NSObject {
    private let agent: Agent
    private let pulse: AppPulse
    #if canImport(Sparkle)
    private let updater: AppUpdater?
    #endif
    private let feedbackPresenter: FeedbackWindowPresenter
    private let model: MenuBarModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private var icon: QuacklessIcon??

    #if canImport(Sparkle)
    init(agent: Agent, pulse: AppPulse = .shared, updater: AppUpdater? = nil) {
        self.agent = agent
        self.pulse = pulse
        self.updater = updater
        let presenter = FeedbackWindowPresenter(pulse: pulse)
        self.feedbackPresenter = presenter
        let popover = self.popover
        self.model = MenuBarModel(
            agent: agent,
            pulse: pulse,
            updater: updater,
            presentFeedback: { errorContext in
                popover.performClose(nil)
                presenter.show(errorContext: errorContext)
            },
            performCheckForUpdates: {
                popover.performClose(nil)
                updater?.checkForUpdates()
            }
        )
        super.init()
        configurePopoverAndButton()
    }
    #else
    init(agent: Agent, pulse: AppPulse = .shared) {
        self.agent = agent
        self.pulse = pulse
        let presenter = FeedbackWindowPresenter(pulse: pulse)
        self.feedbackPresenter = presenter
        let popover = self.popover
        self.model = MenuBarModel(agent: agent, pulse: pulse) { errorContext in
            popover.performClose(nil)
            presenter.show(errorContext: errorContext)
        }
        super.init()
        configurePopoverAndButton()
    }
    #endif

    private func configurePopoverAndButton() {
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 344, height: 520)
        popover.contentViewController = NSHostingController(rootView: PopoverView(model: model))

        if let button = item.button {
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        refresh()
    }

    func refresh() {
        model.refresh()
        let status = model.status
        if item.isVisible != status.menuIcon { item.isVisible = status.menuIcon }
        let (title, next) = summary(status)
        let description = "Quackless: \(title)"
        item.button?.toolTip = description
        item.button?.setAccessibilityLabel(description)
        guard icon != .some(next) else { return }
        icon = .some(next)
        item.button?.image = next?.image(description: description)
            ?? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: description)
    }

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            popover.performClose(nil)
            showContextMenu(from: sender)
            return
        }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            refresh()
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        #if canImport(Sparkle)
        if let updater {
            let checkUpdates = menu.addItem(
                withTitle: "Check for Updates…",
                action: #selector(checkForUpdatesFromMenu),
                keyEquivalent: ""
            )
            checkUpdates.target = self
            checkUpdates.isEnabled = updater.canCheckForUpdates
        }
        #endif
        let feedback = menu.addItem(withTitle: "Send Feedback…", action: #selector(openFeedbackFromMenu), keyEquivalent: "")
        feedback.target = self
        let telemetry = menu.addItem(
            withTitle: "Share Anonymous Stats & Errors",
            action: #selector(toggleTelemetryFromMenu),
            keyEquivalent: ""
        )
        telemetry.target = self
        telemetry.state = pulse.isTelemetryEnabled ? .on : .off
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit Quackless", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        item.menu = menu
        button.performClick(nil)
        item.menu = nil
    }

    #if canImport(Sparkle)
    @objc private func checkForUpdatesFromMenu() {
        popover.performClose(nil)
        updater?.checkForUpdates()
    }
    #endif

    @objc private func openFeedbackFromMenu() {
        popover.performClose(nil)
        feedbackPresenter.show(errorContext: nil)
    }

    @objc private func toggleTelemetryFromMenu() {
        model.setTelemetryEnabled(!pulse.isTelemetryEnabled)
    }

    @objc private func quitApp() { NSApp.terminate(nil) }

    /// No icon means there is a problem, which the menu bar shows as a warning triangle.
    private func summary(_ status: Status) -> (title: String, icon: QuacklessIcon?) {
        if status.dictationMute {
            if !status.micDriverInstalled { return ("Quackless Microphone Driver Is Not Installed", nil) }
            if status.micPermission == .denied || status.micPermission == .undecided {
                return ("Microphone Access Is Not Allowed", nil)
            }
            if let dictationError = status.dictationError { return (dictationError, nil) }
            if status.dictationMuting { return ("Muting Call While Dictating", .protecting) }
        }
        if status.mode == .off {
            return (status.dictationMute ? "Ready to Mute Calls While Dictating" : "Protection Is Off",
                    status.dictationMute ? .ready : .off)
        }
        switch status.permission {
        case .granted: break
        case .undecided, .denied: return ("Audio Recording Is Not Allowed", nil)
        case .unavailable: return ("This macOS Version Is Not Supported", nil)
        }
        if let error = status.error { return (error, nil) }
        guard status.protecting else { return ("Ready for Your Next Call", .ready) }
        let names = status.callApps.map { model.appName(for: $0) }
        return (names.isEmpty ? "Protection Is Active" : "Protecting \(names.joined(separator: ", ")) Call", .protecting)
    }
}
