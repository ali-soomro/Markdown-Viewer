import Network
import XCTest

/// A web server on 127.0.0.1 for one test, so that tests need no internet.
final class LocalServer: @unchecked Sendable {
    typealias File = (type: String, body: Data)

    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalServer")
    private let files: [String: File]
    private var received: [String] = []

    /// Serves the files by path, such as "/a.png". Call `stop` when done.
    init(_ files: [String: File] = [:]) async throws {
        self.files = files
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.answer($0) }
        try await withCheckedThrowingContinuation { (started: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: started.resume()
                case .failed(let error): started.resume(throwing: error)
                default: return
                }
                listener.stateUpdateHandler = nil
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    /// The address without its scheme, such as "127.0.0.1:50000".
    var host: String { "127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    /// The paths asked for so far. The server cannot answer https, so it lists such a request as "https".
    var requests: [String] { queue.sync { received } }

    func waitForRequest(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<250 where requests.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(requests.isEmpty, "Nothing was requested. \(message)", file: file, line: line)
    }

    private func answer(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data, let first = data.first else { return connection.cancel() }
            // A TLS handshake starts with this byte.
            guard first != 0x16 else {
                self.received.append("https")
                return connection.cancel()
            }
            let words = String(decoding: data, as: UTF8.self).split(separator: " ")
            let path = words.count > 1 ? String(words[1]) : ""
            self.received.append(path)
            let file = self.files[path]
            let head = [
                "HTTP/1.1 \(file == nil ? "404 Not Found" : "200 OK")",
                "Content-Type: \(file?.type ?? "text/plain")",
                "Content-Length: \(file?.body.count ?? 0)",
                "Access-Control-Allow-Origin: *",
                "Connection: close",
            ].joined(separator: "\r\n") + "\r\n\r\n"
            connection.send(content: Data(head.utf8) + (file?.body ?? Data()),
                            completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
