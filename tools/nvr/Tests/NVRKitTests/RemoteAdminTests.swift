import Foundation
import Network
import NVRKit
import Synchronization
import Testing

@Suite("관리자 페이지 원격 모드")
struct RemoteAdminTests {
    @Test("허용 서브넷에 127.0.0.1이 없으면 이 Mac에서 온 관리자 페이지 요청도 거절한다", .enabled(if: realAddress != nil))
    func rejectsOutsideAllowedSubnets() async throws {
        let real = try #require(Self.realAddress)
        let env = try TestEnvironment()
        var configuration = env.configuration()
        configuration.remoteAdmin = RemoteAdminMode(host: { real }, allowedSubnets: { [IPv4Subnet("10.0.0.0/8")!] })
        let server = try await NVRServer.start(configuration)
        defer { server.stop() }
        let port = server.adminPort
        let ffmpeg = try #require(try await env.ffmpegLaunches(expected: 1).keys.first)

        let page = try get(port: port)
        let stop = try RawHTTP.send(
            "POST /live/nvr-1/ch1/stop HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Length: 0\r\n\r\n", port: port)

        #expect(page.status == 403)
        #expect(String(decoding: page.body, as: UTF8.self) == "허용하지 않는 곳에서 온 요청입니다\n")
        #expect(stop.status == 403)
        #expect(processIsAlive(ffmpeg))
    }

    @Test("기본 설정(허용 서브넷 127.0.0.1)이면 이 Mac에서 온 요청을 받는다")
    func allowsLoopbackByDefault() async throws {
        let env = try TestEnvironment()
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        #expect(try get(port: server.adminPort).status == 200)
    }

    @Test("인터페이스로 켠 원격 모드는 그 주소의 같은 포트에도 열고, 127.0.0.1과 그 인터페이스 서브넷에서 온 요청만 받는다",
          .enabled(if: !localRealIPv4Interfaces().isEmpty))
    func interfaceMode() async throws {
        let interfaces = localRealIPv4Interfaces()
        let wifi = try #require(interfaces.first)
        let env = try TestEnvironment()
        var configuration = env.configuration()
        configuration.remoteAdmin = .interface(wifi.name)
        let server = try await NVRServer.start(configuration)
        defer { server.stop() }
        let port = server.adminPort

        #expect(server.remoteAdminHost == wifi.address)
        // 이 Mac에서 실주소로 연결하면 원격 주소도 그 실주소다. 127.0.0.1이 아니라 인터페이스 서브넷으로 들어온다.
        #expect(try get(port: port, address: wifi.address).status == 200)
        #expect(try get(port: port).status == 200)
        // 다른 인터페이스의 주소에서 보내면 그 주소가 이 인터페이스의 서브넷(ifconfig의 넷마스크)에 들 때만 받는다.
        for other in interfaces.dropFirst() {
            let response = try get(port: port, address: wifi.address, from: other.address)
            #expect(response.status == (wifi.contains(other.address) ? 200 : 403), "\(other.name) \(other.address)")
        }
    }

    @Test("원격 모드 인터페이스에 IPv4 주소가 없으면 어느 인터페이스인지 알려 주고 멈춘다")
    func interfaceWithoutAddress() async throws {
        let env = try TestEnvironment()
        var configuration = env.configuration()
        configuration.remoteAdmin = .interface("nvr-test0")

        let error = await #expect(throws: NVRStartError.self) { try await NVRServer.start(configuration) }

        #expect(error == .noIPv4Address(interface: "nvr-test0"))
        #expect(try await env.ffmpegLaunches(expected: 1, timeout: 0.3).isEmpty)
    }

