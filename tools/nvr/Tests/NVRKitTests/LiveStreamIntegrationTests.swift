import Foundation
import ImageIO
import NVRKit
import Testing

/// 진짜 ffmpeg로 몇 초 송출해 결과물을 확인한다. 느리므로 따로 실행한다:
/// `NVR_INTEGRATION=1 swift test --filter Integration`
@Suite(
    "실시간 송출 통합(진짜 ffmpeg)",
    .enabled(if: ProcessInfo.processInfo.environment["NVR_INTEGRATION"] == "1"),
    .timeLimit(.minutes(1)))
struct LiveStreamIntegrationTests {
    @Test("testsrc를 송출하면 1080·480 마스터 목록과 2초 fMP4 조각, program_date_time이 생긴다")
    func liveOutput() async throws {
        let ffmpeg = try #require(findExecutable("ffmpeg"), "PATH에 ffmpeg가 없습니다")
        let env = try TestEnvironment()
        try makeTestSource(ffmpeg: ffmpeg, to: env.mediaDirectory.appendingPathComponent("testsrc.mp4"))
        try env.writeManifest(file: "testsrc.mp4")
        let server = try await NVRServer.start(env.configuration(ffmpeg: URL(fileURLWithPath: ffmpeg)))
        defer { server.stop() }
        let port = server.videoPort
        #expect(server.livePlaylistPaths == ["/live/nvr-1/ch1/master.m3u8"])

        // 조각이 3개 쌓일 때까지(약 6초) 기다린다.
        let variant = try await waitForPlaylist("/live/nvr-1/ch1/1080/index.m3u8", segments: 3, port: port)

        let master = try body(RawHTTP.get("/live/nvr-1/ch1/master.m3u8", port: port))
        #expect(master.contains("RESOLUTION=1920x1080"))
        #expect(master.contains("RESOLUTION=854x480"))
        #expect(master.contains("1080/index.m3u8") && master.contains("480/index.m3u8"))
        // H.265는 hvc1 태그여야 AVPlayer가 재생한다.
        #expect(master.contains(#"CODECS="hvc1."#))

        for playlist in [variant, try body(RawHTTP.get("/live/nvr-1/ch1/480/index.m3u8", port: port))] {
            #expect(playlist.contains("#EXT-X-MAP:URI="))
            #expect(playlist.contains("#EXT-X-PROGRAM-DATE-TIME:"))
            let durations = playlist.split(separator: "\n")
                .filter { $0.hasPrefix("#EXTINF:") }
                .compactMap { Double($0.dropFirst("#EXTINF:".count).split(separator: ",")[0]) }
            #expect(!durations.isEmpty)
            #expect(durations.allSatisfy { (1.9...2.1).contains($0) }, "조각 길이: \(durations)")
        }

        // 초기 조각 이름은 ffmpeg가 정한다(변형마다 번호가 붙는다). 목록의 EXT-X-MAP에서 읽는다.
        let mapLine = try #require(variant.split(separator: "\n").first { $0.hasPrefix("#EXT-X-MAP:URI=") })
        let initName = mapLine.dropFirst(#"#EXT-X-MAP:URI=""#.count).prefix { $0 != "\"" }
        let initSegment = try RawHTTP.get("/live/nvr-1/ch1/1080/\(initName)", port: port)
        #expect(initSegment.status == 200)
        #expect(initSegment.header("Content-Type") == "video/mp4")
        #expect(initSegment.body.range(of: Data("moov".utf8)) != nil)
        #expect(initSegment.body.range(of: Data("hvc1".utf8)) != nil)

        let firstSegment = try #require(variant.split(separator: "\n").first { $0.hasSuffix(".m4s") })
        let segment = try RawHTTP.get("/live/nvr-1/ch1/1080/\(firstSegment)", port: port)
        #expect(segment.status == 200)
        #expect(segment.header("Content-Type") == "video/mp4")
        #expect(segment.body.range(of: Data("moof".utf8)) != nil)
    }

    @Test("관리자 페이지로 송출을 멈췄다 다시 켜면 목록이 이어지고 그 자리에 EXT-X-DISCONTINUITY가 들어간다")
    func discontinuityAfterRestart() async throws {
        let ffmpeg = try #require(findExecutable("ffmpeg"), "PATH에 ffmpeg가 없습니다")
        let env = try TestEnvironment()
        try makeTestSource(ffmpeg: ffmpeg, to: env.mediaDirectory.appendingPathComponent("testsrc.mp4"))
        try env.writeManifest(file: "testsrc.mp4")
        let server = try await NVRServer.start(env.configuration(ffmpeg: URL(fileURLWithPath: ffmpeg)))
        defer { server.stop() }
        let path = "/live/nvr-1/ch1/1080/index.m3u8"
        _ = try await waitForPlaylist(path, segments: 2, port: server.videoPort)

        #expect(try Admin.post("/live/nvr-1/ch1/stop", port: server.adminPort).status == 303)
        let stopped = try String(contentsOf: env.hlsRoot.appendingPathComponent("live/nvr-1/ch1/1080/index.m3u8"),
                                 encoding: .utf8)
        // 실시간 목록은 끝나지 않은 목록이다. 끝 표시가 있으면 앱이 녹화 영상으로 여긴다.
        #expect(!stopped.contains("#EXT-X-ENDLIST"))
        let stoppedSegments = stopped.split(separator: "\n").filter { $0.hasSuffix(".m4s") }
        let lastBeforeStop = try #require(stoppedSegments.last)
        try await Task.sleep(for: .seconds(1))
        #expect(try Admin.post("/live/nvr-1/ch1/start", port: server.adminPort).status == 303)

        let after = try await waitForPlaylist(path, segments: stoppedSegments.count + 2, port: server.videoPort)
        let lines = after.split(separator: "\n")
        // 끊기기 전 조각이 그대로 앞에 있고, 마지막 조각 바로 뒤에 끊김 표시, 그 뒤로 새 조각이 이어진다.
        // (ffmpeg는 append_list로 처음 쓸 때도 목록 맨 앞에 끊김 표시를 하나 넣는다.)
        #expect(Array(lines.filter { $0.hasSuffix(".m4s") }.prefix(stoppedSegments.count)) == stoppedSegments)
        let stopIndex = try #require(lines.firstIndex(of: lastBeforeStop))
        let rest = lines[(stopIndex + 1)...]
        let nextSegment = try #require(rest.firstIndex { $0.hasSuffix(".m4s") })
        #expect(lines[(stopIndex + 1)..<nextSegment].contains("#EXT-X-DISCONTINUITY"), "\(after)")
        #expect(!after.contains("#EXT-X-ENDLIST"))
        let segmentNames = lines.filter { $0.hasSuffix(".m4s") }
        #expect(Set(segmentNames).count == segmentNames.count, "조각 이름이 겹침: \(segmentNames)")
    }

    @Test("testsrc를 송출하면 곧 still.jpg가 생기고 640×360 JPEG로 읽힌다")
    func stillImage() async throws {
        let ffmpeg = try #require(findExecutable("ffmpeg"), "PATH에 ffmpeg가 없습니다")
        let env = try TestEnvironment()
        try makeTestSource(ffmpeg: ffmpeg, to: env.mediaDirectory.appendingPathComponent("testsrc.mp4"))
        try env.writeManifest(file: "testsrc.mp4")
        let server = try await NVRServer.start(env.configuration(ffmpeg: URL(fileURLWithPath: ffmpeg)))
        defer { server.stop() }
        let port = server.videoPort

        // 정지 이미지는 켜자마자 한 장 나온다(그 뒤로는 1분마다).
        var still: RawResponse?
        let appeared = try await eventually(timeout: 10) {
            still = try RawHTTP.get("/live/nvr-1/ch1/still.jpg", port: port)
            return still?.status == 200
        }
        try #require(appeared, "10초 안에 still.jpg가 생기지 않았습니다")
        let response = try #require(still)

        #expect(response.header("Content-Type") == "image/jpeg")
        #expect(response.header("Last-Modified") != nil)
        // 다 쓴 JPEG만 내준다: SOI(FF D8 FF)로 시작해 EOI(FF D9)로 끝난다.
        #expect(response.body.starts(with: [0xFF, 0xD8, 0xFF]))
        #expect(response.body.suffix(2).elementsEqual([0xFF, 0xD9]))
        let source = try #require(CGImageSourceCreateWithData(response.body as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 640)
        #expect(image.height == 360)
    }

    private func body(_ response: RawResponse) throws -> String {
        try #require(response.status == 200)
        return String(decoding: response.body, as: UTF8.self)
    }

    private func waitForPlaylist(_ path: String, segments: Int, port: UInt16) async throws -> String {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            let response = try RawHTTP.get(path, port: port)
            let text = String(decoding: response.body, as: UTF8.self)
            if response.status == 200, text.components(separatedBy: "#EXTINF:").count - 1 >= segments {
                return text
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        Issue.record("\(path)에 조각 \(segments)개가 생기지 않았습니다")
        throw CancellationError()
    }

    /// ffmpeg 내장 테스트 영상(`lavfi testsrc`)으로 1080p·30fps 원본을 만든다.
    private func makeTestSource(ffmpeg: String, to url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-hide_banner", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "testsrc=size=1920x1080:rate=30", "-t", "5",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", url.path,
        ]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    private func findExecutable(_ name: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        return (path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"])
            .map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
