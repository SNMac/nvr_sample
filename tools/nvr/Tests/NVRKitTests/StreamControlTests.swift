import Foundation
import NVRKit
import Testing

@Suite("송출 제어와 관리자 페이지")
struct StreamControlTests {
    private static let channels = [
        TestChannel(deviceId: "nvr-1", no: 1, name: "정문"),
        TestChannel(deviceId: "nvr-1", no: 2, name: "주차장"),
        TestChannel(deviceId: "nvr-2", no: 1, name: "출입문"),
        TestChannel(deviceId: "nvr-2", no: 4, name: "사무실", online: false),
    ]

    @Test("켜면 devices.json의 켜진 채널마다 가짜 ffmpeg가 뜨고, 꺼진 채널은 송출하지 않는다")
    func launchesOnlineChannels() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        let launches = try await env.ffmpegLaunches(expected: 3)
        try await Task.sleep(for: .milliseconds(300))

        #expect(try await env.ffmpegLaunches(expected: 4, timeout: 0).count == 3)
        for path in ["nvr-1/ch1", "nvr-1/ch2", "nvr-2/ch1"] {
            #expect(launches.pids(writing: path).count == 1, "\(path)")
        }
        #expect(launches.pids(writing: "nvr-2/ch4").isEmpty)
        #expect(server.livePlaylistPaths == [
            "/live/nvr-1/ch1/master.m3u8", "/live/nvr-1/ch2/master.m3u8", "/live/nvr-2/ch1/master.m3u8",
        ])
    }

    @Test("켜진 채널의 짝이 채널 짝 파일에 없으면 어느 채널인지 알려 주고 멈춘다")
    func missingPair() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        try env.writeManifest(file: "nvr-1-ch1.mp4")  // nvr-1 CH1만 남긴다

        let error = await #expect(throws: NVRStartError.self) { try await NVRServer.start(env.configuration()) }

        #expect(error == .pairMissing(channel: "nvr-1 CH2", manifest: env.manifest.path))
    }

    @Test("devices.json을 읽을 수 없으면 알려 주고 멈춘다")
    func badDevices() async throws {
        let env = try TestEnvironment()
        try FileManager.default.removeItem(at: env.devices)

        let error = await #expect(throws: NVRStartError.self) { try await NVRServer.start(env.configuration()) }

        #expect(error?.description.contains(env.devices.path) == true)
    }

    @Test("관리자 페이지에 켜진 채널마다 이름과 상태, 정지 버튼이 있고 앱 실행 명령이 보인다")
    func adminPage() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        _ = try await env.ffmpegLaunches(expected: 3)

        let page = try Admin.page(port: server.adminPort)

        let row = try #require(Admin.row(page, "nvr-1/ch2"))
        #expect(row.contains("본사 1층 NVR · CH2 주차장"))
        #expect(row.contains("송출 중"))
        #expect(row.contains(#"action="/live/nvr-1/ch2/stop""#))
        #expect(Admin.row(page, "nvr-2/ch1")?.contains("물류센터 NVR · CH1 출입문") == true)
        #expect(Admin.row(page, "nvr-2/ch4") == nil)
        #expect(page.contains("fvm flutter run --dart-define=NVR_HOST=127.0.0.1:\(server.videoPort)"))
    }

    @Test("관리자 페이지로 한 채널을 멈추면 그 ffmpeg만 끝나고, 다시 켜면 새로 뜬다")
    func stopAndRestartChannel() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort
        let launches = try await env.ffmpegLaunches(expected: 3)
        let target = try #require(launches.pids(writing: "nvr-1/ch2").first)

        let stopped = try Admin.post("/live/nvr-1/ch2/stop", port: port)

        #expect(stopped.status == 303)
        #expect(stopped.header("Location") == "/")
        #expect(!processIsAlive(target))
        #expect(launches.keys.filter { $0 != target }.allSatisfy(processIsAlive))
        let row = try #require(Admin.row(try Admin.page(port: port), "nvr-1/ch2"))
        #expect(row.contains("멈춤"))
        #expect(row.contains(#"action="/live/nvr-1/ch2/start""#))
        // 관리자 페이지로 멈춘 채널은 스스로 다시 뜨지 않는다.
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await env.ffmpegLaunches(expected: 4, timeout: 0).count == 3)

        #expect(try Admin.post("/live/nvr-1/ch2/start", port: port).status == 303)

        let after = try await env.ffmpegLaunches(expected: 4)
        let restarted = try #require(after.pids(writing: "nvr-1/ch2").first { $0 != target })
        #expect(processIsAlive(restarted))
        #expect(Admin.row(try Admin.page(port: port), "nvr-1/ch2")?.contains("송출 중") == true)
    }

    @Test("한 채널의 ffmpeg가 늦게 끝나도 그동안 다른 채널의 실시간 목록은 바로 내준다")
    func slowStopDoesNotBlockOtherChannels() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        try env.useSlowStoppingFFmpeg(seconds: 1.5)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        _ = try await env.ffmpegLaunches(expected: 3)
        try env.writeHLSFile("live/nvr-1/ch1/master.m3u8", "#EXTM3U\n")
        let adminPort = server.adminPort
        let stopping = Task.detached { try Admin.post("/live/nvr-1/ch2/stop", port: adminPort) }
        try await Task.sleep(for: .milliseconds(200))

        let started = Date()
        let response = try RawHTTP.get("/live/nvr-1/ch1/master.m3u8", port: server.videoPort)

        #expect(response.status == 200)
        #expect(Date().timeIntervalSince(started) < 0.5)
        #expect(try await stopping.value.status == 303)
    }

    @Test("멈추는 중에 다시 시작해도 이전 ffmpeg가 끝난 뒤에 새로 띄워, 한 채널에 ffmpeg가 둘이 되지 않는다")
    func startDuringStop() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        try env.useSlowStoppingFFmpeg(seconds: 1)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let adminPort = server.adminPort
        let old = try #require(try await env.ffmpegLaunches(expected: 3).pids(writing: "nvr-1/ch2").first)
        let stopping = Task.detached { try Admin.post("/live/nvr-1/ch2/stop", port: adminPort) }
        try await Task.sleep(for: .milliseconds(200))

        #expect(try Admin.post("/live/nvr-1/ch2/start", port: adminPort).status == 303)

        // 다시 시작은 이전 ffmpeg가 끝날 때까지 기다린다.
        #expect(!processIsAlive(old))
        _ = try await stopping.value
        let pids = try await env.ffmpegLaunches(expected: 4).pids(writing: "nvr-1/ch2")
        #expect(pids.filter(processIsAlive).count == 1)
        #expect(Admin.row(try Admin.page(port: adminPort), "nvr-1/ch2")?.contains("송출 중") == true)
    }

    @Test("멈춘 채널의 실시간 목록은 내주지 않는다. 앱이 '영상을 받을 수 없음'으로 구분하도록")
    func stoppedChannelPlaylist() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        _ = try await env.ffmpegLaunches(expected: 3)
        for path in ["nvr-1/ch1", "nvr-1/ch2"] {
            try env.writeHLSFile("live/\(path)/master.m3u8", "#EXTM3U\n")
            try env.writeHLSFile("live/\(path)/1080/index.m3u8", "#EXTM3U\n")
        }

        _ = try Admin.post("/live/nvr-1/ch2/stop", port: server.adminPort)

        #expect(try RawHTTP.get("/live/nvr-1/ch2/master.m3u8", port: server.videoPort).status == 404)
        #expect(try RawHTTP.get("/live/nvr-1/ch2/1080/index.m3u8", port: server.videoPort).status == 404)
        #expect(try RawHTTP.get("/live/nvr-1/ch1/master.m3u8", port: server.videoPort).status == 200)

        _ = try Admin.post("/live/nvr-1/ch2/start", port: server.adminPort)

        #expect(try RawHTTP.get("/live/nvr-1/ch2/master.m3u8", port: server.videoPort).status == 200)
    }

    @Test("ffmpeg가 스스로 끝나면 그 채널을 잠시 뒤 다시 띄운다")
    func restartsAfterCrash() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let launches = try await env.ffmpegLaunches(expected: 3)
        let target = try #require(launches.pids(writing: "nvr-1/ch1").first)

        kill(target, SIGKILL)

        let after = try await env.ffmpegLaunches(expected: 4)
        let restarted = try #require(after.pids(writing: "nvr-1/ch1").first { $0 != target })
        #expect(processIsAlive(restarted))
        #expect(Admin.row(try Admin.page(port: server.adminPort), "nvr-1/ch1")?.contains("송출 중") == true)
    }

    @Test("다시 띄워도 곧바로 끝나기를 되풀이하면 멈춤으로 두고 관리자 페이지에 보인다")
    func givesUpOnCrashLoop() async throws {
        let env = try TestEnvironment()
        try env.writeChannels([TestChannel(deviceId: "nvr-1", no: 1, name: "정문")])
        try env.useExitingFFmpeg()
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort

        let gaveUp = try await eventually {
            Admin.row(try Admin.page(port: port), "nvr-1/ch1")?.contains("되풀이") == true
        }

        #expect(gaveUp)
        let row = try #require(Admin.row(try Admin.page(port: port), "nvr-1/ch1"))
        #expect(row.contains("멈춤"))
        #expect(row.contains(#"action="/live/nvr-1/ch1/start""#))
        let count = try await env.ffmpegLaunches(expected: 3).count
        #expect(count == 3)
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await env.ffmpegLaunches(expected: 4, timeout: 0).count == count)
    }

    @Test("끄면 다시 띄우기를 기다리던 채널까지 모든 ffmpeg가 끝나고 더 뜨지 않는다")
    func stopEndsEverything() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        let launches = try await env.ffmpegLaunches(expected: 3)
        // 한 채널은 다시 띄우기를 기다리는 중이다.
        kill(try #require(launches.pids(writing: "nvr-1/ch1").first), SIGKILL)
        try await Task.sleep(for: .milliseconds(20))

        server.stop()

        try await Task.sleep(for: .milliseconds(400))
        let all = try await env.ffmpegLaunches(expected: 0)
        #expect(all.keys.allSatisfy { !processIsAlive($0) })
    }

    @Test("관리자 페이지는 다른 사이트에서 보낸 요청과 모르는 Host를 거절한다")
    func rejectsCrossSiteRequests() async throws {
        let env = try TestEnvironment()
        try env.writeChannels(Self.channels)
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort
        let launches = try await env.ffmpegLaunches(expected: 3)

        let crossSite = try Admin.post("/live/nvr-1/ch1/stop", port: port, origin: "http://evil.example")
        let rebinding = try RawHTTP.send("GET / HTTP/1.1\r\nHost: evil.example:\(port)\r\n\r\n", port: port)

        #expect(crossSite.status == 403)
        #expect(rebinding.status == 403)
        #expect(launches.keys.allSatisfy(processIsAlive))
        let sameSite = try Admin.post("/live/nvr-1/ch1/stop", port: port, origin: "http://127.0.0.1:\(port)")
        #expect(sameSite.status == 303)
    }

    @Test("관리자 페이지는 127.0.0.1에만 열린다. 이 Mac의 다른 IPv4 주소로는 연결되지 않는다")
    func adminOnLoopbackOnly() async throws {
        let env = try TestEnvironment()
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort

        #expect(try RawHTTP.send("GET / HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n", port: port).status == 200)
        for address in localIPv4Addresses() where address != "127.0.0.1" {
            #expect(throws: POSIXError.self, "\(address)") { close(try RawHTTP.connect(port: port, host: address)) }
        }
    }
}

/// 이 Mac의 IPv4 주소 전부.
private func localIPv4Addresses() -> [String] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return [] }
    defer { freeifaddrs(list) }
    return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { entry in
        guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
                          NI_NUMERICHOST) == 0 else { return nil }
        return String(decoding: host.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
    }
}