    /// HTTP로 닿을 수 없는 것만 직접 본다: 넷마스크는 `sa_len`이 짧게 오므로(/8이면 5바이트, /19·/24면 7바이트)
    /// 그 뒤 바이트를 읽으면 서브넷이 틀어진다. 그러나 이 Mac에서는 한 인터페이스의 서브넷 안 다른 주소에서 연결할 수
    /// 없고(lo0에는 127.0.0.1뿐이고 실주소도 인터페이스마다 하나다), lo0에는 127.0.0.1의 관리자 페이지가 같은 포트를
    /// 이미 쓰고 있어 원격 관리자 페이지를 열 수 없다. 그래서 인터페이스로 만든 원격 모드의 허용 서브넷을 `ifconfig`의
    /// 넷마스크와 맞춰 본다.
    @Test("인터페이스로 만든 원격 모드의 허용 서브넷은 127.0.0.1과 인터페이스의 주소·넷마스크다(짧은 넷마스크 포함)")
    func interfaceSubnets() throws {
        #expect(RemoteAdminMode.interface("lo0").allowedSubnets() == [.loopback, IPv4Subnet("127.0.0.0/8")!])
        for real in localRealIPv4Interfaces() {
            let subnet = try #require(IPv4Subnet("\(real.address)/\(real.prefixLength)"))
            #expect(RemoteAdminMode.interface(real.name).allowedSubnets() == [.loopback, subnet], "\(real.name)")
        }
        #expect(RemoteAdminMode.interface("nvr-test0").allowedSubnets() == [.loopback])
    }

    /// 이 Mac의 실주소(Wi‑Fi나 유선) 하나. 원격 관리자 페이지를 여기에 빈 포트로 잠깐 연다. 없으면 그 테스트는 건너뛴다.
    private static let realAddress = localRealIPv4Addresses().first

    @Test("원격 모드면 Wi‑Fi 주소의 같은 포트에도 열고, 그 주소를 Host로 쓴 요청과 그 페이지에서 보낸 POST를 받는다",
          .enabled(if: realAddress != nil))
    func opensOnWiFiAddress() async throws {
        let real = try #require(Self.realAddress)
        let env = try TestEnvironment()
        var configuration = env.configuration()
        configuration.remoteAdmin = RemoteAdminMode(
            host: { real }, allowedSubnets: { [.loopback, IPv4Subnet("\(real)/32")!] })
        let server = try await NVRServer.start(configuration)
        defer { server.stop() }
        let port = server.adminPort
        let ffmpeg = try #require(try await env.ffmpegLaunches(expected: 1).keys.first)

        #expect(server.remoteAdminHost == real)
        #expect(try get(port: port, address: real).status == 200)
        #expect(try get(port: port).status == 200)
        #expect(try get(port: port, address: real, host: "evil.example").status == 403)
        #expect(try post("/live/nvr-1/ch1/stop", port: port, address: real, origin: "http://evil.example").status == 403)
        #expect(processIsAlive(ffmpeg))
        let stop = try post("/live/nvr-1/ch1/stop", port: port, address: real, origin: "http://\(real):\(port)")
        #expect(stop.status == 303)
        #expect(!processIsAlive(ffmpeg))
    }

    @Test("원격 모드에서도 허용 서브넷 밖에서 온 요청은 거절한다. 127.0.0.1은 그대로 받는다",
          .enabled(if: realAddress != nil))
    func remoteRejectsOutsideSubnet() async throws {
        let real = try #require(Self.realAddress)
        let env = try TestEnvironment()
        var configuration = env.configuration()
        configuration.remoteAdmin = RemoteAdminMode(host: { real }, allowedSubnets: { [.loopback] })
        let server = try await NVRServer.start(configuration)
        defer { server.stop() }
        let port = server.adminPort

        // 이 Mac에서 자기 실주소로 연결하면 원격 주소도 그 실주소다. 허용 서브넷은 127.0.0.1뿐이다.
        let outside = try get(port: port, address: real)

        #expect(outside.status == 403)
        #expect(String(decoding: outside.body, as: UTF8.self) == "허용하지 않는 곳에서 온 요청입니다\n")
        #expect(try get(port: port).status == 200)
    }

    @Test("원격 모드가 아니면 실주소에 열지 않고, 실주소를 Host로 쓴 요청도 받지 않는다",
          .enabled(if: realAddress != nil))
    func localOnlyByDefault() async throws {
        let real = try #require(Self.realAddress)
        let env = try TestEnvironment()
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }
        let port = server.adminPort

