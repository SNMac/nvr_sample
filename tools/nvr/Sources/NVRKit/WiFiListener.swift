import Foundation
import Synchronization

/// Wi‑Fi 주소를 따라가는 리스너. 영상 서버와 원격 관리자 페이지를 Wi‑Fi 주소에 열고, 켠 뒤 주소가 바뀌면
/// 새 주소로 다시 연다. 포트는 처음 연 포트를 계속 쓴다(앱 실행 명령과 원격 관리자 페이지의 포트가 바뀌지 않게).
final class WiFiListener: Sendable {
    enum Status: Sendable, Equatable {
        case open(host: String)
        /// 인터페이스에 IPv4 주소가 없어 닫았다.
        case noAddress
        /// 새 주소에 열지 못했다. 다음 확인 때 다시 연다.
        case failed(host: String, reason: String)
    }

    private struct State {
        var server: HTTPServer?
        /// 마지막으로 읽은 주소(nil이면 주소 없음).
        var host: String?
        var status = Status.noAddress
        var port: UInt16 = 0
        var monitor: Task<Void, Never>?
        var stopped = false
    }

    private let readHost: @Sendable () throws -> String
    private let handler: HTTPServer.Handler
    private let interval: Duration
    private let onChange: @Sendable (String?) -> Void
    /// 로그에 쓰는 이름(예: 영상 서버, 원격 관리자 페이지).
    private let name: String
    private let state = Mutex(State())

    init(
        readHost: @escaping @Sendable () throws -> String, handler: @escaping HTTPServer.Handler,
        interval: Duration, onChange: @escaping @Sendable (String?) -> Void, name: String = "영상 서버"
    ) {
        self.readHost = readHost
        self.handler = handler
        self.interval = interval
        self.onChange = onChange
        self.name = name
    }

    var status: Status { state.withLock { $0.status } }
    var port: UInt16 { state.withLock { $0.port } }

    /// 켤 때: 주소를 읽어 연다. 주소가 없거나 열 수 없으면 던진다. 실제 포트를 돌려준다.
    func open(port requestedPort: UInt16) async throws -> UInt16 {
        let host = try readHost()
        let server = HTTPServer(host: host, port: requestedPort, handler: handler)
        let port = try await server.start()
        state.withLock {
            $0.server = server
            $0.host = host
            $0.status = .open(host: host)
            $0.port = port
        }
        return port
    }

    /// 주소 확인을 시작한다.
    func startMonitoring() {
        let interval = self.interval
        let task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await self.check()
            }
        }
        state.withLock { $0.monitor = task }
    }

    func stop() {
        let (server, monitor) = state.withLock { state in
            state.stopped = true
            defer { state.server = nil; state.monitor = nil }
            return (state.server, state.monitor)
        }
        monitor?.cancel()
        server?.stop()
    }

    private func check() async {
        let host = try? readHost()
        let (previous, status, port, stopped) = state.withLock { ($0.host, $0.status, $0.port, $0.stopped) }
        guard !stopped else { return }
        if host == previous {
            // 같은 주소인데 지난번에 열지 못했으면 다시 해 본다.
            guard case .failed = status, let host else { return }
            await reopen(host: host, port: port, announceFailure: false)
            return
        }
        let old = state.withLock { state in
            state.host = host
            defer { state.server = nil }
            return state.server
        }
        old?.stop()
        guard let host else {
            state.withLock { $0.status = .noAddress }
            onChange(nil)
            return
        }
        await reopen(host: host, port: port, announceFailure: true)
    }

    private func reopen(host: String, port: UInt16, announceFailure: Bool) async {
        let server = HTTPServer(host: host, port: port, handler: handler)
        do {
            _ = try await server.start()
        } catch {
            state.withLock { $0.status = .failed(host: host, reason: "\(error)") }
            if announceFailure {
                Self.log("새 주소 \(host):\(port)에 \(name)를 열지 못했습니다(\(error)). 몇 초마다 다시 해 봅니다")
            }
            return
        }
        let keep = state.withLock { state in
            // 그사이 끄거나 주소가 또 바뀌었으면 버린다.
            guard !state.stopped, state.host == host else { return false }
            state.server = server
            state.status = .open(host: host)
            return true
        }
        guard keep else {
            server.stop()
            return
        }
        onChange("\(host):\(port)")
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
