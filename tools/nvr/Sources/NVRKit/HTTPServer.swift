import Foundation
import Network
import Synchronization

struct HTTPRequest: Sendable {
    let method: String
    /// 요청 줄의 대상 그대로(퍼센트 인코딩 포함).
    let target: String
    let headers: [String: String]
    /// 본문(`Content-Length`만큼). 관리자 페이지의 POST 폼이 쓴다. 없으면 빈 값.
    var body = Data()
    /// 연결의 원격 IPv4 주소. 관리자 페이지가 허용 서브넷을 검사할 때 쓴다. IPv4가 아니면 nil.
    var remoteAddress: IPv4Address?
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
        case 303: "See Other"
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
final class HTTPServer: Sendable {
    typealias Handler = @Sendable (HTTPRequest) -> HTTPResponse

    private static let maxHeaderBytes = 16 * 1024
    /// 본문의 최대 크기. 관리자 페이지 폼만 본문을 쓴다.
    private static let maxBodyBytes = 64 * 1024
    private static let idleTimeout: TimeInterval = 10

    private let host: String
    private let requestedPort: UInt16
    private let handler: Handler
    private let queue = DispatchQueue(label: "nvr.http")
    private let state = Mutex(State())

    private struct State {
        var listener: NWListener?
        var connections: [ObjectIdentifier: NWConnection] = [:]
    }

    init(host: String, port: UInt16, handler: @escaping Handler) {
        self.host = host
        self.requestedPort = port
        self.handler = handler
    }

    /// 리스너가 준비될 때까지 기다리고 실제 포트를 돌려준다.
    func start() async throws -> UInt16 {
        guard let address = IPv4Address(host), address != .any else {
            throw NVRStartError.invalidHost(host)
        }
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(address), port: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        // 원격 모드는 관리자 페이지를 127.0.0.1과 Wi‑Fi 주소의 같은 포트에 연다. Network.framework는 먼저 연 리스너가
        // 재사용을 허락하지 않으면 다른 주소의 같은 포트도 EADDRINUSE로 막는다. 같은 주소·같은 포트는 그래도 막힌다(`portInUse`).
        parameters.allowLocalEndpointReuse = true

        let listener = try NWListener(using: parameters)
        state.withLock { $0.listener = listener }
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
        let (listener, connections) = state.withLock { state in
            defer { state = State() }
            return (state.listener, Array(state.connections.values))
        }
        listener?.cancel()
        connections.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        state.withLock { $0.connections[id] = connection }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                self?.state.withLock { _ = $0.connections.removeValue(forKey: id) }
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
                guard var request = Self.parse(buffer[..<end.lowerBound]) else {
                    idleTimer.cancel()
                    respond(.text(400, "잘못된 요청"), on: connection)
                    return
                }
                // 본문은 `Content-Length`만큼 더 받는다. 다 받기 전에는 유휴 시간 제한을 풀지 않는다.
                guard let length = Self.contentLength(request), length <= Self.maxBodyBytes else {
                    idleTimer.cancel()
                    let tooLarge = Self.contentLength(request) != nil
                    respond(tooLarge ? .text(413, "요청 본문이 너무 큽니다") : .text(400, "잘못된 요청"), on: connection)
                    return
                }
                let bodyStart = end.upperBound
                if buffer.count - bodyStart < length {
                    if isComplete || error != nil {
                        connection.cancel()
                    } else {
                        receive(on: connection, buffer: buffer, idleTimer: idleTimer)
                    }
                    return
                }
                idleTimer.cancel()
                request.body = Data(buffer[bodyStart...].prefix(length))
                request.remoteAddress = Self.remoteIPv4(of: connection)
                // 연결마다 전용 큐에서 돌므로 여기서 파일을 읽어도 다른 연결을 막지 않는다.
                respond(handler(request), on: connection)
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

    /// `Content-Length`(없으면 0). 숫자가 아니거나 음수면 nil.
    private static func contentLength(_ request: HTTPRequest) -> Int? {
        guard let value = request.headers["content-length"] else { return 0 }
        guard let length = Int(value), length >= 0 else { return nil }
        return length
    }

    /// 연결의 원격 주소(IPv4일 때만).
    private static func remoteIPv4(of connection: NWConnection) -> IPv4Address? {
        guard case .hostPort(host: .ipv4(let address), port: _) = connection.endpoint else { return nil }
        return address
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
private final class Once: Sendable {
    private let done = Mutex(false)

    func run(_ body: () -> Void) {
        let shouldRun = done.withLock { done in
            defer { done = true }
            return !done
        }
        if shouldRun { body() }
    }
}