        #expect(server.remoteAdminHost == nil)
        #expect(throws: POSIXError.self) { close(try RawHTTP.connect(port: port, host: real)) }
        #expect(try get(port: port, host: real).status == 403)
    }

    @Test("원격 모드에서 주소가 사라지면 원격 쪽만 닫고 알린다. 127.0.0.1은 그대로이고, 주소가 생기면 같은 포트로 다시 연다",
          .enabled(if: realAddress != nil))
    func closesRemoteWhenAddressLost() async throws {
        let real = try #require(Self.realAddress)
        let env = try TestEnvironment()
        let remote = AddressBox(real)
        let events = Mutex<[String?]>([])
        var configuration = env.configuration()
        configuration.remoteAdmin = RemoteAdminMode(
            host: { try remote.get() },
            allowedSubnets: { [.loopback, IPv4Subnet("\(real)/32")!] },
            onAddressChange: { address in events.withLock { $0.append(address) } })
        let server = try await NVRServer.start(configuration)
        defer { server.stop() }
        let port = server.adminPort

        remote.set(nil)

        #expect(try await eventually { events.withLock { $0 } == [nil] })
        #expect(try await eventually { (try? RawHTTP.connect(port: port, host: real)).map { close($0) } == nil })
        #expect(server.remoteAdminHost == nil)
        #expect(try get(port: port).status == 200)
        #expect(try get(port: port, host: real).status == 403)

        remote.set(real)

        #expect(try await eventually { events.withLock { $0 } == [nil, "\(real):\(port)"] })
        #expect(try await eventually { try get(port: port, address: real).status == 200 })
        #expect(server.remoteAdminHost == real)
    }

    @Test("원격 모드에서 주소가 바뀌면 새 주소의 같은 포트로 다시 열고, Host 허용 목록과 허용 서브넷도 새 주소를 따른다",
          .enabled(if: localRealIPv4Addresses().count >= 2))
    func followsAddressChange() async throws {
        let addresses = localRealIPv4Addresses()
        let (first, second) = (addresses[0], addresses[1])
        let env = try TestEnvironment()
        let remote = AddressBox(first)
        let events = Mutex<[String?]>([])
        var configuration = env.configuration()
        configuration.remoteAdmin = RemoteAdminMode(
            host: { try remote.get() },
            // 실행에서처럼 허용 서브넷을 요청마다 지금 주소에서 읽는다(여기서는 그 주소 하나).
            allowedSubnets: {
                [.loopback] + [(try? remote.get()).flatMap { IPv4Subnet("\($0)/32") }].compactMap { $0 }
            },
            onAddressChange: { address in events.withLock { $0.append(address) } })
        let server = try await NVRServer.start(configuration)
        defer { server.stop() }
        let port = server.adminPort
        #expect(try get(port: port, address: first).status == 200)

        remote.set(second)

        #expect(try await eventually { events.withLock { $0 } == ["\(second):\(port)"] })
        #expect(try await eventually { try get(port: port, address: second).status == 200 })
        #expect(throws: POSIXError.self) { close(try RawHTTP.connect(port: port, host: first)) }
        #expect(try get(port: port, address: second, host: first).status == 403)
        #expect(try get(port: port).status == 200)
        #expect(server.remoteAdminHost == second)
    }
}

/// 브라우저처럼 `Host`에 주소와 포트를 넣은 `GET /`. `address`로 연결한다. `source`를 주면 이 Mac의 그 주소에서 보낸다.
private func get(
    port: UInt16, address: String = "127.0.0.1", host: String? = nil, from source: String? = nil
) throws -> RawResponse {
    try RawHTTP.send(
        "GET / HTTP/1.1\r\nHost: \(host ?? address):\(port)\r\n\r\n", port: port, host: address, from: source)
}

/// 브라우저가 `address`의 관리자 페이지에서 보낸 폼처럼 `Host`를 그 주소로 둔 POST.
private func post(_ path: String, port: UInt16, address: String, origin: String) throws -> RawResponse {
    try RawHTTP.send(
        "POST \(path) HTTP/1.1\r\nHost: \(address):\(port)\r\nOrigin: \(origin)\r\nContent-Length: 0\r\n\r\n",
        port: port, host: address)
}
