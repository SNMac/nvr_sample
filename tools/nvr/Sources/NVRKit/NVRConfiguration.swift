import Foundation

/// 서버 조립에 필요한 설정 전부. 실행(`nvr`)과 테스트가 같은 모양으로 만든다.
public struct NVRConfiguration: Sendable {
    /// 영상 서버를 여는 IPv4 주소를 읽는다(보통 Wi‑Fi 인터페이스의 주소). 켤 때 읽고, 그 뒤
    /// `addressCheckInterval`마다 다시 읽어 바뀌면 영상 서버를 새 주소로 다시 연다. 주소가 없으면 던진다.
    /// `0.0.0.0`은 받지 않는다.
    public var videoHost: @Sendable () throws -> String
    /// 영상 서버 포트. 0이면 빈 포트를 고른다(테스트용).
    public var videoPort: UInt16
    /// 관리자 페이지 포트. 127.0.0.1에 열고, 원격 모드면 Wi‑Fi 주소의 같은 포트에도 연다. 0이면 빈 포트를 고른다(테스트용).
    public var adminPort: UInt16
    /// 원격 모드(`--remote-admin`)에서 관리자 페이지를 더 여는 IPv4 주소를 읽는다(보통 Wi‑Fi 인터페이스의 주소).
    /// nil이면 원격 모드가 아니다(127.0.0.1에만 연다). 영상 서버 주소처럼 `addressCheckInterval`마다 다시 읽어
    /// 바뀌면 같은 포트로 다시 열고, 주소가 없으면 원격 쪽만 닫는다. 지금 주소는 `Host` 허용 목록에도 들어간다.
    public var remoteAdminHost: (@Sendable () throws -> String)?
    /// 관리자 페이지에 들어올 수 있는 원격 주소의 서브넷. 요청마다 부른다(주소가 바뀌어도 따라가게).
    /// 원격 모드면 127.0.0.1에 Wi‑Fi 서브넷을 더한다.
    public var adminAllowedSubnets: @Sendable () -> [IPv4Subnet] = { [.loopback] }
    /// 켠 뒤 원격 관리자 페이지 주소가 바뀌면 부른다. 새 `주소:포트`, 주소가 사라져 닫았으면 nil.
    public var onRemoteAdminAddressChange: @Sendable (String?) -> Void = { _ in }
    /// HLS 출력 폴더(`hls/`). 영상 서버는 이 폴더 안만 내준다.
    public var hlsRoot: URL
    /// 샘플 원본 폴더(`media/`).
    public var mediaDirectory: URL
    /// 채널 짝 파일(`tools/media.json`).
    public var mediaManifest: URL
    /// 앱 모의 데이터 `devices.json`. 송출할 채널(`online: true`)과 이름을 읽는다.
    public var devices: URL
    /// ffmpeg 실행 파일 경로.
    public var ffmpegPath: String
    /// ffmpeg가 스스로 끝났을 때 다시 띄우는 규칙.
    public var restartPolicy = RestartPolicy.standard
    /// Wi‑Fi 주소를 다시 읽는 간격.
    public var addressCheckInterval: Duration = .seconds(3)
    /// 켠 뒤 영상 서버 주소가 바뀌면 부른다. 새 `주소:포트`, 주소가 사라져 영상 서버를 닫았으면 nil.
    public var onVideoAddressChange: @Sendable (String?) -> Void = { _ in }
    /// 관리자 페이지에서 입력한 알림 설정(기기 토큰, Key ID, Team ID, 키 파일 경로)을 저장하는 파일.
    /// 켤 때 읽는다. nil이면 저장하지 않고 메모리에만 둔다.
    public var notificationSettingsFile: URL? = nil
    /// APNs 요청에 쓰는 세션 설정. 테스트는 가짜 APNs로 보내는 설정을 넣는다.
    public var apnsSession: URLSessionConfiguration = .ephemeral

    public init(
        videoHost: @escaping @Sendable () throws -> String,
        videoPort: UInt16,
        adminPort: UInt16,
        hlsRoot: URL,
        mediaDirectory: URL,
        mediaManifest: URL,
        devices: URL,
        ffmpegPath: String
    ) {
        self.videoHost = videoHost
        self.videoPort = videoPort
        self.adminPort = adminPort
        self.hlsRoot = hlsRoot
        self.mediaDirectory = mediaDirectory
        self.mediaManifest = mediaManifest
        self.devices = devices
        self.ffmpegPath = ffmpegPath
    }
}

/// ffmpeg가 스스로 끝나면 `delay` 뒤 다시 띄운다. 띄운 지 `quickExit`가 안 되어 끝나기를
/// `maxQuickExits`번 잇달아 되풀이하면 다시 띄우지 않고 멈춤으로 둔다.
public struct RestartPolicy: Sendable {
    public var delay: Duration
    public var quickExit: Duration
    public var maxQuickExits: Int

    public init(delay: Duration, quickExit: Duration, maxQuickExits: Int) {
        self.delay = delay
        self.quickExit = quickExit
        self.maxQuickExits = maxQuickExits
    }

    public static let standard = RestartPolicy(delay: .seconds(3), quickExit: .seconds(10), maxQuickExits: 3)
}
