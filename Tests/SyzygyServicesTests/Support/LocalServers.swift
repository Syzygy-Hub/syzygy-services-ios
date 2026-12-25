import Foundation
import Network

struct ServerRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
}

enum ServerReply: Sendable {
    case respond(status: Int, headers: [String: String] = [:], body: String = "")
    /// Sends headers promising more body than it delivers, then stays open.
    case stall
    case hang
}

/// A minimal HTTP/1.1 server on the loopback interface.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
final class LocalHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.http")
    private let handler: @Sendable (ServerRequest, Int) -> ServerReply
    private let log = Locked<[ServerRequest]>([])
    private let connections = Locked<[NWConnection]>([])

    var requests: [ServerRequest] { log.value }
    var url: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    init(_ handler: @escaping @Sendable (ServerRequest, Int) -> ServerReply) async throws {
        self.handler = handler
        listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connections.mutate { $0.append(connection) }
            connection.start(queue: queue)
            read(connection, Data())
        }
        try await listener.startAndWait(queue: queue)
    }

    func stop() {
        listener.cancel()
        connections.value.forEach { $0.cancel() }
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, error == nil else { return }
            let total = buffer + (data ?? Data())
            if let request = Self.parse(total) {
                reply(to: request, on: connection)
            } else if !done {
                read(connection, total)
            }
        }
    }

    private static func parse(_ data: Data) -> ServerRequest? {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let start = head[0].split(separator: " ").map(String.init)
        var headers: [String: String] = [:]
        for line in head.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = Data(data[split.upperBound...])
        guard start.count > 1, body.count >= Int(headers["content-length"] ?? "0") ?? 0 else { return nil }
        return ServerRequest(method: start[0], path: start[1], headers: headers, body: body)
    }

    private func reply(to request: ServerRequest, on connection: NWConnection) {
        let number = log.mutate { requests -> Int in
            requests.append(request)
            return requests.count
        }
        switch handler(request, number) {
        case .hang:
            return
        case .stall:
            let partial = "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\npartial"
            connection.send(content: Data(partial.utf8), completion: .idempotent)
        case let .respond(status, headers, body):
            var head = "HTTP/1.1 \(status) Status\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n"
            headers.forEach { head += "\($0.key): \($0.value)\r\n" }
            connection.send(
                content: Data((head + "\r\n" + body).utf8),
                completion: .contentProcessed { _ in connection.cancel() }
            )
        }
    }
}

/// A WebSocket echo server on the loopback interface.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
final class LocalWebSocketServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.websocket")
    private let connections = Locked<[NWConnection]>([])
    let handshakeHeaders = Locked<[[String: String]]>([])

    var accepted: Int { handshakeHeaders.value.count }
    var url: URL { URL(string: "ws://127.0.0.1:\(listener.port?.rawValue ?? 0)")! }

    init() async throws {
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        let log = handshakeHeaders
        options.setClientRequestHandler(queue) { _, headers in
            let map = Dictionary(headers.map { ($0.name.lowercased(), $0.value) }) { first, _ in first }
            log.mutate { $0.append(map) }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connections.mutate { $0.append(connection) }
            connection.start(queue: queue)
            echo(connection)
        }
        try await listener.startAndWait(queue: queue)
    }

    /// Drops every open connection without a close handshake.
    func dropAll() {
        connections.mutate { open in
            open.forEach { $0.forceCancel() }
            open.removeAll()
        }
    }

    func stop() {
        listener.cancel()
        dropAll()
    }

    private func echo(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, error == nil, let context,
                  let metadata = context.protocolMetadata.first as? NWProtocolWebSocket.Metadata else { return }
            guard let data, metadata.opcode == .text || metadata.opcode == .binary else {
                if metadata.opcode != .close { echo(connection) }
                return
            }
            let reply = NWProtocolWebSocket.Metadata(opcode: metadata.opcode)
            connection.send(
                content: data,
                contentContext: NWConnection.ContentContext(identifier: "echo", metadata: [reply]),
                completion: .idempotent
            )
            echo(connection)
        }
    }
}

@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
extension NWListener {
    func startAndWait(queue: DispatchQueue) async throws {
        let resumed = Locked(false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            stateUpdateHandler = { state in
                let result: Result<Void, any Error>
                switch state {
                case .ready: result = .success(())
                case .failed(let error): result = .failure(error)
                default: return
                }
                if resumed.mutate({ done in
                    defer { done = true }
                    return !done
                }) {
                    continuation.resume(with: result)
                }
            }
            start(queue: queue)
        }
    }
}
