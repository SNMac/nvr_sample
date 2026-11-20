import Foundation
import NVRKit
import Testing

@Suite("알림 설정")
struct NotificationSettingsTests {
    @Test("설정을 저장하면 설정 화면에 다시 보이고, 설정 파일에 남아 도구를 다시 켜도 그대로다")
    func savesAndPersists() async throws {
        let env = try TestEnvironment()
        let token = APNsStub.newDeviceToken()
        let keyPath = "/Users/시연/키 모음/AuthKey_KEY1234567.p8"
        var server = try await NVRServer.start(env.configuration())
        defer { server.stop() }  // 실패해도 가짜 ffmpeg를 남기지 않는다(남으면 `swift test`가 끝나지 않는다)

        let saved = try Admin.postForm("/settings", [
            ("deviceToken", token), ("keyId", "KEY1234567"), ("teamId", "TEAM123456"), ("keyPath", keyPath),
        ], port: server.adminPort)

        #expect(saved.status == 303)
        #expect(saved.header("Location") == "/settings")
        let page = try settingsPage(port: server.adminPort)
        #expect(inputValue(page, "deviceToken") == token)
        #expect(inputValue(page, "keyId") == "KEY1234567")
        #expect(inputValue(page, "teamId") == "TEAM123456")
        #expect(inputValue(page, "keyPath") == keyPath)

        let file = env.root.appendingPathComponent("secrets/config.json")
        let json = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String])
        #expect(json == ["deviceToken": token, "keyId": "KEY1234567", "teamId": "TEAM123456", "keyPath": keyPath])

        server.stop()
        server = try await NVRServer.start(env.configuration())
        let reopened = try settingsPage(port: server.adminPort)
        #expect(inputValue(reopened, "deviceToken") == token)
        #expect(inputValue(reopened, "keyId") == "KEY1234567")
        #expect(inputValue(reopened, "teamId") == "TEAM123456")
        #expect(inputValue(reopened, "keyPath") == keyPath)
    }

    private func settingsPage(port: UInt16) throws -> String {
        let response = try Admin.get("/settings", port: port)
        #expect(response.status == 200)
        return String(decoding: response.body, as: UTF8.self)
    }
}

/// 입력 칸(`<input name="…" value="…">`)의 값. HTML 이스케이프를 푼다.
private func inputValue(_ page: String, _ name: String) -> String? {
    let pattern = #"<input[^>]*name="\#(name)"[^>]*value="([^"]*)""#
    guard let match = page.firstMatch(of: try! Regex(pattern)),
          let value = match.output[1].substring
    else { return nil }
    return String(value)
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
        .replacingOccurrences(of: "&amp;", with: "&")
}
