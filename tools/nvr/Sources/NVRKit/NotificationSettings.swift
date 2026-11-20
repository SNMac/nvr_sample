import Foundation

/// 관리자 페이지에서 입력하는 알림 설정. 설정 파일(`tools/secrets/config.json`)에 같은 키 이름으로 저장한다.
struct NotificationSettings: Codable, Sendable, Equatable {
    /// 앱이 Xcode 콘솔에 찍은 APNs 기기 토큰(16진수).
    var deviceToken = ""
    /// APNs 키의 Key ID.
    var keyId = ""
    /// Apple 개발자 계정의 Team ID.
    var teamId = ""
    /// APNs 키 파일(.p8) 경로.
    var keyPath = ""

    /// 비어 있는 항목의 화면 이름. 설정 화면의 순서대로.
    var missingItems: [String] {
        [(deviceToken, "기기 토큰"), (keyId, "Key ID"), (teamId, "Team ID"), (keyPath, "키 파일 경로")]
            .filter { $0.0.isEmpty }
            .map(\.1)
    }
}

extension NotificationSettings {
    /// 설정 화면 폼에서 만든다. 앞뒤 공백을 지우고, 기기 토큰은 사이 공백과 `<` `>`도 지운다
    /// (`<1a2b 3c4d …>` 모양으로 붙여 넣어도 되게).
    init(form: [String: String]) {
        let field = { (name: String) in (form[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        self.init(
            deviceToken: field("deviceToken").filter { !$0.isWhitespace && $0 != "<" && $0 != ">" },
            keyId: field("keyId"),
            teamId: field("teamId"),
            keyPath: field("keyPath"))
    }

    /// 손으로 고친 설정 파일에 키가 빠져 있어도 읽는다(빠진 항목은 빈 값).
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            deviceToken: try container.decodeIfPresent(String.self, forKey: .deviceToken) ?? "",
            keyId: try container.decodeIfPresent(String.self, forKey: .keyId) ?? "",
            teamId: try container.decodeIfPresent(String.self, forKey: .teamId) ?? "",
            keyPath: try container.decodeIfPresent(String.self, forKey: .keyPath) ?? "")
    }
}
