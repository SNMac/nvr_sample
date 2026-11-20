import Foundation
import NVRKit
import Synchronization
import Testing

@Suite("지난 날 VOD")
struct VODTests {
    @Test("채널 짝 파일의 채널마다 세 구간을 libx265 HLS로 변환하고, 구간 시작 시각부터 OSD를 박는다")
    func convertsEveryChannelAndSegment() async throws {
        let env = try TestEnvironment()
        try env.writeChannels([
            TestChannel(deviceId: "nvr-1", no: 1, name: "정문"),
            TestChannel(deviceId: "nvr-2", no: 1, name: "하역장"),
        ])
        try env.useFinishingFFmpeg()

        try VODConverter.convertAll(vodConfiguration(env)) { _ in }

        let launches = try await env.ffmpegLaunches(expected: 6, timeout: 0.5)
        #expect(launches.count == 6)
        // 구간 폴더 → 그 구간의 OSD 시작 시각(자정부터 초): 어제 14:00, 3일 전 09:00, 5일 전 22:00.
        let expected: [String: (source: String, clock: String)] = [
            "nvr-1/ch1/d1-1400": ("nvr-1-ch1.mp4", "50400"),
            "nvr-1/ch1/d3-0900": ("nvr-1-ch1.mp4", "32400"),
            "nvr-1/ch1/d5-2200": ("nvr-1-ch1.mp4", "79200"),
            "nvr-2/ch1/d1-1400": ("nvr-2-ch1.mp4", "50400"),
            "nvr-2/ch1/d3-0900": ("nvr-2-ch1.mp4", "32400"),
            "nvr-2/ch1/d5-2200": ("nvr-2-ch1.mp4", "79200"),
        ]
        var seen: Set<String> = []
        for arguments in launches.values {
            let output = try #require(arguments.last)
            let segment = try #require(expected.keys.first {
                output == env.hlsRoot.appendingPathComponent("vod/\($0)").path + "/%v/index.m3u8"
            }, "출력 경로: \(output)")
            seen.insert(segment)
            let (source, clock) = try #require(expected[segment])

