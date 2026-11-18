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
        // 두 번째 시작은 ffmpeg를 띄우지 않는다.
        #expect(try await env.ffmpegLaunches(expected: 2, timeout: 0.3).count == 1)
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
        configuration.videoHost = "0.0.0.0"

        let error = await #expect(throws: NVRStartError.self) { try await NVRServer.start(configuration) }

        #expect(error == .invalidHost("0.0.0.0"))
    }
}
