import CryptoKit
import Foundation
import Synchronization

/// 알림 발송기. 관리자 페이지에서 입력한 알림 설정을 보관·저장하고, APNs 개발 환경(sandbox)으로 알림을 보낸다.
final class NotificationSender: Sendable {
    /// 앱 번들 ID(`ios/Runner.xcodeproj`의 Runner 타깃). APNs 요청의 `apns-topic`.
    static let topic = "kr.co.truen.seosdh.nvrsample.nvrSample"
    /// APNs 개발 환경 호스트.
    static let host = "api.sandbox.push.apple.com"
    /// 응답을 기다리는 시간.
    private static let timeout: TimeInterval = 10

    /// 보내기 결과.
    enum Outcome: Sendable, Equatable {
        /// APNs가 받았다.
        case sent(status: Int)
        /// APNs가 거절했다. `reason`은 응답 본문의 사유(없으면 nil).
        case rejected(status: Int, reason: String?)
        /// APNs에 닿지 못했다.
        case unreachable(String)
        /// 비어 있는 설정 항목(화면 이름). 보내지 않았다.
        case missingSettings([String])
        /// 기기 토큰이 16진수가 아니다. 보내지 않았다.
        case badDeviceToken
        /// 키 파일을 읽지 못했다. 보내지 않았다.
        case keyUnreadable(path: String)
        /// 키 파일이 .p8(PEM) 형식이 아니다. 보내지 않았다.
        case keyInvalid(path: String)
    }

    private let settingsFile: URL?
    private let session: URLSession
    private let state: Mutex<State>

    private struct State {
        var settings: NotificationSettings
        /// 만들어 둔 provider token. 설정을 저장하면 버린다.
        var token: ProviderToken?
        /// 이 도구가 만든 알람 `id`(스펙 모양)마다 만든 횟수.
        var issuedIds: [String: Int] = [:]
    }

    /// 설정 파일이 있으면 읽는다. 없거나 읽을 수 없으면 빈 설정으로 시작한다.
    init(settingsFile: URL?, session configuration: URLSessionConfiguration) {
        self.settingsFile = settingsFile
        // 세션 하나를 계속 쓴다. APNs 연결(HTTP/2)을 다시 쓰고, provider token 규칙도 연결 단위다.
        session = URLSession(configuration: configuration)
        let saved = settingsFile
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(NotificationSettings.self, from: $0) }
        state = Mutex(State(settings: saved ?? NotificationSettings()))
    }

    var settings: NotificationSettings { state.withLock { $0.settings } }

    /// 설정을 바꾸고 설정 파일에 저장한다. 폴더가 없으면 만든다. 파일은 이 사용자만 읽는다(0600).
    /// 만들어 둔 provider token은 버린다(같은 경로의 키 파일을 바꿨을 수도 있다).
    func save(_ settings: NotificationSettings) throws {
        if let settingsFile {
            let fm = FileManager.default
            try fm.createDirectory(
                at: settingsFile.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(settings).write(to: settingsFile, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsFile.path)
        }
        state.withLock {
            $0.settings = settings
            $0.token = nil
        }
    }

    /// 채널의 알람 알림(기능명세 F-알람-05)을 보내고 APNs의 응답을 기다린다. `date`는 버튼을 누른 순간이다.
    func send(_ type: AlarmType, on channel: LiveChannel, at date: Date) -> Outcome {
        let settings = self.settings
        guard settings.missingItems.isEmpty else { return .missingSettings(settings.missingItems) }
        guard settings.deviceToken.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return .badDeviceToken }
        let token: ProviderToken
        do {
            token = try providerToken(for: settings, now: Date())
        } catch {
            switch error {
            case .unreadable: return .keyUnreadable(path: settings.keyPath)
            case .invalid: return .keyInvalid(path: settings.keyPath)
            }
        }

        var request = URLRequest(
            url: URL(string: "https://\(Self.host)/3/device/\(settings.deviceToken)")!, timeoutInterval: Self.timeout)
        request.httpMethod = "POST"
        request.setValue("bearer \(token.value)", forHTTPHeaderField: "authorization")
        request.setValue(Self.topic, forHTTPHeaderField: "apns-topic")
        request.setValue("alert", forHTTPHeaderField: "apns-push-type")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let id = uniqueId(AlarmPayload.id(on: channel, at: date))
        request.httpBody = AlarmPayload.make(type, on: channel, at: date, id: id)

        let outcome = perform(request)
        if case .rejected(403, let reason) = outcome,
           reason == "ExpiredProviderToken" || reason == "InvalidProviderToken" {
            // 다음 보내기에 새 토큰을 만든다.
            state.withLock { if $0.token?.value == token.value { $0.token = nil } }
        }
        return outcome
    }

    /// 스펙 모양의 `id`는 초 단위라 같은 채널에서 1초 안에 두 번 보내면 겹친다. 앱은 같은 `id`의 알람을 넣지 않으므로
    /// (F-알람-06) 이 도구가 이미 만든 `id`와 겹치면 뒤에 `-2`, `-3`…을 붙인다.
    private func uniqueId(_ id: String) -> String {
        state.withLock { state in
            let count = state.issuedIds[id, default: 0] + 1
            state.issuedIds[id] = count
            return count == 1 ? id : "\(id)-\(count)"
        }
    }

    /// 만들어 둔 토큰이 이 설정으로 만든 것이고 아직 쓸 수 있으면 그대로 쓴다. 아니면 키 파일을 읽어 새로 만든다.
    private func providerToken(for settings: NotificationSettings, now: Date) throws(ProviderToken.Failure)
        -> ProviderToken
    {
        if let cached = state.withLock({ $0.token }), cached.isUsable(for: settings, at: now) { return cached }
        let token = try ProviderToken.make(for: settings, issuedAt: now)
        state.withLock { if $0.settings == settings { $0.token = token } }
        return token
    }

    /// 핸들러가 동기라 응답이 올 때까지 기다린다. 연결마다 전용 큐라 다른 요청을 막지 않는다.
    private func perform(_ request: URLRequest) -> Outcome {
        let result = ResultBox()
        let done = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: request) { data, response, error in
            let outcome: Outcome =
                if let error {
                    .unreachable(error.localizedDescription)
                } else if let response = response as? HTTPURLResponse {
                    (200..<300).contains(response.statusCode)
                        ? .sent(status: response.statusCode)
                        : .rejected(status: response.statusCode, reason: Self.reason(in: data))
                } else {
                    .unreachable("HTTP 응답이 아닙니다")
                }
            result.value.withLock { $0 = outcome }
            done.signal()
        }
        task.resume()
        guard done.wait(timeout: .now() + Self.timeout + 5) == .success else {
            task.cancel()
            return .unreachable("응답이 없습니다")
        }
        return result.value.withLock { $0 } ?? .unreachable("응답이 없습니다")
    }

    private final class ResultBox: Sendable {
        let value = Mutex<Outcome?>(nil)
    }

    /// 실패 응답 본문 `{"reason": "..."}`의 사유.
    private static func reason(in data: Data?) -> String? {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["reason"] as? String
    }
}

