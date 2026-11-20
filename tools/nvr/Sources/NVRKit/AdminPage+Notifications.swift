import Foundation

/// 관리자 페이지의 하위 화면: 알림 보내기(`/notifications`)와 설정(`/settings`).
/// 자동 새로 고침을 넣지 않는다(고른 채널과 입력 중인 값이 지워지지 않게).
extension AdminPage {
    /// `GET /notifications`, `GET /settings`. 그 밖 경로면 nil.
    func getSubpage(_ path: String) -> HTTPResponse? {
        switch path {
        case "/notifications": Self.html(notificationsPage(selected: nil, result: nil))
        case "/settings": Self.html(settingsPage())
        default: nil
        }
    }

    /// `POST /notifications`(알림 보내기), `POST /settings`(설정 저장). 그 밖 경로면 nil.
    func postSubpage(_ path: String, body: Data) -> HTTPResponse? {
        switch path {
        case "/notifications": sendNotification(HTTPForm.decode(body))
        case "/settings": saveSettings(HTTPForm.decode(body))
        default: nil
        }
    }

    /// 보내고 결과를 알림 보내기 화면에 보여 준다. 고른 채널은 그대로 둔다.
    private func sendNotification(_ form: [String: String]) -> HTTPResponse {
        guard let channel = channels.first(where: { $0.livePath == form["channel"] }) else {
            return .text(404, "없는 채널입니다")
        }
        guard let type = form["type"].flatMap(AlarmType.init(rawValue:)) else {
            return .text(400, "모르는 알람 유형입니다")
        }
        let outcome = sender.send(type, on: channel, at: Date())
        return Self.html(notificationsPage(selected: channel.livePath, result: Self.result(outcome, type, channel)))
    }

    /// 결과 문구(HTML)와 성공 여부.
    private static func result(
        _ outcome: NotificationSender.Outcome, _ type: AlarmType, _ channel: LiveChannel
    ) -> (html: String, sent: Bool) {
        let settingsLink = #" <a href="/settings">설정</a>"#
        return switch outcome {
        case .sent(let status):
            (escape("보냈습니다: \(type.name) · \(channel.displayName) (APNs \(status))"), true)
        case .rejected(let status, let reason):
            (escape("보내지 못했습니다: APNs \(status)" + (reason.map { " \($0)" } ?? "")), false)
        case .unreachable(let error):
            (escape("APNs에 연결하지 못했습니다: \(error)"), false)
        case .missingSettings(let items):
            (escape("설정이 비어 있어 보내지 않았습니다: \(items.joined(separator: ", "))") + settingsLink, false)
        case .badDeviceToken:
            ("기기 토큰은 16진수여야 합니다" + settingsLink, false)
        case .keyUnreadable(let path):
            (escape("키 파일을 읽지 못했습니다: \(path)") + settingsLink, false)
        case .keyInvalid(let path):
            (escape("키 파일이 .p8(PEM) 형식이 아닙니다: \(path)") + settingsLink, false)
        }
    }

    private func notificationsPage(selected: String?, result: (html: String, sent: Bool)?) -> String {
        let options = channels.map { channel in
            let mark = channel.livePath == selected ? " selected" : ""
            return "<option value=\"\(Self.escape(channel.livePath))\"\(mark)>\(Self.escape(channel.displayName))</option>"
        }.joined(separator: "\n")
        let resultLine = result.map { #"<p id="result" class="\#($0.sent ? "on" : "off")">\#($0.html)</p>"# } ?? ""
        let buttons = AlarmType.allCases.map {
            "<button name=\"type\" value=\"\($0.rawValue)\">\($0.name)</button>"
        }.joined(separator: "\n")
        return Self.document(title: "알림 보내기", body: """
            <form method="post" action="/notifications">
            <p><label>채널<br><select name="channel">
            \(options)
            </select></label></p>
            <p>
            \(buttons)
            </p>
            </form>
            \(resultLine)
            """)
    }

    /// 저장한 뒤 설정 화면으로 보낸다(새로 고침해도 폼을 다시 보내지 않게).
    private func saveSettings(_ form: [String: String]) -> HTTPResponse {
        do {
            try sender.save(NotificationSettings(form: form))
        } catch {
            return .text(500, "설정을 저장하지 못했습니다: \(error.localizedDescription)")
        }
        return HTTPResponse(status: 303, headers: [("Location", "/settings")])
    }

    private func settingsPage() -> String {
        let settings = sender.settings
        let fields = [
            ("deviceToken", "기기 토큰", settings.deviceToken, "앱이 Xcode 콘솔에 찍은 <code>APNs 기기 토큰:</code> 값"),
            ("keyId", "Key ID", settings.keyId, nil),
            ("teamId", "Team ID", settings.teamId, nil),
            ("keyPath", "키 파일 경로", settings.keyPath, "저장소 밖 <code>nvr-sample_fragments/AuthKey_&lt;Key ID&gt;.p8</code>"),
        ].map { name, label, value, hint in
            let hintLine = hint.map { "<br><small>\($0)</small>" } ?? ""
            return """
                <p><label>\(label)<br><input name="\(name)" value="\(Self.escape(value))"></label>\(hintLine)</p>
                """
        }.joined(separator: "\n")
        return Self.document(title: "설정", body: """
            <form method="post" action="/settings">
            \(fields)
            <p><button>저장</button></p>
            </form>
            <p><code>tools/secrets/config.json</code>에 저장합니다</p>
            """)
    }

    private static func html(_ document: String) -> HTTPResponse {
        HTTPResponse(
            status: 200,
            headers: [("Content-Type", "text/html; charset=utf-8"), ("Cache-Control", "no-store")],
            body: Data(document.utf8))
    }

    private static func document(title: String, body: String) -> String {
        """
        <!doctype html>
        <html lang="ko">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>NVR 시연 도구</title>
        <style>
        body { font-family: -apple-system, sans-serif; margin: 24px; max-width: 720px; color: #1d1d1f; }
        h1 { font-size: 22px; }
        .on { color: #248a3d; } .off { color: #c9342c; }
        code { background: #f2f2f7; padding: 2px 4px; border-radius: 4px; }
        input { width: 100%; box-sizing: border-box; font-size: 14px; padding: 6px; }
        select, button { font-size: 14px; padding: 4px 12px; }
        small { color: #6e6e73; }
        </style>
        </head>
        <body>
        <p><a href="/">관리자 페이지</a></p>
        <h1>\(title)</h1>
        \(body)
        </body>
        </html>
        """
    }
}
