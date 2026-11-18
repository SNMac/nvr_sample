import Foundation
import Network

struct HTTPRequest: Sendable {
    let method: String
    /// 요청 줄의 대상 그대로(퍼센트 인코딩 포함).
    let target: String
    let headers: [String: String]
}

struct HTTPResponse: Sendable {
    var status: Int
    var headers: [(String, String)] = []
    var body = Data()

    static func text(_ status: Int, _ message: String, headers: [(String, String)] = []) -> HTTPResponse {
        HTTPResponse(
            status: status,
            headers: [("Content-Type", "text/plain; charset=utf-8")] + headers,
            body: Data((message + "\n").utf8))
    }

    func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 413: "Content Too Large"
        default: "Error"
        }
    }
}

/// `NWListener` 위의 최소 HTTP. 연결마다 요청 하나를 처리하고 닫는다.
/// 지정한 IPv4 주소에만 연다(`0.0.0.0`·`::`로 열지 않는다).
final class HTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) -> HTTPResponse

    private static let maxHeaderBytes = 16 * 1024
    private static let idleTimeout: TimeInterval = 10

    private let host: String
    private let requestedPort: UInt16
    private let handler: Handler
    private let queue = DispatchQueue(label: "nvr.http")
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(host: String, port: UInt16, handler: @escaping Handler) {
        self.host = host
        self.requestedPort = port
        self.handler = handler
    }

    /// 리스너가 준비될 때까지 기다리고 실제 포트를 돌려준다.
    func start() async throws -> UInt16 {
        guard let address = IPv4Address(host), host != "0.0.0.0" else {
            throw NVRStartError.invalidHost(host)
        }
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(address), port: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        parameters.allowLocalEndpointReuse = false

        let listener = try NWListener(using: parameters)
        lock.withLock { self.listener = listener }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }

        let host = self.host
        let requestedPort = self.requestedPort
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { continuation.resume(returning: listener.port?.rawValue ?? requestedPort) }
                case .failed(let error), .waiting(let error):
                    listener.cancel()
                    once.run {
                        if case .posix(.EADDRINUSE) = error {
                            continuation.resume(throwing: NVRStartError.portInUse(host: host, port: requestedPort))
                        } else {
                            continuation.resume(throwing: NVRStartError.listenFailed(
                                host: host, port: requestedPort, reason: "\(error)"))
                        }
                    }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        let (listener, connections) = lock.withLock {
            let result = (self.listener, Array(self.connections.values))
            self.listener = nil
            self.connections = [:]
            return result
        }
        listener?.cancel()
        connections.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        lock.withLock { connections[id] = connection }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                self?.lock.withLock { _ = self?.connections.removeValue(forKey: id) }
            default:
                break
            }
        }
        // 연결마다 직렬 큐를 따로 둔다. 전역 동시 큐는 스레드가 모자라면 늦게 돌 수 있어 쓰지 않는다.
        let connectionQueue = DispatchQueue(label: "nvr.http.connection")
        // 요청 헤더를 보내지 않고 붙잡고 있는 연결을 정리한다. 헤더를 다 받으면 푼다(응답 전송은 끊지 않는다).
        let idleTimer = IdleTimer(on: connectionQueue, after: Self.idleTimeout) { connection.cancel() }
        connection.start(queue: connectionQueue)
        receive(on: connection, buffer: Data(), idleTimer: idleTimer)
    }

    private func receive(on connection: NWConnection, buffer: Data, idleTimer: IdleTimer) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                idleTimer.cancel()
                let head = buffer[..<end.lowerBound]
                // 연결마다 전용 큐에서 돌므로 여기서 파일을 읽어도 다른 연결을 막지 않는다.
                let response = Self.parse(head).map(handler) ?? .text(400, "잘못된 요청")
                respond(response, on: connection)
            } else if buffer.count > Self.maxHeaderBytes {
                idleTimer.cancel()
                respond(.text(413, "요청 헤더가 너무 큽니다"), on: connection)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                receive(on: connection, buffer: buffer, idleTimer: idleTimer)
            }
        }
    }

    private func respond(_ response: HTTPResponse, on connection: NWConnection) {
        connection.send(content: response.serialized(), contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func parse(_ head: Data) -> HTTPRequest? {
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
        }
        return HTTPRequest(method: String(requestLine[0]), target: String(requestLine[1]), headers: headers)
    }
}

/// 연결의 유휴 시간 제한. 만든 큐에서만 다루므로 따로 잠그지 않는다.
private final class IdleTimer: @unchecked Sendable {
    private let item: DispatchWorkItem

    init(on queue: DispatchQueue, after seconds: TimeInterval, _ action: @escaping @Sendable () -> Void) {
        item = DispatchWorkItem(block: action)
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    func cancel() { item.cancel() }
}

/// 연속체를 한 번만 재개하기 위한 잠금.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        let shouldRun = lock.withLock {
            defer { done = true }
            return !done
        }
        if shouldRun { body() }
    }
}
