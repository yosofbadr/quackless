import Foundation
import QuacklessCore

signal(SIGPIPE, SIG_IGN)

func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data("quackless: \(message)\n".utf8))
    exit(code)
}

/// Opens the app this command was installed with. Only a copy inside Quackless.app can do this.
func openApp() -> Bool {
    guard let own = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return false }
    let app = own.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard app.pathExtension == "app" else { return false }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", app.path]
    guard (try? open.run()) != nil else { return false }
    open.waitUntilExit()
    return open.terminationStatus == 0
}

/// Connects to the app. Reading the status never opens it; every other command does.
func connect(for request: Request) throws -> Int32 {
    var deadline: Date?
    while true {
        do {
            return try UnixSocket.connect(to: Home.socketPath)
        } catch let error as POSIXError where error.code == .ENOENT || error.code == .ECONNREFUSED {
            if let deadline {
                if Date() > deadline { fail("Quackless did not start.", 3) }
            } else {
                guard request != Request(), openApp() else { fail("Quackless is not running. Open it with `quackless on`.", 3) }
                deadline = Date() + 10
            }
            usleep(100_000)
        }
    }
}

do {
    switch try CLI.parse(Array(CommandLine.arguments.dropFirst())) {
    case .help:
        print(CLI.help)
    case let .send(request, json):
        let fd = try connect(for: request)
        defer { close(fd) }
        UnixSocket.setTimeout(fd, seconds: 3)
        UnixSocket.writeLine(fd, try JSONEncoder().encode(request))
        guard let status = try? JSONDecoder().decode(Status.self, from: UnixSocket.readLine(fd)) else {
            fail("Quackless gave no usable answer.", 1)
        }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(status), as: UTF8.self))
        } else {
            print(CLI.describe(status))
        }
        exit(CLI.exitCode(for: request, status))
    }
} catch let error as UsageError {
    fail("\(error.message). Run `quackless help`.", 2)
} catch {
    fail(error.localizedDescription, 1)
}
