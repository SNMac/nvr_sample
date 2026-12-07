import Foundation
import NVRKit
import Synchronization
import Testing

@Suite("Wi‑Fi 주소 바뀜")
struct AddressChangeTests {
    @Test("주소가 사라지면 영상 서버를 닫고 관리자 페이지와 알림으로 알린다. 주소가 생기면 다시 연다")
    func reopensVideoServer() async throws {
        let env = try TestEnvironment()
        try env.writeHLSFile("live/nvr-1/ch1/master.m3u8", "#EXTM3U\n")
        let events = Mutex<[String?]>([])
        var configuration = env.configuration()
        configuration.onVideoAddressChange = { address in events.withLock { $0.append(address) } }
        let server = try await NVRServer.start(configuration)
        defer { server.stop() }
        let videoPort = server.videoPort
        let adminPort = server.adminPort
        let command = "fvm flutter run --dart-define=NVR_HOST=127.0.0.1:\(videoPort)"
        #expect(try RawHTTP.get("/live/nvr-1/ch1/master.m3u8", port: videoPort).status == 200)

        env.address.set(nil)

        #expect(try await eventually { events.withLock { $0 } == [nil] })
        #expect(try await eventually { (try? RawHTTP.connect(port: videoPort)).map { close($0) } == nil })
        let lostPage = try Admin.page(port: adminPort)
        #expect(lostPage.contains("IPv4 주소가 없습니다"))
        #expect(!lostPage.contains(command))

        env.address.set("127.0.0.1")

        #expect(try await eventually { events.withLock { $0 } == [nil, "127.0.0.1:\(videoPort)"] })
        #expect(try await eventually {
            try RawHTTP.get("/live/nvr-1/ch1/master.m3u8", port: videoPort).status == 200
        })
        #expect(try Admin.page(port: adminPort).contains(command))
    }

    @Test("주소가 그대로면 알리지 않는다")
    func noEventWhenUnchanged() async throws {
        let env = try TestEnvironment()
        let events = Mutex(0)
        var configuration = env.configuration()
        configuration.onVideoAddressChange = { _ in events.withLock { $0 += 1 } }
        let server = try await NVRServer.start(configuration)
        defer { server.stop() }

        try await Task.sleep(for: .milliseconds(400))

        #expect(events.withLock { $0 } == 0)
    }

    @Test("켤 때 주소가 없으면 어느 인터페이스인지 알려 주고 멈춘다")
    func noAddressAtStart() async throws {
        let env = try TestEnvironment()
        env.address.set(nil)

        let error = await #expect(throws: NVRStartError.self) { try await NVRServer.start(env.configuration()) }

        #expect(error == .noIPv4Address(interface: "test0"))
        #expect(try await env.ffmpegLaunches(expected: 1, timeout: 0.3).isEmpty)
    }
}
