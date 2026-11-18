import Foundation

/// 서버 조립 진입점. 설정 하나로 영상 서버와 송출을 띄우고 멈춘다.
/// 실행(`nvr`)과 테스트가 같은 진입점을 쓴다.
public final class NVRServer: Sendable {
    /// 영상 서버가 실제로 연 포트.
    public let videoPort: UInt16
    /// 송출하는 채널의 실시간 마스터 목록 경로. 예: `/live/nvr-1/ch1/master.m3u8`
    public let livePlaylistPaths: [String]

    private let videoServer: HTTPServer
    private let streamer: LiveStreamer
    private let watchdog: Process

    private init(
        videoPort: UInt16, livePlaylistPaths: [String], videoServer: HTTPServer, streamer: LiveStreamer,
        watchdog: Process
    ) {
        self.videoPort = videoPort
        self.livePlaylistPaths = livePlaylistPaths
        self.videoServer = videoServer
        self.streamer = streamer
        self.watchdog = watchdog
    }

    /// 시작 검사(ffmpeg, 채널 짝 파일, 원본 파일, 포트)를 통과하면 영상 서버를 열고 송출을 시작한다.
    public static func start(_ configuration: NVRConfiguration) async throws -> NVRServer {
        guard FileManager.default.isExecutableFile(atPath: configuration.ffmpegPath) else {
            throw NVRStartError.ffmpegNotFound(path: configuration.ffmpegPath)
        }
        let manifest = try MediaManifest.load(from: configuration.mediaManifest)
        let sources = try manifest.channels.map { channel in
            let source = configuration.mediaDirectory.appendingPathComponent(channel.file)
            guard FileManager.default.fileExists(atPath: source.path) else {
                throw NVRStartError.sourceMissing(channel: channel.label, path: source.path)
            }
            return (channel, source)
        }

        let video = VideoServer(hlsRoot: configuration.hlsRoot)
        let http = HTTPServer(host: configuration.videoHost, port: configuration.videoPort, handler: video.handle)
        let port = try await http.start()

        let liveRoot = configuration.hlsRoot.appendingPathComponent("live")
        // 포트를 잡은 뒤에 치운다. 포트가 쓰이고 있으면(도구가 이미 켜져 있으면) 그 도구의 ffmpeg는 건드리지 않는다.
        LeftoverFFmpeg.terminate(liveRoot: liveRoot)
        let streamer = LiveStreamer(ffmpegPath: configuration.ffmpegPath)
        let watchdog: Process
        do {
            for (channel, source) in sources {
                try streamer.start(
                    channel, source: source, outputDirectory: liveRoot.appendingPathComponent(channel.livePath))
            }
            watchdog = try LeftoverFFmpeg.startWatchdog(liveRoot: liveRoot)
        } catch {
            streamer.stopAll()
            http.stop()
            throw error
        }
        return NVRServer(
            videoPort: port,
            livePlaylistPaths: manifest.channels.map { "/live/\($0.livePath)/master.m3u8" },
            videoServer: http,
            streamer: streamer,
            watchdog: watchdog)
    }

    /// 송출(ffmpeg)을 모두 끝내고 영상 서버를 닫는다.
    public func stop() {
        streamer.stopAll()
        watchdog.terminate()
        videoServer.stop()
    }
}
