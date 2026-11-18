import Foundation
import NVRKit

/// 테스트 하나가 쓰는 임시 데이터 폴더와 가짜 ffmpeg.
struct TestEnvironment {
    let root: URL
    let hlsRoot: URL
    let mediaDirectory: URL
    let manifest: URL
    let fakeFFmpeg: URL
    /// 가짜 ffmpeg가 받은 인자를 `<pid>.args`로 남기는 폴더.
    let argsLog: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nvr-test-\(UUID().uuidString)")
        hlsRoot = root.appendingPathComponent("hls")
        mediaDirectory = root.appendingPathComponent("media")
        manifest = root.appendingPathComponent("media.json")
        fakeFFmpeg = root.appendingPathComponent("fake-ffmpeg")
        argsLog = root.appendingPathComponent("ffmpeg-args")
        let fm = FileManager.default
        for dir in [hlsRoot, mediaDirectory, argsLog] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("fake".utf8).write(to: mediaDirectory.appendingPathComponent("building-entrance.mp4"))
        try writeManifest(file: "building-entrance.mp4")
        // 받은 인자를 한 줄에 하나씩 기록하고 계속 떠 있는다.
        // 진짜 ffmpeg처럼 인자를 단 채로 떠 있어야 남은 ffmpeg 찾기에 걸리므로 `exec`하지 않는다.
        let script = """
            #!/bin/sh
            printf '%s\\n' "$@" > "\(argsLog.path)/$$.args"
            trap 'kill $child 2>/dev/null; exit 0' TERM INT
            sleep 600 &
            child=$!
            wait $child
            """
        try Data(script.utf8).write(to: fakeFFmpeg)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFFmpeg.path)
    }

    func writeManifest(file: String) throws {
        let json = """
            {"channels": [{"deviceId": "nvr-1", "channel": 1, "file": "\(file)",
              "source": "https://example.com/1", "license": "Test"}]}
            """
        try Data(json.utf8).write(to: manifest)
    }

    func configuration(port: UInt16 = 0, ffmpeg: URL? = nil) -> NVRConfiguration {
        NVRConfiguration(
            videoHost: "127.0.0.1",
            videoPort: port,
            hlsRoot: hlsRoot,
            mediaDirectory: mediaDirectory,
            mediaManifest: manifest,
            ffmpegPath: (ffmpeg ?? fakeFFmpeg).path
        )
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

/// 소켓으로 직접 보내는 HTTP 요청. URLSession은 `..`을 정리해 버리므로 경로 공격은 이것으로 보낸다.
struct RawResponse {
    let status: Int
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

enum RawHTTP {
    static func send(_ request: String, port: UInt16, host: String = "127.0.0.1") throws -> RawResponse {
        let fd = try connect(port: port, host: host)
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
    static func connect(port: UInt16, host: String = "127.0.0.1") throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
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
