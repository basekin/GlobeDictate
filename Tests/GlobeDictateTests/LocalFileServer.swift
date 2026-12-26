import Foundation
import Network

/// A tiny HTTP server on this Mac for download tests. Can break off and misbehave on request.
final class LocalFileServer: @unchecked Sendable {
    enum Behaviour {
        case normal
        /// Closes the connection after this many bytes of the body.
        case breakOff(after: Int)
        case ignoreRanges
        /// A page of another length, as in networks that ask for a login first.
        case loginPage
        /// The file and more, without saying how much.
        case endless
        /// Sends one piece of this many bytes and then nothing more.
        case stall(after: Int)
        case status(Int)
        /// Answers as usual, but not before `release`.
        case held
    }

    struct Request: Equatable {
        let path: String
        let range: String?
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "local-file-server")
    private var files: [String: Data]
    private var behaviours: [Behaviour] = []
    private var log: [Request] = []
    private var heads: [String] = []
    private var extraHeaders = ""
    private var stalled: [NWConnection] = []
    private var held: [() -> Void] = []

    /// `files` by the last part of their path.
    init(files: [String: Data]) throws {
        self.files = files
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
    }

    func start() async -> URL {
        await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                guard case .ready = state else { return }
                listener.stateUpdateHandler = nil
                continuation.resume()
            }
            listener.start(queue: queue)
        }
        return URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
    }

    func stop() { listener.cancel() }

    var requests: [Request] { queue.sync { log } }

    /// Every request as it came, with all its headers.
    var requestHeads: [String] { queue.sync { heads } }

    /// Lines for the head of every answer, each with its line end.
    func add(headers: String) { queue.sync { extraHeaders = headers } }

    /// For the next requests, one each; `.normal` after that.
    func behave(_ next: Behaviour...) { queue.sync { behaviours = next } }

    /// Sends the answers that were held back.
    func release() {
        queue.sync {
            held.forEach { $0() }
            held = []
        }
    }

    func replace(_ name: String, with data: Data) { queue.sync { files[name] = data } }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, _, error in
            guard let data, error == nil else { return connection.cancel() }
            let request = soFar + data
            guard request.range(of: Data("\r\n\r\n".utf8)) != nil else { return read(connection, request) }
            answer(connection, String(decoding: request, as: UTF8.self))
        }
    }

    private func answer(_ connection: NWConnection, _ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let path = lines[0].split(separator: " ")[1]
        let range = lines.first { $0.lowercased().hasPrefix("range: ") }.map { String($0.dropFirst(7)) }
        heads.append(request)
        log.append(Request(path: String(path), range: range))
        let behaviour = behaviours.isEmpty ? .normal : behaviours.removeFirst()

        guard let file = files[path.split(separator: "/").last.map(String.init) ?? ""] else {
            return send(connection, "404 Not Found", Data())
        }
        var status = "200 OK"
        var headers = ""
        var body = file
        if let range, let start = Int(range.dropFirst("bytes=".count).dropLast()) {
            if start >= file.count {
                return send(connection, "416 Range Not Satisfiable", Data())
            }
            status = "206 Partial Content"
            headers = "Content-Range: bytes \(start)-\(file.count - 1)/\(file.count)\r\n"
            body = file.dropFirst(start)
        }
        switch behaviour {
        case .normal: send(connection, status, body, headers)
        case .held:
            held.append { [self, status, body, headers] in send(connection, status, body, headers) }
        case .ignoreRanges: send(connection, "200 OK", file)
        case .loginPage: send(connection, "200 OK", Data("<html>Welcome</html>".utf8))
        case .endless: send(connection, "200 OK", file + file, saysLength: false)
        case .status(let code): send(connection, "\(code) No", Data())
        case .breakOff(let count): send(connection, status, body, headers, only: count)
        case .stall(let count):
            stalled.append(connection)
            send(connection, status, body, headers, only: count, closes: false)
        }
    }

    private func send(
        _ connection: NWConnection, _ status: String, _ body: Data, _ headers: String = "",
        only count: Int? = nil, closes: Bool = true, saysLength: Bool = true
    ) {
        let length = saysLength ? "Content-Length: \(body.count)\r\n" : ""
        let head = "HTTP/1.1 \(status)\r\n\(length)\(headers)\(extraHeaders)Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body.prefix(count ?? body.count), completion: .contentProcessed { [queue] _ in
            guard closes else { return }
            // URLSession may drop what it has not handed over yet when the connection breaks.
            queue.asyncAfter(deadline: .now() + (count == nil ? 0 : 0.2)) {
                connection.send(content: nil, contentContext: .finalMessage, completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        })
    }
}
