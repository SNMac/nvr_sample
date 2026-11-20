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
    static let spans: [(daysAgo: Int, hour: Int)] = [(1, 14), (3, 9), (5, 22)]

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
        try FFmpegLocator.requireEncoder(VODArguments.encoder, for: "지난 날 VOD 변환", ffmpegPath: ffmpeg)
        let manifest = try MediaManifest.load(from: configuration.mediaManifest)
        let vodRoot = configuration.hlsRoot.appendingPathComponent("vod")
        let jobs = try manifest.channels.flatMap { channel in
            let label = "\(channel.deviceId) CH\(channel.channel)"
            let source = configuration.mediaDirectory.appendingPathComponent(channel.file)
            guard FileManager.default.fileExists(atPath: source.path) else {
                throw NVRStartError.sourceMissing(channel: label, path: source.path)
            }
            return spans.map { span in
                let name = String(format: "d%d-%02d00", span.daysAgo, span.hour)
                return Job(
                    label: "\(label) \(name)", source: source,
                    output: vodRoot.appendingPathComponent("\(channel.deviceId)/ch\(channel.channel)/\(name)"),
                    clockOffset: span.hour * 3600)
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
        for variant in HLSLadder.variantNames {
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
            throw VODConversionError.ffmpegFailed(span: job.label, status: process.terminationStatus)
        }
    }
}

/// 지난 날 VOD 변환 중 생긴 오류(변환 전 검사의 오류는 `NVRStartError`). 터미널에 그대로 찍을 수 있는 문장을 준다.
public enum VODConversionError: Error, Equatable, CustomStringConvertible {
    /// 구간(예: `nvr-1 CH2 d1-1400`) 하나를 변환하던 ffmpeg가 실패했다.
    case ffmpegFailed(span: String, status: Int32)

    public var description: String {
        switch self {
        case .ffmpegFailed(let span, let status):
            "\(span) 지난 날 VOD 변환 중 ffmpeg가 실패했습니다(종료 코드 \(status)). 위에 찍힌 ffmpeg 메시지를 보세요"
        }
    }
}

/// 지난 날 VOD ffmpeg 인자. 화질 단계·키프레임·HLS 출력은 실시간과 같다(`HLSLadder`).
enum VODArguments {
    static let encoder = "libx265"
    /// 미리 변환하므로 실시간보다 느려도 같은 비트레이트에서 화질이 나은 프리셋을 쓴다(ADR 0009).
    static let preset = "slow"

    /// - Parameter clockOffset: OSD 시각의 시작(자정부터 초). 영상 시각 0초가 이 시각이 된다.
    static func make(source: URL, outputDirectory: URL, clockOffset: Int, duration: Duration, preset: String) -> [String] {
        // 구간 시작 시각부터 흐르는 시각(시:분:초). 날짜는 시연일에 따라 달라지므로 박지 않는다.
        let filter = HLSLadder.filter(clock: "%{pts\\:gmtime\\:\(clockOffset)\\:%T}")

        return [
            "-hide_banner", "-nostdin", "-loglevel", "warning", "-y",
            // 원본이 구간보다 짧으면 반복해 채운다. 반복해도 시각(pts)은 이어진다.
            "-stream_loop", "-1", "-i", source.path,
            "-an", "-dn", "-sn",
            "-t", String(format: "%g", duration.timeInterval),
            "-filter_complex", filter,
        ] + HLSLadder.mapArguments + [
            // AVPlayer는 hvc1 태그의 HEVC만 재생한다.
            "-c:v", encoder, "-preset", preset, "-profile:v", "main", "-tag:v", "hvc1", "-pix_fmt", "yuv420p",
            // 2초마다 IDR. 장면 전환 키프레임과 열린 GOP를 막아 조각마다 따로 재생·이어 붙이기가 되게 한다.
            "-x265-params", "keyint=60:min-keyint=60:scenecut=0:open-gop=0:log-level=error", "-forced-idr", "1",
        ] + HLSLadder.rateArguments
            + HLSLadder.keyframeArguments
            + HLSLadder.hlsArguments + [
                // 끝이 있는 목록(EXT-X-PLAYLIST-TYPE:VOD, EXT-X-ENDLIST)에 조각을 모두 남긴다.
                "-hls_playlist_type", "vod",
                "-hls_list_size", "0",
                "-hls_flags", "independent_segments",
            ] + HLSLadder.outputArguments(outputDirectory)
    }
}