            // 다시 만들 때 출력 파일이 남아 있어도 묻지 않고 덮어쓴다(-nostdin이면 묻는 대신 멈춘다).
            #expect(arguments.contains("-y"))
            // 원본을 반복해 넣고 10분에서 끊는다.
            #expect(arguments.value(after: "-stream_loop") == "-1")
            #expect(arguments.value(after: "-i") == env.mediaDirectory.appendingPathComponent(source).path)
            #expect(arguments.value(after: "-t") == "600")
            #expect(!arguments.contains("-re"))
            // 실시간과 같은 H.265(hvc1)·두 화질·2초 fMP4 조각·2초 키프레임. 미리 변환하므로 효율 좋은 프리셋.
            #expect(arguments.value(after: "-c:v") == "libx265")
            #expect(arguments.value(after: "-preset") == "slow")
            #expect(arguments.value(after: "-tag:v") == "hvc1")
            #expect(arguments.value(after: "-b:v:0") == "4M")
            #expect(arguments.value(after: "-b:v:1") == "1M")
            #expect(arguments.value(after: "-hls_time") == "2")
            #expect(arguments.value(after: "-hls_segment_type") == "fmp4")
            #expect(arguments.value(after: "-hls_playlist_type") == "vod")
            #expect(arguments.value(after: "-force_key_frames") == "expr:gte(t,n_forced*2)")
            #expect(arguments.value(after: "-master_pl_name") == "master.m3u8")
            let streams = try #require(arguments.value(after: "-var_stream_map"))
            #expect(streams.contains("name:1080") && streams.contains("name:480"))
            // 오른쪽 위 시각은 구간 시작 시각부터 흐르고 날짜는 없다.
            let filter = try #require(arguments.value(after: "-filter_complex"))
            #expect(filter.contains("drawtext="))
            #expect(filter.contains(#"%{pts\:gmtime\:\#(clock)\:%T}"#), "\(filter)")
            #expect(filter.contains("x=w-tw-32"))
            #expect(filter.contains("scale=854:480"))
        }
        #expect(seen == Set(expected.keys))
    }

    @Test("다시 변환하면 구간 폴더의 이전 결과를 지우고 새로 쓴다. 실시간 폴더는 건드리지 않는다")
    func overwritesPreviousResult() async throws {
        let env = try TestEnvironment()
        try env.useFinishingFFmpeg()
        let stale = try env.writeHLSFile("vod/nvr-1/ch1/d1-1400/1080/seg_99.m4s")
        let live = try env.writeHLSFile("live/nvr-1/ch1/1080/seg_0.m4s")

        try VODConverter.convertAll(vodConfiguration(env)) { _ in }

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: live.path))
        // 화질 폴더는 ffmpeg가 만들지 않으므로 미리 만들어 둔다.
        for segment in ["d1-1400", "d3-0900", "d5-2200"] {
            for variant in ["1080", "480"] {
                let folder = env.hlsRoot.appendingPathComponent("vod/nvr-1/ch1/\(segment)/\(variant)")
                #expect(FileManager.default.fileExists(atPath: folder.path), "\(folder.path)")
            }
        }
    }

    @Test("원본 파일이 하나라도 없으면 어느 채널의 어떤 파일인지 알려 주고 아무것도 변환하지 않는다")
    func missingSource() async throws {
        let env = try TestEnvironment()
        try env.writeChannels([
            TestChannel(deviceId: "nvr-1", no: 1, name: "정문"),
            TestChannel(deviceId: "nvr-2", no: 1, name: "하역장"),
        ])
        let missing = env.mediaDirectory.appendingPathComponent("nvr-2-ch1.mp4")
        try FileManager.default.removeItem(at: missing)
        try env.useFinishingFFmpeg()

        let error = #expect(throws: NVRStartError.self) {
            try VODConverter.convertAll(vodConfiguration(env)) { _ in }
        }

        #expect(error == .sourceMissing(channel: "nvr-2 CH1", path: missing.path))
        #expect(try await env.ffmpegLaunches(expected: 1, timeout: 0.3).isEmpty)
    }

    @Test("ffmpeg에 libx265 인코더가 없으면 알려 주고 아무것도 변환하지 않는다")
    func missingEncoder() async throws {
        let env = try TestEnvironment()
        try env.useFinishingFFmpeg(encoders: ["hevc_videotoolbox"])

        let error = #expect(throws: NVRStartError.self) {
            try VODConverter.convertAll(vodConfiguration(env)) { _ in }
        }

        #expect(error == .encoderMissing(path: env.fakeFFmpeg.path, encoder: "libx265", purpose: "지난 날 VOD 변환"))
        #expect(error?.description.contains("지난 날 VOD") == true)
        #expect(error?.description.contains("ffmpeg-full") == true)
        #expect(try await env.ffmpegLaunches(expected: 1, timeout: 0.3).isEmpty)
    }

    @Test("ffmpeg가 없거나 drawtext 필터가 없으면 알려 주고 아무것도 변환하지 않는다")
    func missingFFmpegOrDrawtext() async throws {
        let env = try TestEnvironment()
        var configuration = vodConfiguration(env)
        configuration.ffmpegPath = env.root.appendingPathComponent("no-ffmpeg").path

        let notFound = #expect(throws: NVRStartError.self) {
            try VODConverter.convertAll(configuration) { _ in }
        }
        try env.useFinishingFFmpeg(filters: ["scale"])
        let noDrawtext = #expect(throws: NVRStartError.self) {
            try VODConverter.convertAll(vodConfiguration(env)) { _ in }
        }

        #expect(notFound == .ffmpegNotFound(path: configuration.ffmpegPath))
        #expect(noDrawtext == .drawtextMissing(path: env.fakeFFmpeg.path))
        #expect(try await env.ffmpegLaunches(expected: 1, timeout: 0.3).isEmpty)
    }

    @Test("채널 짝 파일을 읽을 수 없으면 알려 주고 아무것도 변환하지 않는다")
    func unreadableManifest() async throws {
        let env = try TestEnvironment()
        try env.useFinishingFFmpeg()
        try FileManager.default.removeItem(at: env.manifest)

        let error = #expect(throws: NVRStartError.self) {
            try VODConverter.convertAll(vodConfiguration(env)) { _ in }
        }

        #expect(error == .manifestUnreadable(path: env.manifest.path, reason: "파일을 읽을 수 없습니다"))
        #expect(try await env.ffmpegLaunches(expected: 1, timeout: 0.3).isEmpty)
    }

    @Test("ffmpeg가 실패하면 어느 구간인지 알려 주고 거기서 멈춘다")
    func ffmpegFailure() async throws {
        let env = try TestEnvironment()
        try env.useFinishingFFmpeg(status: 1)

        let error = #expect(throws: VODConversionError.self) {
            try VODConverter.convertAll(vodConfiguration(env)) { _ in }
        }

        #expect(error == .ffmpegFailed(span: "nvr-1 CH1 d1-1400", status: 1))
        #expect(error?.description.contains("nvr-1 CH1 d1-1400") == true)
        #expect(try await env.ffmpegLaunches(expected: 2, timeout: 0.3).count == 1)
    }

    @Test("변환하는 구간과 전체 중 몇 번째인지 찍는다")
    func logsProgress() throws {
        let env = try TestEnvironment()
        try env.writeChannels([
            TestChannel(deviceId: "nvr-1", no: 1, name: "정문"),
            TestChannel(deviceId: "nvr-2", no: 3, name: "하역장"),
        ])
        try env.useFinishingFFmpeg()
        let lines = Mutex<[String]>([])

        try VODConverter.convertAll(vodConfiguration(env)) { line in lines.withLock { $0.append(line) } }

        let log = lines.withLock { $0 }.joined(separator: "\n")
        for (index, segment) in [
            "nvr-1 CH1 d1-1400", "nvr-1 CH1 d3-0900", "nvr-1 CH1 d5-2200",
            "nvr-2 CH3 d1-1400", "nvr-2 CH3 d3-0900", "nvr-2 CH3 d5-2200",
        ].enumerated() {
            #expect(log.contains("\(segment) (\(index + 1)/6)"), "\(log)")
        }
    }

    @Test("영상 서버는 VOD를 실시간과 같은 Content-Type으로 내주고, 끝난 목록이므로 캐시를 막지 않는다")
    func servesVOD() async throws {
        let env = try TestEnvironment()
        try env.writeHLSFile("vod/nvr-1/ch2/d1-1400/master.m3u8", "#EXTM3U\n")
        try env.writeHLSFile("vod/nvr-1/ch2/d1-1400/1080/index.m3u8", "#EXTM3U\n#EXT-X-ENDLIST\n")
        try env.writeHLSFile("vod/nvr-1/ch2/d1-1400/1080/init_0.mp4", "init")
        try env.writeHLSFile("vod/nvr-1/ch2/d1-1400/1080/seg_0.m4s", "segment")
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.videoPort

        for path in ["master.m3u8", "1080/index.m3u8"] {
            let playlist = try RawHTTP.get("/vod/nvr-1/ch2/d1-1400/\(path)", port: port)
            #expect(playlist.status == 200)
            #expect(playlist.header("Content-Type") == "application/vnd.apple.mpegurl")
            #expect(playlist.header("Cache-Control") == nil)
        }
        for (path, body) in [("1080/init_0.mp4", "init"), ("1080/seg_0.m4s", "segment")] {
            let response = try RawHTTP.get("/vod/nvr-1/ch2/d1-1400/\(path)", port: port)
            #expect(response.status == 200)
            #expect(response.header("Content-Type") == "video/mp4")
            #expect(response.body == Data(body.utf8))
        }
        #expect(try RawHTTP.get("/vod/nvr-1/ch2/d3-0900/master.m3u8", port: port).status == 404)
    }

    @Test("영상 서버는 VOD 경로로도 HLS 폴더 밖의 파일을 내주지 않는다", arguments: [
        "/vod/../secret.txt",
        "/vod/nvr-1/../../secret.txt",
        "/vod/%2e%2e/secret.txt",
        "/vod/nvr-1/ch2/%2E%2E%2F%2E%2E%2F%2E%2E%2F..%2Fsecret.txt",
    ])
    func vodOutsideRoot(path: String) async throws {
        let env = try TestEnvironment()
        try Data("SECRET".utf8).write(to: env.root.appendingPathComponent("secret.txt"))
        try env.writeHLSFile("vod/nvr-1/ch2/d1-1400/master.m3u8")
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        let response = try RawHTTP.get(path, port: server.videoPort)

        #expect([400, 403, 404].contains(response.status), "\(response.status)")
        #expect(response.body.range(of: Data("SECRET".utf8)) == nil)
    }

    private func vodConfiguration(_ env: TestEnvironment) -> VODConfiguration {
        VODConfiguration(
            hlsRoot: env.hlsRoot,
            mediaDirectory: env.mediaDirectory,
            mediaManifest: env.manifest,
            ffmpegPath: env.fakeFFmpeg.path)
    }
}
