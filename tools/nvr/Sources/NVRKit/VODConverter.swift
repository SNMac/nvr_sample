import Foundation

/// 지난 날 VOD 변환(`swift run nvr make-vod`) 설정. 서버를 켜지 않고 변환만 한다.
public struct VODConfiguration: Sendable {
    /// HLS 출력 폴더. VOD는 그 아래 `vod/`에 쓴다.
    public var hlsRoot: URL
    /// 샘플 원본 폴더.
    public var mediaDirectory: URL
    /// 채널 짝 파일(`tools/media.json`). 이 파일의 채널을 모두 변환한다.
    public var mediaManifest: URL
    public var ffmpegPath: String
    /// 구간 하나의 길이.
    public var duration: Duration = .seconds(600)
    /// `libx265` 프리셋.
    public var preset = VODArguments.preset

    public init(hlsRoot: URL, mediaDirectory: URL, mediaManifest: URL, ffmpegPath: String) {
        self.hlsRoot = hlsRoot
        self.mediaDirectory = mediaDirectory
        self.mediaManifest = mediaManifest
        self.ffmpegPath = ffmpegPath
    }
}

/// 지난 날 VOD 변환. 규칙은 `tools/README.md` 「지난 날 VOD」.
public enum VODConverter {
    /// 지난 날 구간: 며칠 전, 시작 시각(시). 폴더 이름은 `d<며칠 전>-<HHmm>`(예: `d1-1400`).
    static let segments: [(daysAgo: Int, hour: Int)] = [(1, 14), (3, 9), (5, 22)]

    /// 구간 하나의 변환.
    private struct Job {
        /// 로그와 오류에 쓰는 이름. 예: `nvr-1 CH2 d1-1400`
        let label: String
        let source: URL
        /// 구간 폴더. 예: `hls/vod/nvr-1/ch2/d1-1400`
        let output: URL
        /// OSD 시각의 시작(자정부터 초).
        let clockOffset: Int
    }

    /// 채널 짝 파일의 채널마다 세 구간을 차례로 변환한다. libx265가 코어를 다 쓰므로 한 번에 하나씩 돌린다.
    /// 변환하기 전에 ffmpeg와 그 drawtext 필터·libx265 인코더, 채널 짝 파일, 원본 파일을 모두 확인한다.
    /// 몇 시간 변환한 뒤에야 빠진 것을 알게 되지 않도록.
    public static func convertAll(_ configuration: VODConfiguration, log: @Sendable (String) -> Void) throws {
        let ffmpeg = configuration.ffmpegPath
        guard FileManager.default.isExecutableFile(atPath: ffmpeg) else {
            throw NVRStartError.ffmpegNotFound(path: ffmpeg)
        }
        try FFmpegLocator.requireDrawtext(ffmpegPath: ffmpeg)
        try FFmpegLocator.requireVODEncoder(ffmpegPath: ffmpeg)
        let manifest = try MediaManifest.load(from: configuration.mediaManifest)
        let vodRoot = configuration.hlsRoot.appendingPathComponent("vod")
        let jobs = try manifest.channels.flatMap { channel in
            let label = "\(channel.deviceId) CH\(channel.channel)"
            let source = configuration.mediaDirectory.appendingPathComponent(channel.file)
            guard FileManager.default.fileExists(atPath: source.path) else {
                throw NVRStartError.sourceMissing(channel: label, path: source.path)
            }
            return segments.map { segment in
                let name = String(format: "d%d-%02d00", segment.daysAgo, segment.hour)
                return Job(
                    label: "\(label) \(name)", source: source,
                    output: vodRoot.appendingPathComponent("\(channel.deviceId)/ch\(channel.channel)/\(name)"),
                    clockOffset: segment.hour * 3600)
            }
        }

        for (index, job) in jobs.enumerated() {
            log("변환 중: \(job.label) (\(index + 1)/\(jobs.count))")
            try convert(job, configuration)
        }
    }

