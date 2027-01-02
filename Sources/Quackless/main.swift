import AppKit
import QuacklessCore

// A client that hangs up early must not end the app. SO_NOSIGPIPE cannot be set once it has.
signal(SIGPIPE, SIG_IGN)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let agent: Agent
    private let server: ControlServer
    private let pulse: AppPulse
    #if canImport(Sparkle)
    private var updater: AppUpdater?
    #endif
    private var menuBar: MenuBar?
    private var signals: [DispatchSourceSignal] = []

    init(agent: Agent, server: ControlServer, pulse: AppPulse) {
        self.agent = agent
        self.server = server
        self.pulse = pulse
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenuIfNeeded()
        pulse.recordDailyActiveIfNeeded()
        #if canImport(Sparkle)
        let updater = AppUpdater()
        self.updater = updater
        let menuBar = MenuBar(agent: agent, pulse: pulse, updater: updater)
        #else
        let menuBar = MenuBar(agent: agent, pulse: pulse)
        #endif
        self.menuBar = menuBar
        agent.onUpdate = { MainActor.assumeIsolated { menuBar.refresh() } }
        agent.start()
        signals = [SIGTERM, SIGINT].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            source.resume()
            return source
        }
    }

    private func installEditMenuIfNeeded() {
        guard NSApp.mainMenu == nil else { return }
        let mainMenu = NSMenu()
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }

    /// Opening the app again is how a hidden icon comes back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        _ = agent.handle(Request(menuIcon: true))
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        agent.stop()
        server.stop()
    }
}

do {
    let directory = Home.directory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let pulse = AppPulse.shared
    let agent = Agent(directory: directory, pulse: pulse)
    let server = ControlServer(path: Home.socketPath) { agent.handle($0) }
    try server.start()
    let delegate = MainActor.assumeIsolated { AppDelegate(agent: agent, server: server, pulse: pulse) }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
} catch {
    FileHandle.standardError.write(Data("Quackless could not start: \(error)\n".utf8))
    exit(1)
}
