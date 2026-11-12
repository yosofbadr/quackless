import Foundation
import QuacklessCore

signal(SIGPIPE, SIG_IGN)

func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data("quackless: \(message)\n".utf8))
    exit(code)
}

do {
    switch try CLI.parse(Array(CommandLine.arguments.dropFirst())) {
    case .help:
        print(CLI.help)
    case let .send(request, json):
        let fd: Int32
        do {
            fd = try UnixSocket.connect(to: Home.socketPath)
        } catch let error as POSIXError where error.code == .ENOENT || error.code == .ECONNREFUSED {
            fail("Quackless is not running. Open the app first.", 3)
        }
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
