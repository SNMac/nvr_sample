import Foundation
import NVRKit
import Testing

@Suite("영상 서버")
struct VideoServerTests {
    @Test("실시간 목록은 HLS Content-Type과 캐시 금지 헤더로 내준다")
    func livePlaylist() async throws {
        let env = try TestEnvironment()
        try env.writeHLSFile("live/nvr-1/ch1/master.m3u8", "#EXTM3U\n")
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        let response = try RawHTTP.get("/live/nvr-1/ch1/master.m3u8", port: server.videoPort)

        #expect(response.status == 200)
        #expect(response.header("Content-Type") == "application/vnd.apple.mpegurl")
        #expect(response.header("Cache-Control") == "no-cache")
        #expect(String(decoding: response.body, as: UTF8.self) == "#EXTM3U\n")
    }

    @Test("fMP4 조각과 초기 조각은 video/mp4로 내준다", arguments: ["1080/seg_7.m4s", "1080/init_0.mp4"])
    func segments(path: String) async throws {
        let env = try TestEnvironment()
        try env.writeHLSFile("live/nvr-1/ch1/\(path)", "segment")
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        let response = try RawHTTP.get("/live/nvr-1/ch1/\(path)", port: server.videoPort)

        #expect(response.status == 200)
        #expect(response.header("Content-Type") == "video/mp4")
        #expect(response.body == Data("segment".utf8))
    }

    @Test("없는 경로와 폴더는 404다", arguments: ["/live/nvr-1/ch9/master.m3u8", "/live/nvr-1/ch1/", "/"])
    func notFound(path: String) async throws {
        let env = try TestEnvironment()
        try env.writeHLSFile("live/nvr-1/ch1/master.m3u8")
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        #expect(try RawHTTP.get(path, port: server.videoPort).status == 404)
    }

    @Test("HLS 폴더 밖의 파일은 내주지 않는다", arguments: [
        "/../secret.txt",
        "/live/../../secret.txt",
        "/%2e%2e/secret.txt",
        "/%2E%2E%2Fsecret.txt",
        "/live/%2e%2e/%2e%2e/secret.txt",
        "/link/secret.txt",
        "/linked-secret.txt",
    ])
    func outsideRoot(path: String) async throws {
        let env = try TestEnvironment()
        try Data("SECRET".utf8).write(to: env.root.appendingPathComponent("secret.txt"))
        let fm = FileManager.default
        // 폴더 밖을 가리키는 심볼릭 링크(폴더 하나, 파일 하나).
        try fm.createSymbolicLink(at: env.hlsRoot.appendingPathComponent("link"), withDestinationURL: env.root)
        try fm.createSymbolicLink(
            at: env.hlsRoot.appendingPathComponent("linked-secret.txt"),
            withDestinationURL: env.root.appendingPathComponent("secret.txt"))
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        let response = try RawHTTP.get(path, port: server.videoPort)

        #expect([403, 404].contains(response.status))
        #expect(!String(decoding: response.body, as: UTF8.self).contains("SECRET"))
    }

    @Test("GET이 아닌 요청은 거절하고 파일을 바꾸지 않는다", arguments: ["POST", "PUT", "DELETE", "HEAD", "PATCH"])
    func nonGet(method: String) async throws {
        let env = try TestEnvironment()
        let file = try env.writeHLSFile("live/nvr-1/ch1/master.m3u8", "#EXTM3U\n")
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        let response = try RawHTTP.send(
            "\(method) /live/nvr-1/ch1/master.m3u8 HTTP/1.1\r\nHost: test\r\nContent-Length: 4\r\n\r\nevil",
            port: server.videoPort)

        #expect(response.status == 405)
        #expect(response.header("Allow") == "GET")
        #expect(try String(contentsOf: file, encoding: .utf8) == "#EXTM3U\n")
    }

