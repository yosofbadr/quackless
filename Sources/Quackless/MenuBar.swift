import AppKit
import QuacklessCore

/// The menu bar icon. It reads and changes state through the same requests as the CLI and Raycast.
@MainActor
final class MenuBar: NSObject, NSMenuDelegate {
    private let agent: Agent
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let titleItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var icon: QuacklessIcon??

    init(agent: Agent) {
        self.agent = agent
        super.init()
        titleItem.isEnabled = false
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        refresh()
    }

    func refresh() {
        let status = agent.status()
        if item.isVisible != status.menuIcon { item.isVisible = status.menuIcon }
        let (title, next) = summary(status)
        titleItem.title = title // The menu may be open, so it has to change with the icon.
        let description = "Quackless: \(title)"
        item.button?.toolTip = description
        item.button?.setAccessibilityLabel(description)
        guard icon != .some(next) else { return }
        icon = .some(next)
        item.button?.image = next?.image(description: description)
            ?? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: description)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        let status = agent.status()
        menu.removeAllItems()
        menu.addItem(titleItem)
        if status.mode != .off, status.permission == .denied || status.permission == .undecided {
            add(to: menu, "Open Privacy Settings…", #selector(openPrivacySettings))
        }
        if status.dictationMute, status.micPermission == .denied || status.micPermission == .undecided {
            add(to: menu, "Open Microphone Privacy Settings…", #selector(openMicPrivacySettings))
        }
        if status.dictationMute, let dictationError = status.dictationError {
            menu.addItem(withTitle: dictationError, action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Keep Other Apps at Full Volume", action: nil, keyEquivalent: "").isEnabled = false
        add(to: menu, "During Calls", #selector(useCalls), on: status.mode == .calls)
        add(to: menu, "Always", #selector(useAlways), on: status.mode == .always)
        add(to: menu, "Off", #selector(useOff), on: status.mode == .off)
        menu.addItem(.separator())
        add(to: menu, "Lock to Mac Microphone", #selector(toggleMicLock), on: status.micLock)
        add(to: menu, "Mute Calls While Dictating", #selector(toggleDictationMute), on: status.dictationMute)
        add(to: menu, "Open at Login", #selector(toggleLogin), on: status.openAtLogin)
        add(to: menu, "Hide Menu Bar Icon", #selector(hideIcon)).toolTip = "Open Quackless again to bring it back"
        menu.addItem(.separator())
        add(to: menu, "Quit Quackless", #selector(quit))
    }

    @discardableResult
    private func add(to menu: NSMenu, _ title: String, _ action: Selector, on: Bool = false) -> NSMenuItem {
        let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        entry.target = self
        entry.state = on ? .on : .off
        return entry
    }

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
        let names = status.callApps.compactMap(appName)
        return (names.isEmpty ? "Protection Is Active" : "Protecting \(names.joined(separator: ", ")) Call", .protecting)
    }

    /// Browsers use the microphone from a helper process, such as com.google.Chrome.helper.
    private func appName(_ bundleID: String) -> String? {
        let main = bundleID.range(of: ".helper", options: .caseInsensitive).map { String(bundleID[..<$0.lowerBound]) }
        for id in [main, bundleID].compactMap({ $0 }) where !id.isEmpty {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                return url.deletingPathExtension().lastPathComponent
            }
        }
        return nil
    }

    @objc private func useCalls() { _ = agent.handle(Request(mode: .calls)) }
    @objc private func useAlways() { _ = agent.handle(Request(mode: .always)) }
    @objc private func useOff() { _ = agent.handle(Request(mode: .off)) }
    @objc private func toggleMicLock() { _ = agent.handle(Request(micLock: !agent.status().micLock)) }
    @objc private func toggleDictationMute() { _ = agent.handle(Request(dictationMute: !agent.status().dictationMute)) }
    @objc private func toggleLogin() { _ = agent.handle(Request(openAtLogin: !agent.status().openAtLogin)) }
    @objc private func hideIcon() { _ = agent.handle(Request(menuIcon: false)) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
    }
    @objc private func openMicPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }
}
