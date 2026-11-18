import Foundation

/// 송출할 채널 하나: 앱 `devices.json`의 켜진 채널과 채널 짝 파일의 원본을 묶은 것.
struct LiveChannel: Sendable {
    let deviceId: String
    let number: Int
    let deviceName: String
    let name: String
    /// 송출할 샘플 원본.
    let source: URL

    /// 로그에 쓰는 이름. 예: `nvr-1 CH1`
    var label: String { "\(deviceId) CH\(number)" }
    /// `hls/live/` 아래 출력 폴더. 관리자 페이지 경로에도 쓴다. 예: `nvr-1/ch1`
    var livePath: String { "\(deviceId)/ch\(number)" }
    /// 관리자 페이지에 보이는 이름. 예: `본사 1층 NVR · CH1 정문`
    var displayName: String { "\(deviceName) · CH\(number) \(name)" }
}

/// 앱 모의 데이터 `devices.json`. 도구는 장치·채널 이름과 `online`만 읽는다(모양은 기능명세 01).
struct DeviceCatalog: Decodable {
    struct Device: Decodable {
        let id: String
        let name: String
        let channels: [Channel]
    }

    struct Channel: Decodable {
        let no: Int
        let name: String
        let online: Bool
    }

    let devices: [Device]

    static func load(from url: URL) throws -> DeviceCatalog {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw NVRStartError.devicesUnreadable(path: url.path, reason: "파일을 읽을 수 없습니다")
        }
        do {
            return try JSONDecoder().decode(DeviceCatalog.self, from: data)
        } catch {
            throw NVRStartError.devicesUnreadable(path: url.path, reason: "\(error)")
        }
    }

    /// 켜진 채널마다 채널 짝 파일에서 원본을 찾아 묶는다. 짝이 없거나 원본 파일이 없으면 켤 수 없다.
    func liveChannels(manifest: MediaManifest, manifestPath: String, mediaDirectory: URL) throws -> [LiveChannel] {
        try devices.flatMap { device in
            try device.channels.filter(\.online).map { channel in
                let label = "\(device.id) CH\(channel.no)"
                guard let pair = manifest.channels.first(where: { $0.deviceId == device.id && $0.channel == channel.no })
                else { throw NVRStartError.pairMissing(channel: label, manifest: manifestPath) }
                let source = mediaDirectory.appendingPathComponent(pair.file)
                guard FileManager.default.fileExists(atPath: source.path) else {
                    throw NVRStartError.sourceMissing(channel: label, path: source.path)
                }
                return LiveChannel(
                    deviceId: device.id, number: channel.no, deviceName: device.name, name: channel.name,
                    source: source)
            }
        }
    }
}
