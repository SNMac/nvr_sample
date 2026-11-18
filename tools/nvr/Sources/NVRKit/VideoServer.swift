import Foundation

/// HLS 출력 폴더를 GET으로만 내주는 영상 서버.
struct VideoServer: Sendable {
    /// 심볼릭 링크를 푼 HLS 출력 폴더.
    private let root: URL
    /// 실시간 채널(예: `nvr-1/ch1`)을 지금 송출하고 있는지. 멈춘 채널의 목록은 내주지 않는다.
    private let isLive: @Sendable (String) -> Bool

    init(hlsRoot: URL, isLive: @escaping @Sendable (String) -> Bool) {
        root = hlsRoot.resolvingSymlinksInPath().standardizedFileURL
        self.isLive = isLive
    }

    func handle(_ request: HTTPRequest) -> HTTPResponse {
        // 읽기 전용이다. 파일을 쓰거나 지우는 요청이 들어올 틈을 두지 않는다.
        guard request.method == "GET" else {
            return .text(405, "GET만 받습니다", headers: [("Allow", "GET")])
        }
        let file: URL
        switch resolve(request.target) {
        case .success(let url): file = url
        case .failure(let rejection): return rejection.response
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              let body = try? Data(contentsOf: file)
        else { return .text(404, "없는 경로입니다") }

        var headers = [("Content-Type", Self.contentType(for: file.pathExtension))]
        if let channel = Self.liveChannel(ofPlaylist: file, under: root) {
            // 멈춘 채널은 목록이 없는 것처럼 답한다. 앱이 "영상을 받을 수 없음"으로 구분한다(F-공통-04).
            guard isLive(channel) else { return .text(404, "송출하지 않는 채널입니다") }
            headers.append(("Cache-Control", "no-cache"))
        }
        return HTTPResponse(status: 200, headers: headers, body: body)
    }

    private struct Rejection: Error {
        let response: HTTPResponse
        static let badRequest = Rejection(response: .text(400, "잘못된 경로입니다"))
        static let forbidden = Rejection(response: .text(403, "허용하지 않는 경로입니다"))
    }

    /// 요청 대상을 폴더 안의 파일 경로로 바꾼다. 폴더 밖을 가리키면 거절한다.
    private func resolve(_ target: String) -> Result<URL, Rejection> {
        // origin-form(`/...`)만 받는다. `http://...`·`file://...` 같은 절대 형식은 거절.
        guard target.hasPrefix("/") else { return .failure(.badRequest) }
        let rawPath = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
        guard let path = rawPath.removingPercentEncoding, !path.contains("\0"), !path.contains("\\") else {
            return .failure(.badRequest)
        }
        let components = path.split(separator: "/")
        if components.contains(where: { $0 == ".." || $0 == "." }) { return .failure(.forbidden) }

        let candidate = components.reduce(root) { $0.appendingPathComponent(String($1)) }
        // 심볼릭 링크를 푼 뒤에도 폴더 안이어야 한다.
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path == root.path || resolved.path.hasPrefix(root.path + "/") else {
            return .failure(.forbidden)
        }
        return .success(resolved)
    }

    private static func contentType(for pathExtension: String) -> String {
        switch pathExtension.lowercased() {
        case "m3u8": "application/vnd.apple.mpegurl"
        case "m4s", "mp4": "video/mp4"
        default: "application/octet-stream"
        }
    }

    /// 실시간 송출 목록(`live/<deviceId>/ch<번호>/` 아래의 `.m3u8`)이면 그 채널(`nvr-1/ch1`).
    /// 실시간 목록은 계속 갱신되므로 캐시하지 않게 한다.
    private static func liveChannel(ofPlaylist file: URL, under root: URL) -> String? {
        let livePrefix = root.appendingPathComponent("live").path + "/"
        guard file.pathExtension.lowercased() == "m3u8", file.path.hasPrefix(livePrefix) else { return nil }
        let parts = file.path.dropFirst(livePrefix.count).split(separator: "/")
        guard parts.count >= 3 else { return nil }
        return "\(parts[0])/\(parts[1])"
    }
}
