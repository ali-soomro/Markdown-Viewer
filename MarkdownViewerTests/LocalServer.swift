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
            let text = String(decoding: request, as: UTF8.self)
            let words = text.split(separator: " ")
            let path = words.count > 1 ? String(words[1]) : ""
            self.received.append(path)
            let file = self.files[path]
            var body = file?.body ?? Data()
            var head = ["HTTP/1.1 \(file == nil ? "404 Not Found" : "200 OK")"]
            if let range = Self.range(in: text, of: body.count) { // WebKit loads media in parts.
                head = ["HTTP/1.1 206 Partial Content",
                        "Content-Range: bytes \(range.lowerBound)-\(range.upperBound - 1)/\(body.count)"]
                body = body.subdata(in: range)
            }
            head += [
                "Content-Type: \(file?.type ?? "text/plain")",
                "Content-Length: \(body.count)",
                "Accept-Ranges: bytes",
                "Access-Control-Allow-Origin: *",
                "Connection: close",
            ]
            connection.send(content: Data((head.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body,
                            completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    /// The part of a file asked for with a header such as "Range: bytes=0-1" or "Range: bytes=100-".
    private static func range(in request: String, of size: Int) -> Range<Int>? {
        guard let match = request.firstMatch(of: /(?i)\r\nrange: *bytes=(\d+)-(\d*)\r\n/),
              let start = Int(match.1), start < size else { return nil }
        return start..<min((Int(match.2) ?? size - 1) + 1, size)
    }
}