    private static func convert(_ job: Job, _ configuration: VODConfiguration) throws {
        // 이전 결과를 지운다. 조각 수가 줄어도 옛 조각이 남지 않도록 폴더째 새로 만든다.
        // 화질 폴더는 ffmpeg가 만들지 않으므로 미리 만든다.
        let fm = FileManager.default
        if fm.fileExists(atPath: job.output.path) { try fm.removeItem(at: job.output) }
        for variant in LiveStreamArguments.variantNames {
            try fm.createDirectory(at: job.output.appendingPathComponent(variant), withIntermediateDirectories: true)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: configuration.ffmpegPath)
        process.arguments = VODArguments.make(
            source: job.source, outputDirectory: job.output, clockOffset: job.clockOffset,
            duration: configuration.duration, preset: configuration.preset)
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw NVRStartError.vodFailed(segment: job.label, status: process.terminationStatus)
        }
    }
}

/// 지난 날 VOD ffmpeg 인자. 화질 단계·조각·키프레임·코덱은 실시간(`LiveStreamArguments`)과 같다.
enum VODArguments {
    static let encoder = "libx265"
    /// 미리 변환하므로 실시간보다 느려도 같은 비트레이트에서 화질이 나은 프리셋을 쓴다(ADR 0009).
    static let preset = "slow"

    /// - Parameter clockOffset: OSD 시각의 시작(자정부터 초). 영상 시각 0초가 이 시각이 된다.
    static func make(source: URL, outputDirectory: URL, clockOffset: Int, duration: Duration, preset: String) -> [String] {
        let out = outputDirectory.path
        // 오른쪽 위에 구간 시작 시각부터 흐르는 시각(시:분:초). 날짜는 시연일에 따라 달라지므로 박지 않는다.
        // 글꼴·위치·크기·바탕은 실시간 OSD와 같다.
        let clock = [
            "fontfile=/System/Library/Fonts/Menlo.ttc",
            "text='%{pts\\:gmtime\\:\(clockOffset)\\:%T}'",
            "x=w-tw-32", "y=32",
            "fontsize=48", "fontcolor=white",
            "box=1", "boxcolor=black@0.5", "boxborderw=8",
        ].joined(separator: ":")
        let filter = "[0:v]drawtext=\(clock),split=2[v1080][v480in];[v480in]scale=854:480[v480]"

        return [
            "-hide_banner", "-nostdin", "-loglevel", "warning", "-y",
            // 원본이 구간보다 짧으면 반복해 채운다. 반복해도 시각(pts)은 이어진다.
            "-stream_loop", "-1", "-i", source.path,
            "-an", "-dn", "-sn",
            "-t", String(format: "%g", duration.timeInterval),
            "-filter_complex", filter,
            "-map", "[v1080]", "-map", "[v480]",
            // AVPlayer는 hvc1 태그의 HEVC만 재생한다.
            "-c:v", encoder, "-preset", preset, "-profile:v", "main", "-tag:v", "hvc1", "-pix_fmt", "yuv420p",
            // 2초마다 IDR. 장면 전환 키프레임과 열린 GOP를 막아 조각마다 따로 재생·이어 붙이기가 되게 한다.
            "-x265-params", "keyint=60:min-keyint=60:scenecut=0:open-gop=0:log-level=error", "-forced-idr", "1",
            "-b:v:0", "4M", "-maxrate:v:0", "4M", "-bufsize:v:0", "8M",
            "-b:v:1", "1M", "-maxrate:v:1", "1M", "-bufsize:v:1", "2M",
            "-force_key_frames", "expr:gte(t,n_forced*2)", "-g", "60",
            "-f", "hls",
            "-hls_time", "2",
            "-hls_segment_type", "fmp4",
            // 끝이 있는 목록(EXT-X-PLAYLIST-TYPE:VOD, EXT-X-ENDLIST)에 조각을 모두 남긴다.
            "-hls_playlist_type", "vod",
            "-hls_list_size", "0",
            "-hls_flags", "independent_segments",
            "-hls_segment_filename", "\(out)/%v/seg_%d.m4s",
            "-master_pl_name", "master.m3u8",
            "-var_stream_map", "v:0,name:1080 v:1,name:480",
            "\(out)/%v/index.m3u8",
        ]
    }
}
