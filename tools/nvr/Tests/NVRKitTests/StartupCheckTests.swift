import Foundation
import NVRKit
import Testing

@Suite("시작 검사")
struct StartupCheckTests {
    @Test("원본 파일이 없으면 어느 채널의 어떤 파일인지 알려 주고 멈춘다")
    func missingSource() async throws {
        let env = try TestEnvironment()
        try env.writeManifest(file: "missing.mp4")

        let error = await #expect(throws: NVRStartError.self) {
            try await NVRServer.start(env.configuration())
        }

        let expectedPath = env.mediaDirectory.appendingPathComponent("missing.mp4").path
        #expect(error == .sourceMissing(channel: "nvr-1 CH1", path: expectedPath))
        #expect(error?.description.contains(expectedPath) == true)
        #expect(try await env.ffmpegLaunches(expected: 1, timeout: 0.3).isEmpty)
    }

    @Test("ffmpeg가 없으면 설치 방법을 알려 주고 멈춘다")
    func missingFFmpeg() async throws {
        let env = try TestEnvironment()
        let missing = env.root.appendingPathComponent("no-ffmpeg")

        let error = await #expect(throws: NVRStartError.self) {
            try await NVRServer.start(env.configuration(ffmpeg: missing))
        }

        #expect(error == .ffmpegNotFound(path: missing.path))
        #expect(error?.description.contains("brew install") == true)
    }

    @Test("ffmpeg에 시각 OSD용 drawtext 필터가 없으면 바꾸는 방법을 알려 주고 멈춘다")
    func missingDrawtext() async throws {
        let env = try TestEnvironment()
        try env.useFFmpeg(filters: ["scale"])

        let error = await #expect(throws: NVRStartError.self) { try await NVRServer.start(env.configuration()) }

        #expect(error == .drawtextMissing(path: env.fakeFFmpeg.path))
        #expect(error?.description.contains("ffmpeg-full") == true)
        #expect(try await env.ffmpegLaunches(expected: 1, timeout: 0.3).isEmpty)
    }

    @Test("ffmpeg에 송출 인코더 hevc_videotoolbox가 없으면 알려 주고 멈춘다")
    func missingEncoder() async throws {
        let env = try TestEnvironment()
        try env.useFFmpeg(encoders: ["libx264"])

        let error = await #expect(throws: NVRStartError.self) { try await NVRServer.start(env.configuration()) }

        #expect(error == .encoderMissing(path: env.fakeFFmpeg.path, encoder: "hevc_videotoolbox", purpose: "실시간 송출"))
        #expect(try await env.ffmpegLaunches(expected: 1, timeout: 0.3).isEmpty)
    }

    @Test("포트를 이미 쓰고 있으면 어느 포트인지 알려 주고 멈춘다")
    func portInUse() async throws {
        let env = try TestEnvironment()
        let first = try await NVRServer.start(env.configuration())
        defer { first.stop() }
        _ = try await env.ffmpegLaunches(expected: 1)

        let error = await #expect(throws: NVRStartError.self) {
            try await NVRServer.start(env.configuration(port: first.videoPort))
        }

        #expect(error == .portInUse(host: "127.0.0.1", port: first.videoPort))
        #expect(error?.description.contains("127.0.0.1:\(first.videoPort)") == true)
        // 두 번째 시작은 ffmpeg를 띄우지 않고, 켜져 있는 도구의 ffmpeg도 건드리지 않는다.
        let launches = try await env.ffmpegLaunches(expected: 2, timeout: 0.3)
        #expect(launches.count == 1)
        #expect(launches.keys.allSatisfy(processIsAlive))
    }

    @Test("켤 때 같은 출력 폴더에 쓰고 있는 ffmpeg가 남아 있으면 끝내고 새로 띄운다")
    func terminatesLeftoverFFmpeg() async throws {
        let env = try TestEnvironment()
        // 정리하지 못하고 끝난 지난 실행을 흉내 낸다: 멈추지 않은 도구의 ffmpeg가 같은 폴더에 쓰고 있다.
        // 진짜로 남은 ffmpeg에는 다시 띄울 도구가 없으므로, 흉내 낸 도구도 테스트 동안 다시 띄우지 않게 한다.
        var previousConfiguration = env.configuration()
        previousConfiguration.restartPolicy.delay = .seconds(60)
        let previous = try await NVRServer.start(previousConfiguration)
        defer { previous.stop() }
        let leftover = try #require(try await env.ffmpegLaunches(expected: 1).keys.first)

        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        #expect(!processIsAlive(leftover))
        let launches = try await env.ffmpegLaunches(expected: 2)
        #expect(launches.count == 2)
        #expect(launches.keys.filter(processIsAlive).count == 1)
    }

    @Test("채널 짝 파일이 없거나 모양이 틀리면 알려 주고 멈춘다")
    func badManifest() async throws {
        let env = try TestEnvironment()
        try FileManager.default.removeItem(at: env.manifest)
        await #expect(throws: NVRStartError.self) { try await NVRServer.start(env.configuration()) }

        try Data(#"{"channels": [{"deviceId": "nvr-1"}]}"#.utf8).write(to: env.manifest)
        await #expect(throws: NVRStartError.self) { try await NVRServer.start(env.configuration()) }
    }

    @Test("모든 주소(0.0.0.0)로는 열지 않는다")
    func refusesWildcardHost() async throws {
        let env = try TestEnvironment()
        var configuration = env.configuration()
        configuration.videoHost = { "0.0.0.0" }

        let error = await #expect(throws: NVRStartError.self) { try await NVRServer.start(configuration) }

        #expect(error == .invalidHost("0.0.0.0"))
    }

    @Test("켤 때 마지막 조각이 30분보다 오래된 채널 폴더는 비우고, 30분 안이면 남겨 이어 쓴다")
    func clearsStaleChannelFolders() async throws {
        let env = try TestEnvironment()
        try env.writeChannels([
            TestChannel(deviceId: "nvr-1", no: 1, name: "정문"),
            TestChannel(deviceId: "nvr-1", no: 2, name: "주차장"),
        ])
        let old = Date().addingTimeInterval(-31 * 60)
        let recent = Date().addingTimeInterval(-29 * 60)
        // nvr-1 CH1: 마지막 조각이 31분 전. nvr-1 CH2: 마지막 조각이 29분 전(그 앞 조각은 더 오래됨).
        // nvr-2 CH9: 송출하지 않는 채널의 오래된 폴더.
        let stale = [
            try env.writeHLSFile("live/nvr-1/ch1/1080/seg_5.m4s"),
            try env.writeHLSFile("live/nvr-1/ch1/480/seg_5.m4s"),
            try env.writeHLSFile("live/nvr-1/ch1/1080/index.m3u8"),
            try env.writeHLSFile("live/nvr-2/ch9/1080/seg_1.m4s"),
        ]
        let kept = [
            try env.writeHLSFile("live/nvr-1/ch2/1080/seg_4.m4s"),
            try env.writeHLSFile("live/nvr-1/ch2/480/seg_5.m4s"),
            try env.writeHLSFile("live/nvr-1/ch2/1080/index.m3u8"),
        ]
        for file in stale + kept[0...0] { try setModified(file, old) }
        try setModified(kept[1], recent)
        // 목록 파일은 조각보다 늦게 고쳐졌어도 기준이 아니다.
        try setModified(stale[2], recent)

        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        for file in stale { #expect(!FileManager.default.fileExists(atPath: file.path), "\(file.path)") }
        for file in kept { #expect(FileManager.default.fileExists(atPath: file.path), "\(file.path)") }
    }

    private func setModified(_ file: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }
}