/// APNs provider token: .p8 키로 ES256 서명한 JWT. 헤더는 `alg`·`kid`(Key ID), 클레임은 `iss`(Team ID)·`iat`.
/// Apple은 토큰을 20분보다 자주 바꾸지 말고 60분 안에는 바꾸라고 한다. 그 가운데인 40분 동안 다시 쓴다.
struct ProviderToken: Sendable {
    static let lifetime: TimeInterval = 40 * 60

    enum Failure: Error {
        /// 키 파일을 읽지 못했다.
        case unreadable
        /// 키 파일이 PEM 형식의 P-256 개인 키가 아니다.
        case invalid
    }

    let keyId: String
    let teamId: String
    let keyPath: String
    let issuedAt: Date
    /// `authorization: bearer` 뒤에 붙는 JWT.
    let value: String

    func isUsable(for settings: NotificationSettings, at now: Date) -> Bool {
        keyId == settings.keyId && teamId == settings.teamId && keyPath == settings.keyPath
            && now.timeIntervalSince(issuedAt) < Self.lifetime
    }

    static func make(for settings: NotificationSettings, issuedAt: Date) throws(Failure) -> ProviderToken {
        let pem: String
        do {
            pem = try String(contentsOfFile: (settings.keyPath as NSString).expandingTildeInPath, encoding: .utf8)
        } catch {
            throw .unreadable
        }
        let key: P256.Signing.PrivateKey
        do {
            key = try P256.Signing.PrivateKey(pemRepresentation: pem)
        } catch {
            throw .invalid
        }
        let header = base64URL(try! JSONSerialization.data(
            withJSONObject: ["alg": "ES256", "kid": settings.keyId], options: .sortedKeys))
        let claims = base64URL(try! JSONSerialization.data(
            withJSONObject: ["iss": settings.teamId, "iat": Int(issuedAt.timeIntervalSince1970)] as [String: Any],
            options: .sortedKeys))
        let signingInput = "\(header).\(claims)"
        guard let signature = try? key.signature(for: Data(signingInput.utf8)) else { throw .invalid }
        // JWT의 ES256 서명은 DER이 아니라 r‖s 64바이트다.
        return ProviderToken(
            keyId: settings.keyId, teamId: settings.teamId, keyPath: settings.keyPath, issuedAt: issuedAt,
            value: "\(signingInput).\(base64URL(signature.rawRepresentation))")
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// 알람 알림의 페이로드(기능명세 F-알람-05). 문구는 여기서 만들고 앱은 그대로 보여 준다.
private enum AlarmPayload {
    private struct Body: Encodable {
        struct APS: Encodable {
            struct Alert: Encodable {
                let title: String
                let body: String
            }

            let alert: Alert
            let sound: String
        }

        struct Alarm: Encodable {
            let id: String
            let deviceId: String
            let channel: Int
            let type: String
            let at: String
        }

        let aps: APS
        let alarm: Alarm
    }

    /// `date`(누른 순간)의 스펙 모양 `id`. 예: `p-20261116-143110-nvr-1-2`. 시간대는 이 Mac의 시간대다.
    static func id(on channel: LiveChannel, at date: Date) -> String {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = .current
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        return "p-\(stamp.string(from: date))-\(channel.deviceId)-\(channel.number)"
    }

    /// `date`(누른 순간) 하나로 `at`과 본문의 시·분을 만든다. 시간대는 이 Mac의 시간대다.
    static func make(_ type: AlarmType, on channel: LiveChannel, at date: Date, id: String) -> Data {
        let at = ISO8601DateFormatter()
        at.formatOptions = [.withInternetDateTime]
        at.timeZone = .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let time = calendar.dateComponents([.hour, .minute], from: date)

        let body = Body(
            aps: .init(
                alert: .init(
                    title: type.name,
                    body: "\(channel.deviceName), CH\(channel.number) \(channel.name)에서 "
                        + "\(time.hour ?? 0)시 \(time.minute ?? 0)분에 감지됨"),
                sound: "default"),
            alarm: .init(
                id: id,
                deviceId: channel.deviceId,
                channel: channel.number,
                type: type.rawValue,
                at: at.string(from: date)))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try! encoder.encode(body)
    }
}
