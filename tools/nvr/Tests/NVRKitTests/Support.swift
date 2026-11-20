import Foundation
import NVRKit
import Synchronization

/// 테스트 하나가 쓰는 임시 데이터 폴더와 가짜 ffmpeg.
struct TestEnvironment {
    let root: URL
    let hlsRoot: URL
    let mediaDirectory: URL
    let manifest: URL
    let devices: URL
    let fakeFFmpeg: URL
    /// 가짜 ffmpeg가 받은 인자를 `<pid>.args`로 남기는 폴더.
    let argsLog: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nvr-test-\(UUID().uuidString)")
        hlsRoot = root.appendingPathComponent("hls")
        mediaDirectory = root.appendingPathComponent("media")
        manifest = root.appendingPathComponent("media.json")
        devices = root.appendingPathComponent("devices.json")
        fakeFFmpeg = root.appendingPathComponent("fake-ffmpeg")
        argsLog = root.appendingPathComponent("ffmpeg-args")
        let fm = FileManager.default
        for dir in [hlsRoot, mediaDirectory, argsLog] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("fake".utf8).write(to: mediaDirectory.appendingPathComponent("building-entrance.mp4"))
        try writeManifest(file: "building-entrance.mp4")
        try writeDevices([TestChannel(deviceId: "nvr-1", no: 1, name: "정문")])
        // 받은 인자를 한 줄에 하나씩 기록하고 계속 떠 있는다.
        // 진짜 ffmpeg처럼 인자를 단 채로 떠 있어야 남은 ffmpeg 찾기에 걸리므로 `exec`하지 않는다.
        // 테스트가 SIGKILL로 죽여도(스스로 끝난 ffmpeg 흉내) 자식 sleep이 오래 남지 않도록 1초씩 되풀이하고,
        // 그 sleep이 테스트 출력 파이프를 붙잡지 않게 출력을 버린다(붙잡으면 `swift test`가 끝나지 않는다).
        try useFFmpeg()
    }

    /// 송출 ffmpeg의 몸통: 계속 떠 있다가 SIGTERM이면 끝난다.
    private static let streamingBody = """
        trap 'kill $child 2>/dev/null; exit 0' TERM INT
        while :; do
          sleep 1 >/dev/null 2>&1 &
          child=$!
          wait $child
        done
        """

    /// 가짜 ffmpeg가 `-filters`·`-encoders` 물음에 답할 목록을 바꾼다(필터나 인코더가 없는 ffmpeg 흉내).
    func useFFmpeg(filters: [String] = ["drawtext"], encoders: [String] = ["hevc_videotoolbox"]) throws {
        try writeFakeFFmpeg(Self.streamingBody, filters: filters, encoders: encoders)
    }

    /// 가짜 ffmpeg를 SIGTERM을 받고 `seconds`초 뒤에야 끝나는 것으로 바꾼다(정리가 느린 ffmpeg).
    func useSlowStoppingFFmpeg(seconds: Double) throws {
        try writeFakeFFmpeg("""
            trap 'kill $child 2>/dev/null; sleep \(seconds); exit 0' TERM INT
            while :; do
              sleep 1 >/dev/null 2>&1 &
              child=$!
              wait $child
            done
            """)
    }

    /// 가짜 ffmpeg를 인자를 기록한 뒤 곧바로 끝나는 것으로 바꾼다(켜자마자 죽는 ffmpeg).
    func useExitingFFmpeg() throws {
        try writeFakeFFmpeg("exit 1")
    }

    /// 가짜 ffmpeg를 인자를 기록한 뒤 `status`로 곧바로 끝나는 것으로 바꾼다(끝까지 변환하는 지난 날 VOD ffmpeg).
    func useFinishingFFmpeg(
        filters: [String] = ["drawtext"], encoders: [String] = ["hevc_videotoolbox", "libx265"], status: Int32 = 0
    ) throws {
        try writeFakeFFmpeg("exit \(status)", filters: filters, encoders: encoders)
    }

    /// 인자 기록은 임시 파일에 다 쓴 뒤 이름을 바꾼다. 테스트가 쓰는 도중의 기록을 읽지 않도록.
    /// `-filters`·`-encoders` 물음에는 진짜 ffmpeg 모양(" <플래그> <이름> <설명>")으로 답하고 끝난다.
    /// 이 물음은 송출이 아니므로 인자 기록을 남기지 않는다.
    private func writeFakeFFmpeg(
        _ body: String, filters: [String] = ["drawtext"], encoders: [String] = ["hevc_videotoolbox"]
    ) throws {
        let filterLines = filters.map { " T.. \($0) V->V fake" }.joined(separator: "\n")
        let encoderLines = encoders.map { " V....D \($0) fake" }.joined(separator: "\n")
        let script = """
            #!/bin/sh
            case "$*" in
              *-filters*) printf '%s\\n' "\(filterLines)"; exit 0 ;;
              *-encoders*) printf '%s\\n' "\(encoderLines)"; exit 0 ;;
            esac
            printf '%s\\n' "$@" > "\(argsLog.path)/$$.tmp" && mv "\(argsLog.path)/$$.tmp" "\(argsLog.path)/$$.args"
            \(body)
            """
        try Data(script.utf8).write(to: fakeFFmpeg)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFFmpeg.path)
    }

    /// 앱 `devices.json`(장치 이름은 `nvr-1` 본사 1층 NVR, `nvr-2` 물류센터 NVR)과
    /// 채널 짝 파일, 원본 파일을 함께 만든다. 원본 이름은 `<deviceId>-ch<번호>.mp4`.
    func writeChannels(_ channels: [TestChannel]) throws {
        try writeDevices(channels)
        let entries = channels.map {
            """
            {"deviceId": "\($0.deviceId)", "channel": \($0.no), "file": "\($0.file)",
             "source": "https://example.com/\($0.no)", "license": "Test"}
            """
        }
        try Data(#"{"channels": [\#(entries.joined(separator: ","))]}"#.utf8).write(to: manifest)
        for channel in channels {
            try Data("fake".utf8).write(to: mediaDirectory.appendingPathComponent(channel.file))
        }
    }

    func writeDevices(_ channels: [TestChannel]) throws {
        let names = ["nvr-1": "본사 1층 NVR", "nvr-2": "물류센터 NVR"]
        var deviceIds: [String] = []
        for channel in channels where !deviceIds.contains(channel.deviceId) { deviceIds.append(channel.deviceId) }
        let devices = deviceIds.map { id in
            let list = channels.filter { $0.deviceId == id }.map {
                #"{"no": \#($0.no), "name": "\#($0.name)", "online": \#($0.online)}"#
            }
            return #"{"id": "\#(id)", "name": "\#(names[id] ?? id)", "channels": [\#(list.joined(separator: ","))]}"#
        }
        try Data(#"{"devices": [\#(devices.joined(separator: ","))]}"#.utf8).write(to: self.devices)
    }

    func writeManifest(file: String) throws {
        let json = """
            {"channels": [{"deviceId": "nvr-1", "channel": 1, "file": "\(file)",
              "source": "https://example.com/1", "license": "Test"}]}
            """
        try Data(json.utf8).write(to: manifest)
    }

    /// 테스트가 바꿀 수 있는 Wi‑Fi 주소. 처음은 127.0.0.1.
    let address = AddressBox("127.0.0.1")

    func configuration(port: UInt16 = 0, ffmpeg: URL? = nil) -> NVRConfiguration {
        let address = self.address
        var configuration = NVRConfiguration(
            videoHost: { try address.get() },
            videoPort: port,
            adminPort: 0,
            hlsRoot: hlsRoot,
            mediaDirectory: mediaDirectory,
            mediaManifest: manifest,
            devices: devices,
            ffmpegPath: (ffmpeg ?? fakeFFmpeg).path
        )
        // 테스트가 오래 기다리지 않도록 짧게 줄인다.
        configuration.restartPolicy = RestartPolicy(delay: .milliseconds(100), quickExit: .seconds(1), maxQuickExits: 3)
        configuration.addressCheckInterval = .milliseconds(100)
        configuration.notificationSettingsFile = root.appendingPathComponent("secrets/config.json")
        configuration.apnsSession = APNsStub.sessionConfiguration()  // 진짜 APNs로 나가지 않게
        return configuration
    }

    /// `hls/` 아래 상대 경로에 파일을 만든다.
    @discardableResult
    func writeHLSFile(_ relativePath: String, _ contents: String = "x") throws -> URL {
        let url = hlsRoot.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    /// 가짜 ffmpeg가 남긴 인자 기록(pid → 인자). 기록이 생길 때까지 기다린다.
    func ffmpegLaunches(expected: Int, timeout: TimeInterval = 5) async throws -> [Int32: [String]] {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let files = try FileManager.default.contentsOfDirectory(at: argsLog, includingPropertiesForKeys: nil)
            var result: [Int32: [String]] = [:]
            for file in files where file.pathExtension == "args" {
                guard let pid = Int32(file.deletingPathExtension().lastPathComponent) else { continue }
                let text = try String(contentsOf: file, encoding: .utf8)
                result[pid] = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
            }
            if result.count >= expected || Date() > deadline { return result }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

struct TestChannel {
    var deviceId: String
    var no: Int
    var name: String
    var online = true

    var file: String { "\(deviceId)-ch\(no).mp4" }
    /// `hls/live/` 아래 출력 폴더. 예: `nvr-1/ch1`
    var livePath: String { "\(deviceId)/ch\(no)" }
}

/// 테스트에서 바꾸는 Wi‑Fi 주소. nil이면 주소가 없는 상태다.
final class AddressBox: Sendable {
    private let value: Mutex<String?>

    init(_ initial: String?) { value = Mutex(initial) }

    func set(_ address: String?) { value.withLock { $0 = address } }

    func get() throws -> String {
        guard let address = value.withLock({ $0 }) else { throw NVRStartError.noIPv4Address(interface: "test0") }
        return address
    }
}

extension [Int32: [String]] {
    /// 출력 폴더(예: `nvr-1/ch1`)에 쓰는 ffmpeg의 pid.
    func pids(writing livePath: String) -> [Int32] {
        filter { $0.value.last?.contains("/live/\(livePath)/") == true }.map(\.key)
    }
}

/// 관리자 페이지 요청. 브라우저처럼 `Host`에 주소와 포트를 넣는다.
enum Admin {
    static func page(port: UInt16) throws -> String {
        let response = try RawHTTP.send("GET / HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n", port: port)
        guard response.status == 200 else { throw URLError(.badServerResponse) }
        return String(decoding: response.body, as: UTF8.self)
    }

    static func post(_ path: String, port: UInt16, origin: String? = nil) throws -> RawResponse {
        let originLine = origin.map { "Origin: \($0)\r\n" } ?? ""
        return try RawHTTP.send(
            "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\(originLine)Content-Length: 0\r\n\r\n", port: port)
    }

    /// 채널 행(`data-channel` 속성)의 HTML 조각.
    static func row(_ page: String, _ livePath: String) -> String? {
        guard let start = page.range(of: "data-channel=\"\(livePath)\"") else { return nil }
        let rest = page[start.upperBound...]
        let end = rest.range(of: "</tr>")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }
}

/// 조건이 맞을 때까지 기다린다.
func eventually(timeout: TimeInterval = 5, _ condition: () throws -> Bool) async throws -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if (try? condition()) == true { return true }
        try await Task.sleep(for: .milliseconds(50))
    }
    return try condition()
}

/// 소켓으로 직접 보내는 HTTP 요청. URLSession은 `..`을 정리해 버리므로 경로 공격은 이것으로 보낸다.
struct RawResponse {
    let status: Int
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

enum RawHTTP {
    static func send(
        _ request: String, port: UInt16, host: String = "127.0.0.1", from source: String? = nil
    ) throws -> RawResponse {
        let fd = try connect(port: port, host: host, from: source)
        defer { close(fd) }
        let bytes = Array(request.utf8)
        _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return try parse(data)
    }

    static func get(_ path: String, port: UInt16) throws -> RawResponse {
        try send("GET \(path) HTTP/1.1\r\nHost: test\r\n\r\n", port: port)
    }

    /// 연결만 열고 아무것도 보내지 않는 소켓. 닫는 것은 호출한 쪽이 한다.
    /// `source`를 주면 이 Mac의 그 주소에서 연결한다(서버가 보는 원격 주소가 그 주소가 된다).
    static func connect(port: UInt16, host: String = "127.0.0.1", from source: String? = nil) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        if let source {
            var local = sockaddr_in()
            local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            local.sin_family = sa_family_t(AF_INET)
            inet_pton(AF_INET, source, &local.sin_addr)
            let bound = withUnsafePointer(to: &local) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0 else {
                close(fd)
                throw POSIXError(.EADDRNOTAVAIL)
            }
        }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, host, &addr.sin_addr)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            close(fd)
            throw POSIXError(.ECONNREFUSED)
        }
        return fd
    }

    private static func parse(_ data: Data) throws -> RawResponse {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<split.lowerBound], encoding: .utf8)
        else { throw URLError(.badServerResponse) }
        var lines = head.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst().split(separator: " ")
        guard statusLine.count >= 2, let status = Int(statusLine[1]) else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return RawResponse(status: status, headers: headers, body: Data(data[split.upperBound...]))
    }
}

func processIsAlive(_ pid: Int32) -> Bool {
    kill(pid, 0) == 0
}
