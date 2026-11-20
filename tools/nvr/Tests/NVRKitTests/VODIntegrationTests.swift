import Foundation
import NVRKit
import Testing

/// 진짜 ffmpeg로 짧은 지난 날 VOD를 만들어 영상 서버로 받아 본다. 느리므로 따로 실행한다:
/// `NVR_INTEGRATION=1 swift test --filter Integration`
@Suite(
    "지난 날 VOD 통합(진짜 ffmpeg)",
    .enabled(if: ProcessInfo.processInfo.environment["NVR_INTEGRATION"] == "1"),
    .timeLimit(.minutes(1)))
struct VODIntegrationTests {
    @Test("""
        testsrc를 두 번 변환하면 두 번째도 성공해 이전 결과를 바꾸고, 세 구간마다 1080·480 H.265 마스터 목록과 \
        2초 fMP4 조각이 생겨 영상 서버가 내준다
        """)
    func vodOutput() async throws {
        let ffmpeg = try #require(findExecutable("ffmpeg"), "PATH에 ffmpeg가 없습니다")
        let env = try TestEnvironment()
        try makeTestSource(ffmpeg: ffmpeg, to: env.mediaDirectory.appendingPathComponent("testsrc.mp4"))
        try env.writeManifest(file: "testsrc.mp4")
        // 5초 원본보다 긴 6초로 줄여 반복을 거치게 한다. 테스트가 오래 걸리지 않도록 가장 빠른 프리셋을 쓴다.
        var configuration = VODConfiguration(
            hlsRoot: env.hlsRoot, mediaDirectory: env.mediaDirectory, mediaManifest: env.manifest,
            ffmpegPath: ffmpeg)
        configuration.duration = .seconds(6)
        configuration.preset = "ultrafast"

        try VODConverter.convertAll(configuration) { _ in }
        // 다시 만들기: 출력 파일이 이미 있어도 ffmpeg가 멈추지 않고, 이전 결과는 남지 않는다.
        let stale = try env.writeHLSFile("vod/nvr-1/ch1/d1-1400/1080/seg_99.m4s")
        try VODConverter.convertAll(configuration) { _ in }
        #expect(!FileManager.default.fileExists(atPath: stale.path))

        // 실시간 송출은 가짜 ffmpeg로 켜고, 영상 서버로 VOD만 받아 본다.
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.videoPort
        for segment in ["d1-1400", "d3-0900", "d5-2200"] {
            let base = "/vod/nvr-1/ch1/\(segment)"
            let master = try body(RawHTTP.get("\(base)/master.m3u8", port: port))
            #expect(master.contains("RESOLUTION=1920x1080"))
            #expect(master.contains("RESOLUTION=854x480"))
            #expect(master.contains("1080/index.m3u8") && master.contains("480/index.m3u8"))
            // H.265는 hvc1 태그여야 AVPlayer가 재생한다.
            #expect(master.contains(#"CODECS="hvc1."#), "\(master)")

            for variant in ["1080", "480"] {
                let playlist = try body(RawHTTP.get("\(base)/\(variant)/index.m3u8", port: port))
                #expect(playlist.contains("#EXT-X-PLAYLIST-TYPE:VOD"))
                #expect(playlist.contains("#EXT-X-ENDLIST"))
                let durations = playlist.split(separator: "\n")
                    .filter { $0.hasPrefix("#EXTINF:") }
                    .compactMap { Double($0.dropFirst("#EXTINF:".count).split(separator: ",")[0]) }
                #expect(durations.allSatisfy { (1.9...2.1).contains($0) }, "조각 길이: \(durations)")
                #expect(abs(durations.reduce(0, +) - 6) < 0.2, "조각 길이: \(durations)")

                // 초기 조각 이름은 ffmpeg가 정한다(변형마다 번호가 붙는다). 목록의 EXT-X-MAP에서 읽는다.
                let mapLine = try #require(playlist.split(separator: "\n").first { $0.hasPrefix("#EXT-X-MAP:URI=") })
                let initName = mapLine.dropFirst(#"#EXT-X-MAP:URI=""#.count).prefix { $0 != "\"" }
                let initSegment = try RawHTTP.get("\(base)/\(variant)/\(initName)", port: port)
                #expect(initSegment.status == 200)
                #expect(initSegment.header("Content-Type") == "video/mp4")
                #expect(initSegment.body.range(of: Data("moov".utf8)) != nil)
                #expect(initSegment.body.range(of: Data("hvc1".utf8)) != nil)

                let lastSegment = try #require(playlist.split(separator: "\n").last { $0.hasSuffix(".m4s") })
                let segmentResponse = try RawHTTP.get("\(base)/\(variant)/\(lastSegment)", port: port)
                #expect(segmentResponse.status == 200)
                #expect(segmentResponse.header("Content-Type") == "video/mp4")
                #expect(segmentResponse.body.range(of: Data("moof".utf8)) != nil)
            }
        }
    }

    private func body(_ response: RawResponse) throws -> String {
        try #require(response.status == 200)
        return String(decoding: response.body, as: UTF8.self)
    }
}
