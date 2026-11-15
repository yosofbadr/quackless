import AppKit
import QuacklessCore

// A client that hangs up early must not end the app. SO_NOSIGPIPE cannot be set once it has.
signal(SIGPIPE, SIG_IGN)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let agent: Agent
    private let server: ControlServer
    private var menuBar: MenuBar?
    private var signals: [DispatchSourceSignal] = []

    init(agent: Agent, server: ControlServer) {
        self.agent = agent
        self.server = server
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menuBar = MenuBar(agent: agent)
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
    let agent = Agent(directory: directory)
    let server = ControlServer(path: Home.socketPath) { agent.handle($0) }
    try server.start()
    let delegate = MainActor.assumeIsolated { AppDelegate(agent: agent, server: server) }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
} catch {
    FileHandle.standardError.write(Data("Quackless could not start: \(error)\n".utf8))
    exit(1)
}
