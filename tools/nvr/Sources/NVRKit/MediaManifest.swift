import Foundation

/// 채널 짝 파일(`tools/media.json`): 채널마다 송출할 샘플 원본과 그 출처·라이선스.
struct MediaManifest: Decodable, Sendable {
    struct Channel: Decodable, Sendable {
        let deviceId: String
        let channel: Int
        /// `media/` 안의 원본 파일 이름.
        let file: String
        let source: String
        let license: String

        /// 화면과 로그에 쓰는 이름. 예: `nvr-1 CH1`
        var label: String { "\(deviceId) CH\(channel)" }
        /// `hls/live/` 아래 출력 폴더. 예: `nvr-1/ch1`
        var livePath: String { "\(deviceId)/ch\(channel)" }
    }

    let channels: [Channel]

    static func load(from url: URL) throws -> MediaManifest {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw NVRStartError.manifestUnreadable(path: url.path, reason: "파일을 읽을 수 없습니다")
        }
        do {
            return try JSONDecoder().decode(MediaManifest.self, from: data)
        } catch {
            throw NVRStartError.manifestUnreadable(path: url.path, reason: "\(error)")
        }
    }
}
