import Foundation

/// 서버 조립에 필요한 설정 전부. 실행(`nvr`)과 테스트가 같은 모양으로 만든다.
public struct NVRConfiguration: Sendable {
    /// 영상 서버를 여는 IPv4 주소. `0.0.0.0`은 받지 않는다.
    public var videoHost: String
    /// 영상 서버 포트. 0이면 빈 포트를 고른다(테스트용).
    public var videoPort: UInt16
    /// HLS 출력 폴더(`hls/`). 영상 서버는 이 폴더 안만 내준다.
    public var hlsRoot: URL
    /// 샘플 원본 폴더(`media/`).
    public var mediaDirectory: URL
    /// 채널 짝 파일(`tools/media.json`).
    public var mediaManifest: URL
    /// ffmpeg 실행 파일 경로.
    public var ffmpegPath: String

    public init(
        videoHost: String,
        videoPort: UInt16,
        hlsRoot: URL,
        mediaDirectory: URL,
        mediaManifest: URL,
        ffmpegPath: String
    ) {
        self.videoHost = videoHost
        self.videoPort = videoPort
        self.hlsRoot = hlsRoot
        self.mediaDirectory = mediaDirectory
        self.mediaManifest = mediaManifest
        self.ffmpegPath = ffmpegPath
    }
}