    @Test("붙잡힌 연결이 있어도 동시에 온 요청에 모두 응답한다")
    func concurrentRequests() async throws {
        let env = try TestEnvironment()
        for i in 0..<20 { try env.writeHLSFile("live/nvr-1/ch1/1080/seg_\(i).m4s", "segment \(i)") }
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.videoPort
        // 요청을 보내지 않고 연결만 잡고 있는 클라이언트.
        let idle = try RawHTTP.connect(port: port)
        defer { close(idle) }

        let started = Date()
        let bodies = try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for i in 0..<20 {
                group.addTask {
                    try await Task.detached {
                        let response = try RawHTTP.get("/live/nvr-1/ch1/1080/seg_\(i).m4s", port: port)
                        return (i, String(decoding: response.body, as: UTF8.self))
                    }.value
                }
            }
            return try await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }

        #expect(bodies.count == 20)
        #expect((0..<20).allSatisfy { bodies[$0] == "segment \($0)" })
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test("절대 경로로 폴더 밖 파일을 가리켜도 내주지 않는다")
    func absolutePath() async throws {
        let env = try TestEnvironment()
        let secret = env.root.appendingPathComponent("secret.txt")
        try Data("SECRET".utf8).write(to: secret)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        for target in [secret.path, "/" + secret.path, "/%2F" + secret.path.dropFirst(), "file://" + secret.path] {
            let response = try RawHTTP.get(target, port: server.videoPort)
            #expect([400, 403, 404].contains(response.status), "\(target)")
            #expect(!String(decoding: response.body, as: UTF8.self).contains("SECRET"), "\(target)")
        }
    }

    @Test("정지 이미지는 image/jpeg로, 파일 수정 시각의 Last-Modified와 캐시 금지 헤더를 붙여 내준다")
    func stillImage() async throws {
        let env = try TestEnvironment()
        let file = try env.writeHLSFile("live/nvr-1/ch1/still.jpg", "jpeg bytes")
        // 2026-11-18 11:06:40.7 UTC. Last-Modified는 초 단위라 소수점 아래는 버린다.
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_795_000_000.7)], ofItemAtPath: file.path)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        let response = try RawHTTP.get("/live/nvr-1/ch1/still.jpg", port: server.videoPort)

        #expect(response.status == 200)
        #expect(response.header("Content-Type") == "image/jpeg")
        #expect(response.header("Last-Modified") == "Wed, 18 Nov 2026 11:06:40 GMT")
        #expect(response.header("Cache-Control") == "no-cache")
        #expect(response.body == Data("jpeg bytes".utf8))
    }

    @Test("송출을 멈춘 채널도 정지 이미지는 멈추기 전 마지막 시각 그대로 내준다")
    func stillAfterStop() async throws {
        let env = try TestEnvironment()
        try env.writeChannels([
            TestChannel(deviceId: "nvr-1", no: 1, name: "정문"),
            TestChannel(deviceId: "nvr-1", no: 2, name: "주차장"),
        ])
        try env.writeHLSFile("live/nvr-1/ch2/master.m3u8", "#EXTM3U\n")
        let still = try env.writeHLSFile("live/nvr-1/ch2/still.jpg", "last scene")
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_795_000_000)], ofItemAtPath: still.path)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        _ = try await env.ffmpegLaunches(expected: 2)
        #expect(try RawHTTP.get("/live/nvr-1/ch2/master.m3u8", port: server.videoPort).status == 200)

        #expect(try Admin.post("/live/nvr-1/ch2/stop", port: server.adminPort).status == 303)

        #expect(try RawHTTP.get("/live/nvr-1/ch2/master.m3u8", port: server.videoPort).status == 404)
        let response = try RawHTTP.get("/live/nvr-1/ch2/still.jpg", port: server.videoPort)
        #expect(response.status == 200)
        #expect(response.header("Content-Type") == "image/jpeg")
        #expect(response.header("Last-Modified") == "Wed, 18 Nov 2026 11:06:40 GMT")
        #expect(response.body == Data("last scene".utf8))
    }
}
