import Foundation

/// 관리자 페이지(127.0.0.1:8081). 채널별 송출 상태와 정지·다시 시작, 앱 실행 명령.
struct AdminPage: Sendable {
    let access: AdminAccess
    let channels: [LiveChannel]
    let streamer: LiveStreamer
    let videoListener: WiFiListener
    let sender: NotificationSender

    func handle(_ request: HTTPRequest) -> HTTPResponse {
        guard access.allows(request.remoteAddress) else { return .text(403, "허용하지 않는 곳에서 온 요청입니다") }
        guard let host = request.headers["host"], access.allowedHosts().contains(Self.hostname(host)) else {
            return .text(403, "허용하지 않는 주소입니다")
        }
        let path = request.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
        switch request.method {
        case "GET":
            guard path == "/" else { return getSubpage(String(path)) ?? .text(404, "없는 경로입니다") }
            return HTTPResponse(
                status: 200,
                headers: [("Content-Type", "text/html; charset=utf-8"), ("Cache-Control", "no-store")],
                body: Data(page().utf8))
        case "POST":
            // 다른 사이트의 페이지가 이 페이지로 폼을 보내지 못하게 한다.
            if let origin = request.headers["origin"], origin != "http://\(host)" {
                return .text(403, "다른 사이트에서 보낸 요청은 받지 않습니다")
            }
            return postSubpage(String(path), body: request.body) ?? control(String(path))
        default:
            return .text(405, "GET과 POST만 받습니다", headers: [("Allow", "GET, POST")])
        }
    }

    /// `POST /live/<deviceId>/ch<번호>/stop|start`
    private func control(_ path: String) -> HTTPResponse {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0].isEmpty, parts[1] == "live" else { return .text(404, "없는 경로입니다") }
        let channel = "\(parts[2])/\(parts[3])"
        let found = switch parts[4] {
        case "stop": streamer.stop(channel)
        case "start": streamer.start(channel)
        default: false
        }
        guard found else { return .text(404, "없는 채널입니다") }
        return HTTPResponse(status: 303, headers: [("Location", "/")])
    }

    private func page() -> String {
        let rows = channels.map { channel in
            let path = Self.escape(channel.livePath)
            let status = streamer.status(channel.livePath) ?? .stoppedByAdmin
            let (state, action, button) = switch status {
            case .streaming: ("송출 중", "stop", "정지")
            case .restarting: ("다시 띄우는 중", "stop", "정지")
            case .stoppedByAdmin: ("멈춤", "start", "다시 시작")
            case .crashLoop: ("멈춤(ffmpeg가 곧바로 끝나기를 되풀이함)", "start", "다시 시작")
            }
            let stateClass = status.isLive ? "on" : "off"
            return """
                <tr data-channel="\(path)">
                <td>\(Self.escape(channel.displayName))</td>
                <td class="\(stateClass)">\(state)</td>
                <td><form method="post" action="/live/\(path)/\(action)"><button>\(button)</button></form></td>
                </tr>
                """
        }.joined(separator: "\n")

        let appRun = switch videoListener.status {
        case .open(let host):
            "<p><code>\(Self.escape(NVRServer.appRunCommand(videoAddress: "\(host):\(videoListener.port)")))</code></p>"
        case .noAddress:
            "<p class=\"off\">Wi‑Fi 인터페이스에 IPv4 주소가 없습니다. 영상 서버를 닫았습니다. 주소가 생기면 다시 엽니다.</p>"
        case .failed(let host, let reason):
            "<p class=\"off\">새 주소 \(Self.escape(host)):\(videoListener.port)에 영상 서버를 열지 못했습니다. 다시 해 보는 중입니다. (\(Self.escape(reason)))</p>"
        }

        return """
            <!doctype html>
            <html lang="ko">
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="refresh" content="5">
            <title>NVR 시연 도구</title>
            <style>
            body { font-family: -apple-system, sans-serif; margin: 24px; max-width: 720px; color: #1d1d1f; }
            h1 { font-size: 22px; } h2 { font-size: 17px; margin-top: 28px; }
            table { border-collapse: collapse; width: 100%; }
            td { padding: 8px 12px 8px 0; border-bottom: 1px solid #e5e5ea; }
            .on { color: #248a3d; } .off { color: #c9342c; }
            code { background: #f2f2f7; padding: 4px 6px; border-radius: 4px; user-select: all; }
            button { font-size: 14px; padding: 4px 12px; }
            </style>
            </head>
            <body>
            <h1>NVR 시연 도구</h1>
            <p><a href="/notifications">알림 보내기</a> · <a href="/settings">설정</a></p>
            <h2>앱 실행</h2>
            \(appRun)
            <h2>실시간 송출</h2>
            <table>
            \(rows)
            </table>
            </body>
            </html>
            """
    }

    /// `Host` 헤더에서 포트를 뗀 이름.
    private static func hostname(_ host: String) -> String {
        guard let colon = host.lastIndex(of: ":") else { return host.lowercased() }
        return host[..<colon].lowercased()
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
