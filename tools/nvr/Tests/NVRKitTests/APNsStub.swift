import Foundation
import Synchronization

/// 진짜 APNs 대신 답하는 가짜. 도구가 보낸 요청을 기기 토큰별로 기록하고, 정해 둔 응답을 돌려준다.
/// Swift Testing은 테스트를 병렬로 돌리므로 기록과 응답은 테스트마다 다른 기기 토큰으로 나눈다.
final class APNsStub: URLProtocol {
    struct Recorded: Sendable {
        let request: URLRequest
        let body: Data

        func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }
    }

    private struct Reply: Sendable {
        var status: Int
        var body: Data
    }

    private struct Entry: Sendable {
        var reply = Reply(status: 200, body: Data())
        var requests: [Recorded] = []
    }

    private static let registry = Mutex<[String: Entry]>([:])

    /// 모든 요청을 이 가짜로 보내는 세션 설정. 진짜 망으로 나가지 않는다.
    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [APNsStub.self]
        return configuration
    }

    /// 테스트마다 쓰는 무작위 기기 토큰(16진수 64자).
    static func newDeviceToken() -> String {
        (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    /// 이 기기 토큰으로 온 요청에 줄 응답. 정하지 않으면 200, 빈 본문.
    static func reply(to deviceToken: String, status: Int, body: String) {
        registry.withLock { $0[deviceToken, default: Entry()].reply = Reply(status: status, body: Data(body.utf8)) }
    }

    /// 이 기기 토큰으로 온 요청들.
    static func requests(for deviceToken: String) -> [Recorded] {
        registry.withLock { $0[deviceToken]?.requests ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        // URLProtocol에는 본문이 `httpBody`가 아니라 스트림으로 온다.
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        }
        let token = url.lastPathComponent
        let recorded = Recorded(request: request, body: body)
        let reply = Self.registry.withLock { registry in
            registry[token, default: Entry()].requests.append(recorded)
            return registry[token]!.reply
        }
        let response = HTTPURLResponse(
            url: url, statusCode: reply.status, httpVersion: "HTTP/2",
            headerFields: ["apns-id": UUID().uuidString])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension Admin {
    static func get(_ path: String, port: UInt16) throws -> RawResponse {
        try RawHTTP.send("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n", port: port)
    }

    /// 브라우저처럼 폼을 `application/x-www-form-urlencoded`로 보낸다(공백은 `+`).
    static func postForm(
        _ path: String, _ fields: [(String, String)], port: UInt16, origin: String? = nil
    ) throws -> RawResponse {
        var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127)))
        allowed.insert(charactersIn: "*-._ ")
        let body = fields.map { name, value in
            let encode = { (text: String) in
                text.addingPercentEncoding(withAllowedCharacters: allowed)!.replacingOccurrences(of: " ", with: "+")
            }
            return "\(encode(name))=\(encode(value))"
        }.joined(separator: "&")
        let originLine = origin.map { "Origin: \($0)\r\n" } ?? ""
        return try RawHTTP.send(
            "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\(originLine)"
                + "Content-Type: application/x-www-form-urlencoded\r\n"
                + "Content-Length: \(body.utf8.count)\r\n\r\n\(body)",
            port: port)
    }
}
