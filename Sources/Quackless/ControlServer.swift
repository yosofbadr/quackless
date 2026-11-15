import Foundation
import QuacklessCore

/// A Unix socket only this user can open. One JSON request per connection, one JSON reply.
final class ControlServer {
    private let path: String
    private let handler: (Request) -> Status
    private var source: DispatchSourceRead?

    init(path: String, handler: @escaping (Request) -> Status) {
        self.path = path
        self.handler = handler
    }

    func start() throws {
        if let probe = try? UnixSocket.connect(to: path) {
            close(probe)
            throw POSIXError(.EADDRINUSE)
        }
        unlink(path)
        let fd = try UnixSocket.open()
        let previousMask = umask(0o177)
        defer { umask(previousMask) }
        let bound = try UnixSocket.withAddress(path) { bind(fd, $0, $1) }
        guard bound == 0, listen(fd, 64) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            close(fd)
            throw POSIXError(code)
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            DispatchQueue.global(qos: .userInitiated).async { self?.serve(client) }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func stop() {
        source?.cancel()
        unlink(path)
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        UnixSocket.setTimeout(client, seconds: 2)
        guard let request = try? JSONDecoder().decode(Request.self, from: UnixSocket.readLine(client)) else {
            UnixSocket.writeLine(client, Data(#"{"invalid":"Expected one JSON object per line"}"#.utf8))
            return
        }
        let status = DispatchQueue.main.sync { handler(request) }
        UnixSocket.writeLine(client, (try? JSONEncoder().encode(status)) ?? Data())
    }
}
