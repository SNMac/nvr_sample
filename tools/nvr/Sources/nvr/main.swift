import Foundation
import NVRKit

// Mac mini 시연 도구. 사용법은 tools/README.md.

// 파일로 넘겨도 한 줄씩 바로 보이게 한다.
setvbuf(stdout, nil, _IOLBF, 0)

let videoPort: UInt16 = 8080
let usage = """
    사용법: swift run nvr [--interface <이름>]
      --interface <이름>  영상 서버를 열 Wi‑Fi 인터페이스(기본 en1, 인터넷 공유 중이면 bridge100)
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("오류: \(message)\n".utf8))
    exit(1)
}

// 인자
var interfaceName = "en1"
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    switch argument {
    case "--interface":
        guard let value = arguments.popFirst() else { fail("--interface 뒤에 인터페이스 이름이 필요합니다\n\(usage)") }
        interfaceName = value
    case "-h", "--help":
        print(usage)
        exit(0)
    default:
        fail("알 수 없는 인자: \(argument)\n\(usage)")
    }
}

// 경로: 이 파일(tools/nvr/Sources/nvr/main.swift)에서 저장소와 그 옆 데이터 폴더를 찾는다.
let toolsDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // Sources/nvr
    .deletingLastPathComponent()  // Sources
    .deletingLastPathComponent()  // nvr
    .deletingLastPathComponent()  // tools
let dataDirectory = toolsDirectory
    .deletingLastPathComponent()  // 저장소
    .deletingLastPathComponent()
    .appendingPathComponent("nvr-sample_fragments")

let server: NVRServer
let host: String
do {
    host = try NetworkInterface.ipv4Address(of: interfaceName)
    let ffmpeg = try FFmpegLocator.locate()
    try FFmpegLocator.requireDrawtext(ffmpegPath: ffmpeg)
    server = try await NVRServer.start(NVRConfiguration(
        videoHost: host,
        videoPort: videoPort,
        hlsRoot: dataDirectory.appendingPathComponent("hls"),
        mediaDirectory: dataDirectory.appendingPathComponent("media"),
        mediaManifest: toolsDirectory.appendingPathComponent("media.json"),
        ffmpegPath: ffmpeg))
} catch let error as NVRStartError {
    fail(error.description)
} catch {
    fail("\(error)")
}

let base = "http://\(host):\(server.videoPort)"
print("""
    NVR 시연 도구를 켰습니다.
      영상 서버: \(base)/
    \(server.livePlaylistPaths.map { "  실시간: \(base)\($0)" }.joined(separator: "\n"))
      앱 실행: fvm flutter run --dart-define=NVR_HOST=\(host):\(server.videoPort)
    끄려면 Ctrl‑C
    """)

// Ctrl‑C(SIGINT)나 SIGTERM이 오면 ffmpeg를 모두 끝내고 나간다.
// 처리기는 메인 액터에서 만든 클로저이므로 메인 큐에서 불러야 한다(다른 큐면 Swift 6 격리 검사에 걸려 멈춘다).
let signalSources = [SIGINT, SIGTERM].map { number in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler {
        print("\n끄는 중…")
        server.stop()
        exit(0)
    }
    source.resume()
    return source
}

// 신호가 올 때까지 기다린다.
while true {
    try? await Task.sleep(for: .seconds(3600))
    withExtendedLifetime(signalSources) {}
}
