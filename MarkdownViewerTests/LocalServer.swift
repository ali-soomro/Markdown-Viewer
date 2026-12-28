import Foundation
import Network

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

    private func answer(_ connection: NWConnection) {
        connection.start(queue: queue)
        readRequest(on: connection, after: Data())
    }

    /// Answers once the headers are complete. They may arrive in pieces.
    private func readRequest(on connection: NWConnection, after start: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data else { return connection.cancel() }
            let request = start + data
            // A TLS handshake starts with this byte.
            guard request.first != 0x16 else {
                self.received.append("https")
                return connection.cancel()
            }
            guard request.range(of: Data("\r\n\r\n".utf8)) != nil else {
                return self.readRequest(on: connection, after: request)
            }
            let words = String(decoding: request, as: UTF8.self).split(separator: " ")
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
