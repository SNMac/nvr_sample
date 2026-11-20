import CryptoKit
import Foundation
import NVRKit
import Testing

@Suite("알림 보내기")
struct NotificationTests {
    private static let channels = [
        TestChannel(deviceId: "nvr-1", no: 1, name: "정문"),
        TestChannel(deviceId: "nvr-1", no: 2, name: "주차장"),
        TestChannel(deviceId: "nvr-2", no: 4, name: "사무실", online: false),
    ]

    @Test("알림 보내기 화면에 켜진 채널이 '장치 이름 · CH 번호 이름'으로 나오고 알람 유형 버튼 네 개가 있다")
    func page() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        let response = try Admin.get("/notifications", port: server.adminPort)

        #expect(response.status == 200)
        let page = String(decoding: response.body, as: UTF8.self)
        #expect(page.contains(#"<select name="channel">"#))
        #expect(page.contains(#"<option value="nvr-1/ch1">본사 1층 NVR · CH1 정문</option>"#))
        #expect(page.contains(#"<option value="nvr-1/ch2">본사 1층 NVR · CH2 주차장</option>"#))
        #expect(!page.contains("사무실"))
        #expect(page.contains(#"<button name="type" value="motion">모션 감지</button>"#))
        #expect(page.contains(#"<button name="type" value="lineCross">라인 크로스</button>"#))
        #expect(page.contains(#"<button name="type" value="intrusion">침입</button>"#))
        #expect(page.contains(#"<button name="type" value="alarmInput">알람 입력</button>"#))
        #expect(!page.contains("http-equiv=\"refresh\""))
        #expect(try Admin.page(port: server.adminPort).contains(#"<a href="/notifications">알림 보내기</a>"#))
    }

    @Test("버튼을 누르면 sandbox 호스트로 POST /3/device/<기기 토큰>을 보내고, JWT는 .p8 키로 ES256 서명한다")
    func request() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let key = P256.Signing.PrivateKey()
        let token = try configure(env, port: server.adminPort, key: key)

        let before = Date()
        let response = try Admin.postForm(
            "/notifications", [("channel", "nvr-1/ch2"), ("type", "intrusion")], port: server.adminPort)
        let after = Date()

        #expect(response.status == 200)
        #expect(String(decoding: response.body, as: UTF8.self).contains(
            #"<p id="result" class="on">보냈습니다: 침입 · 본사 1층 NVR · CH2 주차장 (APNs 200)</p>"#))
        let requests = APNsStub.requests(for: token)
        #expect(requests.count == 1)
        let sent = try #require(requests.first)
        #expect(sent.request.httpMethod == "POST")
        #expect(sent.request.url?.absoluteString == "https://api.sandbox.push.apple.com/3/device/\(token)")
        #expect(sent.header("apns-topic") == "kr.co.truen.seosdh.nvrsample.nvrSample")
        #expect(sent.header("apns-push-type") == "alert")
        #expect(sent.header("content-type") == "application/json")

        let authorization = try #require(sent.header("authorization"))
        #expect(authorization.hasPrefix("bearer "))
        let jwt = try JWT(String(authorization.dropFirst("bearer ".count)))
        #expect(jwt.header as? [String: String] == ["alg": "ES256", "kid": "KEY1234567"])
        #expect(Set(jwt.claims.keys) == ["iss", "iat"])
        #expect(jwt.claims["iss"] as? String == "TEAM123456")
        let iat = try #require(jwt.claims["iat"] as? Int)
        #expect(Double(iat) >= before.timeIntervalSince1970.rounded(.down) - 1)
        #expect(Double(iat) <= after.timeIntervalSince1970 + 1)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: jwt.signature)
        #expect(key.publicKey.isValidSignature(signature, for: Data(jwt.signingInput.utf8)))
    }

    @Test("페이로드가 F-알람-05와 같다: 제목은 알람 유형 이름, 본문은 장치·채널·누른 시각, alarm의 id·deviceId·channel·type·at", arguments: [
        ("motion", "모션 감지"), ("lineCross", "라인 크로스"), ("intrusion", "침입"), ("alarmInput", "알람 입력"),
    ])
    func payload(type: String, title: String) async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let token = try configure(env, port: server.adminPort)

        let before = Date()
        _ = try Admin.postForm("/notifications", [("channel", "nvr-1/ch2"), ("type", type)], port: server.adminPort)
        let after = Date()

        let sent = try #require(APNsStub.requests(for: token).first)
        let json = try #require(try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect(Set(json.keys) == ["aps", "alarm"])
        let aps = try #require(json["aps"] as? [String: Any])
        #expect(aps["sound"] as? String == "default")
        let alert = try #require(aps["alert"] as? [String: String])
        #expect(alert["title"] == title)

        let alarm = try #require(json["alarm"] as? [String: Any])
        #expect(Set(alarm.keys) == ["id", "deviceId", "channel", "type", "at"])
        #expect(alarm["deviceId"] as? String == "nvr-1")
        #expect(alarm["channel"] as? Int == 2)
        #expect(alarm["type"] as? String == type)
        // 누른 순간, 시간대를 붙인 ISO 8601. 예: 2026-11-16T14:31:10+09:00
        let at = try #require(alarm["at"] as? String)
        #expect(at.wholeMatch(of: /\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}/) != nil)
        let pressed = try #require(ISO8601DateFormatter().date(from: at))
        #expect(pressed >= before.addingTimeInterval(-1) && pressed <= after.addingTimeInterval(1))
        // at 2026-11-16T14:31:10 → id p-20261116-143110-nvr-1-2, 본문 "14시 31분"(앞의 0은 붙이지 않는다)
        let digits = at.prefix(19).filter(\.isNumber)
        #expect(alarm["id"] as? String == "p-\(digits.prefix(8))-\(digits.dropFirst(8))-nvr-1-2")
        let hour = try #require(Int(digits.dropFirst(8).prefix(2)))
        let minute = try #require(Int(digits.dropFirst(10).prefix(2)))
        #expect(alert["body"] == "본사 1층 NVR, CH2 주차장에서 \(hour)시 \(minute)분에 감지됨")
    }

    @Test("같은 채널에서 같은 초에 두 번 보내면 두 번째 id 뒤에 -2를 붙여 겹치지 않게 한다")
    func distinctIdsWithinSecond() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort
        let token = try configure(env, port: port)

        // 같은 초에 두 번 보낼 때까지 잇달아 보낸다(보내기 하나는 수 밀리초라 곧 같은 초가 된다).
        var alarms: [(at: String, id: String)] = []
        for _ in 0..<20 {
            _ = try Admin.postForm("/notifications", [("channel", "nvr-1/ch2"), ("type", "motion")], port: port)
            let sent = try #require(APNsStub.requests(for: token).last)
            let json = try #require(try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
            let alarm = try #require(json["alarm"] as? [String: Any])
            alarms.append((try #require(alarm["at"] as? String), try #require(alarm["id"] as? String)))
            if alarms.count >= 2, alarms[alarms.count - 2].at == alarms[alarms.count - 1].at { break }
        }

        let (first, second) = (alarms[alarms.count - 2], alarms[alarms.count - 1])
        try #require(first.at == second.at)
        let digits = first.at.prefix(19).filter(\.isNumber)
        let base = "p-\(digits.prefix(8))-\(digits.dropFirst(8))-nvr-1-2"
        #expect(first.id == base)
        #expect(second.id == "\(base)-2")
        #expect(Set(alarms.map(\.id)).count == alarms.count)
    }

    @Test("JWT는 요청마다 새로 만들지 않고 다시 쓴다. Key ID를 바꿔 저장하면 새 Key ID로 만든다")
    func reusesProviderToken() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort
        let key = P256.Signing.PrivateKey()
        let token = try configure(env, port: port, key: key)

        for type in ["motion", "intrusion"] {
            _ = try Admin.postForm("/notifications", [("channel", "nvr-1/ch2"), ("type", type)], port: port)
        }

        let authorizations = APNsStub.requests(for: token).map { $0.header("authorization") }
        #expect(authorizations.count == 2)
        #expect(authorizations.first == authorizations.last)

        let next = try configure(env, port: port, key: key, keyId: "KEY7654321")
        _ = try Admin.postForm("/notifications", [("channel", "nvr-1/ch2"), ("type", "motion")], port: port)
        let authorization = try #require(APNsStub.requests(for: next).first?.header("authorization"))
        let jwt = try JWT(String(authorization.dropFirst("bearer ".count)))
        #expect(jwt.header["kid"] as? String == "KEY7654321")
    }

    @Test("APNs가 토큰이 만료되었다고(403 ExpiredProviderToken) 답하면 다음 보내기에 새 JWT를 만든다")
    func renewsExpiredProviderToken() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort
        let token = try configure(env, port: port)
        let form = [("channel", "nvr-1/ch2"), ("type", "intrusion")]

        APNsStub.reply(to: token, status: 403, body: #"{"reason":"ExpiredProviderToken"}"#)
        _ = try Admin.postForm("/notifications", form, port: port)
        APNsStub.reply(to: token, status: 200, body: "")
        let page = String(decoding: try Admin.postForm("/notifications", form, port: port).body, as: UTF8.self)

        let authorizations = APNsStub.requests(for: token).map { $0.header("authorization") }
        #expect(authorizations.count == 2)
        #expect(authorizations.first != authorizations.last)
        #expect(page.contains("보냈습니다"))
    }

    @Test("APNs가 거절하면 상태와 reason을 관리자 페이지에 바로 보여 준다")
    func showsRejection() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let token = try configure(env, port: server.adminPort)
        APNsStub.reply(to: token, status: 400, body: #"{"reason":"BadDeviceToken"}"#)

        let response = try Admin.postForm(
            "/notifications", [("channel", "nvr-1/ch2"), ("type", "intrusion")], port: server.adminPort)

        #expect(response.status == 200)
        let page = String(decoding: response.body, as: UTF8.self)
        #expect(page.contains(#"<p id="result" class="off">보내지 못했습니다: APNs 400 BadDeviceToken</p>"#))
        // 고른 채널은 그대로다.
        #expect(page.contains(#"<option value="nvr-1/ch2" selected>"#))
    }

    @Test("설정이 비어 있으면 무엇이 빠졌는지 알려 주고 보내지 않는다")
    func missingSettings() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort
        let form = [("channel", "nvr-1/ch2"), ("type", "intrusion")]

        let empty = String(decoding: try Admin.postForm("/notifications", form, port: port).body, as: UTF8.self)
        #expect(empty.contains("설정이 비어 있어 보내지 않았습니다: 기기 토큰, Key ID, Team ID, 키 파일 경로"))

        let token = APNsStub.newDeviceToken()
        _ = try Admin.postForm("/settings", [
            ("deviceToken", token), ("keyId", ""), ("teamId", "  "), ("keyPath", ""),
        ], port: port)
        let response = try Admin.postForm("/notifications", form, port: port)

        #expect(response.status == 200)
        let page = String(decoding: response.body, as: UTF8.self)
        #expect(page.contains(
            #"<p id="result" class="off">설정이 비어 있어 보내지 않았습니다: Key ID, Team ID, 키 파일 경로 <a href="/settings">설정</a></p>"#))
        #expect(APNsStub.requests(for: token).isEmpty)
    }

    @Test("키 파일을 읽지 못하거나 .p8(PEM) 형식이 아니면 알려 주고 보내지 않는다")
    func badKeyFile() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort
        let missing = env.root.appendingPathComponent("AuthKey_NONE.p8").path
        let notPEM = env.root.appendingPathComponent("AuthKey_BAD.p8")
        try Data("이것은 키가 아니다".utf8).write(to: notPEM)

        for (keyPath, message) in [
            (missing, "키 파일을 읽지 못했습니다: \(missing)"),
            (notPEM.path, "키 파일이 .p8(PEM) 형식이 아닙니다: \(notPEM.path)"),
        ] {
            let token = APNsStub.newDeviceToken()
            _ = try Admin.postForm("/settings", [
                ("deviceToken", token), ("keyId", "KEY1234567"), ("teamId", "TEAM123456"), ("keyPath", keyPath),
            ], port: port)
            let response = try Admin.postForm(
                "/notifications", [("channel", "nvr-1/ch2"), ("type", "intrusion")], port: port)

            let page = String(decoding: response.body, as: UTF8.self)
            #expect(page.contains(#"<p id="result" class="off">\#(message)"#))
            #expect(APNsStub.requests(for: token).isEmpty)
        }
    }

    @Test("기기 토큰은 <>와 공백을 지워 저장하고, 16진수가 아니면 보내지 않는다")
    func deviceTokenFormat() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort
        let token = try configure(env, port: port)
        let keyPath = env.root.appendingPathComponent("AuthKey_TEST.p8").path
        let form = [("channel", "nvr-1/ch2"), ("type", "intrusion")]

        let spaced = "<" + stride(from: 0, to: token.count, by: 8).map {
            String(token.dropFirst($0).prefix(8))
        }.joined(separator: " ") + ">"
        _ = try Admin.postForm("/settings", [
            ("deviceToken", "  \(spaced)\n"), ("keyId", "KEY1234567"), ("teamId", "TEAM123456"), ("keyPath", keyPath),
        ], port: port)
        _ = try Admin.postForm("/notifications", form, port: port)
        #expect(APNsStub.requests(for: token).count == 1)

        _ = try Admin.postForm("/settings", [
            ("deviceToken", "not-a-token"), ("keyId", "KEY1234567"), ("teamId", "TEAM123456"), ("keyPath", keyPath),
        ], port: port)
        let page = String(decoding: try Admin.postForm("/notifications", form, port: port).body, as: UTF8.self)
        #expect(page.contains(#"<p id="result" class="off">기기 토큰은 16진수여야 합니다"#))
        #expect(APNsStub.requests(for: "not-a-token").isEmpty)
    }

    @Test("없는 채널(꺼진 채널 포함)과 모르는 알람 유형은 보내지 않는다")
    func unknownChannelOrType() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort
        let token = try configure(env, port: port)

        let offline = try Admin.postForm("/notifications", [("channel", "nvr-2/ch4"), ("type", "motion")], port: port)
        let unknownType = try Admin.postForm("/notifications", [("channel", "nvr-1/ch2"), ("type", "fire")], port: port)

        #expect(offline.status == 404)
        #expect(String(decoding: offline.body, as: UTF8.self) == "없는 채널입니다\n")
        #expect(unknownType.status == 400)
        #expect(String(decoding: unknownType.body, as: UTF8.self) == "모르는 알람 유형입니다\n")
        #expect(APNsStub.requests(for: token).isEmpty)
    }

    @Test("다른 사이트(Origin)에서 보낸 알림 보내기와 설정 저장은 거절한다")
    func rejectsOtherOrigin() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort
        let token = try configure(env, port: port)
        let other = "http://evil.example"

        let send = try Admin.postForm(
            "/notifications", [("channel", "nvr-1/ch2"), ("type", "intrusion")], port: port, origin: other)
        let save = try Admin.postForm("/settings", [
            ("deviceToken", "ffff"), ("keyId", "EVIL"), ("teamId", "EVIL"), ("keyPath", "/tmp/evil.p8"),
        ], port: port, origin: other)

        #expect(send.status == 403)
        #expect(APNsStub.requests(for: token).isEmpty)
        #expect(save.status == 403)
        let settings = String(decoding: try Admin.get("/settings", port: port).body, as: UTF8.self)
        #expect(settings.contains(token))
        #expect(!settings.contains("EVIL"))
    }

    /// 테스트 키를 `.p8`(PEM)로 쓰고 설정 화면에 무작위 기기 토큰과 함께 저장한다. 그 기기 토큰을 돌려준다.
    private func configure(
        _ env: TestEnvironment, port: UInt16, key: P256.Signing.PrivateKey = P256.Signing.PrivateKey(),
        keyId: String = "KEY1234567"
    ) throws -> String {
        let keyFile = env.root.appendingPathComponent("AuthKey_TEST.p8")
        try Data(key.pemRepresentation.utf8).write(to: keyFile)
        let token = APNsStub.newDeviceToken()
        let saved = try Admin.postForm("/settings", [
            ("deviceToken", token), ("keyId", keyId), ("teamId", "TEAM123456"), ("keyPath", keyFile.path),
        ], port: port)
        #expect(saved.status == 303)
        return token
    }
}

/// `헤더.클레임.서명`(각각 base64url) 모양의 JWT를 푼 것.
private struct JWT {
    let header: [String: Any]
    let claims: [String: Any]
    let signature: Data
    /// 서명한 입력(`헤더.클레임`).
    let signingInput: String

    init(_ token: String) throws {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { throw URLError(.cannotDecodeContentData) }
        let decode = { (part: String) throws -> Data in
            var base64 = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
            guard let data = Data(base64Encoded: base64) else { throw URLError(.cannotDecodeContentData) }
            return data
        }
        header = try JSONSerialization.jsonObject(with: decode(parts[0])) as? [String: Any] ?? [:]
        claims = try JSONSerialization.jsonObject(with: decode(parts[1])) as? [String: Any] ?? [:]
        signature = try decode(parts[2])
        signingInput = "\(parts[0]).\(parts[1])"
    }
}
