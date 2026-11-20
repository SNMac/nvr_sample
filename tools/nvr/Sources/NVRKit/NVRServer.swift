import Foundation

/// 서버 조립 진입점. 설정 하나로 영상 서버, 관리자 페이지, 송출을 띄우고 멈춘다.
/// 실행(`nvr`)과 테스트가 같은 진입점을 쓴다.
public final class NVRServer: Sendable {
    /// 관리자 페이지를 늘 여는 주소. 원격 모드면 Wi‑Fi 주소에도 연다(`tools/README.md` 「보안 원칙」).
    public static let adminHost = "127.0.0.1"

    /// 영상 서버가 실제로 연 포트. 주소가 바뀌어 다시 열어도 같은 포트를 쓴다.
    public let videoPort: UInt16
    /// 관리자 페이지가 실제로 연 포트.
    public let adminPort: UInt16
    /// 송출하는 채널의 실시간 마스터 목록 경로. 예: `/live/nvr-1/ch1/master.m3u8`
    public let livePlaylistPaths: [String]

    private let video: VideoEndpoint
    private let admin: HTTPServer
    /// 원격 관리자 페이지(Wi‑Fi 주소의 같은 포트). 원격 모드가 아니면 nil.
    private let remoteAdmin: VideoEndpoint?
    private let streamer: LiveStreamer
    private let watchdog: Process

    private init(
        videoPort: UInt16, adminPort: UInt16, livePlaylistPaths: [String], video: VideoEndpoint, admin: HTTPServer,
        remoteAdmin: VideoEndpoint?, streamer: LiveStreamer, watchdog: Process
    ) {
        self.videoPort = videoPort
        self.adminPort = adminPort
        self.livePlaylistPaths = livePlaylistPaths
        self.video = video
        self.admin = admin
        self.remoteAdmin = remoteAdmin
        self.streamer = streamer
        self.watchdog = watchdog
    }

    /// 영상 서버가 지금 열린 주소. 주소가 없어 닫혔으면 nil.
    public var videoHost: String? {
        if case .open(let host) = video.status { host } else { nil }
    }

    /// 원격 관리자 페이지가 지금 열린 주소. 원격 모드가 아니거나 주소가 없어 닫혔으면 nil.
    public var remoteAdminHost: String? {
        if case .open(let host) = remoteAdmin?.status { host } else { nil }
    }

    /// 지금 영상 서버 주소를 넣은 앱 실행 명령.
    public static func appRunCommand(videoAddress: String) -> String {
        "fvm flutter run --dart-define=NVR_HOST=\(videoAddress)"
    }

    /// 시작 검사(ffmpeg와 그 drawtext 필터·송출 인코더, devices.json, 채널 짝 파일, 원본 파일, Wi‑Fi 주소, 포트)를 통과하면
    /// 영상 서버와 관리자 페이지를 열고 켜진 채널의 송출을 시작한다.
    public static func start(_ configuration: NVRConfiguration) async throws -> NVRServer {
        guard FileManager.default.isExecutableFile(atPath: configuration.ffmpegPath) else {
            throw NVRStartError.ffmpegNotFound(path: configuration.ffmpegPath)
        }
        try FFmpegLocator.requireDrawtext(ffmpegPath: configuration.ffmpegPath)
        try FFmpegLocator.requireEncoder(ffmpegPath: configuration.ffmpegPath)
        let catalog = try DeviceCatalog.load(from: configuration.devices)
        let manifest = try MediaManifest.load(from: configuration.mediaManifest)
        let channels = try catalog.liveChannels(
            manifest: manifest, manifestPath: configuration.mediaManifest.path,
            mediaDirectory: configuration.mediaDirectory)

        let liveRoot = configuration.hlsRoot.appendingPathComponent("live")
        let streamer = LiveStreamer(
            ffmpegPath: configuration.ffmpegPath, channels: channels, liveRoot: liveRoot,
            policy: configuration.restartPolicy)
        let videoServer = VideoServer(hlsRoot: configuration.hlsRoot) { streamer.status($0)?.isLive == true }
        let video = VideoEndpoint(
            readHost: configuration.videoHost, handler: videoServer.handle,
            interval: configuration.addressCheckInterval, onChange: configuration.onVideoAddressChange)
        let videoPort = try await video.open(port: configuration.videoPort)

        let access = AdminAccess(subnets: configuration.adminAllowedSubnets, remoteHost: configuration.remoteAdminHost)
        let page = AdminPage(
            access: access,
            channels: channels,
            streamer: streamer,
            video: video,
            sender: NotificationSender(settingsFile: configuration.notificationSettingsFile, session: configuration.apnsSession),
        )
        let admin = HTTPServer(host: adminHost, port: configuration.adminPort, handler: page.handle)
        let adminPort: UInt16
        do {
            adminPort = try await admin.start()
        } catch {
            video.stop()
            throw error
        }
        // 원격 모드: 127.0.0.1에서 실제로 잡은 포트를 Wi‑Fi 주소에도 연다. 주소가 바뀌면 영상 서버처럼 따라간다.
        let remoteAdmin = configuration.remoteAdminHost.map {
            VideoEndpoint(
                readHost: $0, handler: page.handle, interval: configuration.addressCheckInterval,
                onChange: configuration.onRemoteAdminAddressChange, name: "원격 관리자 페이지")
        }
        do {
            _ = try await remoteAdmin?.open(port: adminPort)
        } catch {
            admin.stop()
            video.stop()
            throw error
        }

        // 포트를 잡은 뒤에 치운다. 포트가 쓰이고 있으면(도구가 이미 켜져 있으면) 그 도구의 ffmpeg는 건드리지 않는다.
        LeftoverFFmpeg.terminate(liveRoot: liveRoot)
        LiveFolders.clearStale(liveRoot: liveRoot)
        let watchdog: Process
        do {
            try streamer.startAll()
            watchdog = try LeftoverFFmpeg.startWatchdog(liveRoot: liveRoot)
        } catch {
            streamer.stopAll()
            remoteAdmin?.stop()
            admin.stop()
            video.stop()
            throw error
        }
        video.startMonitoring()
        remoteAdmin?.startMonitoring()
        return NVRServer(
            videoPort: videoPort,
            adminPort: adminPort,
            livePlaylistPaths: channels.map { "/live/\($0.livePath)/master.m3u8" },
            video: video,
            admin: admin,
            remoteAdmin: remoteAdmin,
            streamer: streamer,
            watchdog: watchdog)
    }

    /// 송출(ffmpeg)을 모두 끝내고 영상 서버와 관리자 페이지(원격 포함)를 닫는다.
    public func stop() {
        video.stop()
        streamer.stopAll()
        watchdog.terminate()
        remoteAdmin?.stop()
        admin.stop()
    }
}
