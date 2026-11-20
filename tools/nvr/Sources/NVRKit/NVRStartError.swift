import Foundation

/// 도구를 켤 수 없는 원인. 터미널에 그대로 찍을 수 있는 문장을 준다.
public enum NVRStartError: Error, Equatable, CustomStringConvertible {
    case ffmpegNotFound(path: String)
    case drawtextMissing(path: String)
    case encoderMissing(path: String, encoder: String)
    case manifestUnreadable(path: String, reason: String)
    case devicesUnreadable(path: String, reason: String)
    case pairMissing(channel: String, manifest: String)
    case sourceMissing(channel: String, path: String)
    case portInUse(host: String, port: UInt16)
    case invalidHost(String)
    case listenFailed(host: String, port: UInt16, reason: String)
    case noIPv4Address(interface: String)
    case vodEncoderMissing(path: String, encoder: String)
    case vodFailed(segment: String, status: Int32)

    /// 기본 Homebrew ffmpeg에는 drawtext가 없어 ffmpeg-full로 바꿔 쓴다.
    private static let ffmpegInstall = "brew install ffmpeg-full && brew unlink ffmpeg && brew link --force ffmpeg-full"

    public var description: String {
        switch self {
        case .ffmpegNotFound(let path):
            "ffmpeg를 찾지 못했습니다(\(path)). 설치: \(Self.ffmpegInstall)"
        case .drawtextMissing(let path):
            "ffmpeg(\(path))에 시각 OSD에 쓰는 drawtext 필터가 없습니다. 바꾸기: \(Self.ffmpegInstall)"
        case .encoderMissing(let path, let encoder):
            "ffmpeg(\(path))에 실시간 송출에 쓰는 \(encoder) 인코더가 없습니다. Homebrew의 ffmpeg-full을 쓰세요: \(Self.ffmpegInstall)"
        case .manifestUnreadable(let path, let reason):
            "채널 짝 파일을 읽지 못했습니다(\(path)): \(reason)"
        case .devicesUnreadable(let path, let reason):
            "앱 모의 데이터 devices.json을 읽지 못했습니다(\(path)): \(reason)"
        case .pairMissing(let channel, let manifest):
            "\(channel)은 devices.json에서 켜져 있는데 채널 짝 파일에 원본이 없습니다: \(manifest)"
        case .sourceMissing(let channel, let path):
            "\(channel)의 원본 파일이 없습니다: \(path)"
        case .portInUse(let host, let port):
            "\(host):\(port) 포트를 이미 다른 프로그램이 쓰고 있습니다. 그 프로그램을 끄고 다시 켜세요"
        case .invalidHost(let host):
            "리스너 주소가 IPv4 주소가 아닙니다: \(host)"
        case .listenFailed(let host, let port, let reason):
            "\(host):\(port)에 서버를 열지 못했습니다: \(reason)"
        case .noIPv4Address(let interface):
            "인터페이스 \(interface)에 IPv4 주소가 없습니다. Wi‑Fi가 연결되어 있는지 보거나 --interface로 다른 인터페이스를 고르세요"
        case .vodEncoderMissing(let path, let encoder):
            "ffmpeg(\(path))에 지난 날 VOD 변환에 쓰는 \(encoder) 인코더가 없습니다. Homebrew의 ffmpeg-full을 쓰세요: \(Self.ffmpegInstall)"
        case .vodFailed(let segment, let status):
            "\(segment) 지난 날 VOD 변환 중 ffmpeg가 실패했습니다(종료 코드 \(status)). 위에 찍힌 ffmpeg 메시지를 보세요"
        }
    }
}
