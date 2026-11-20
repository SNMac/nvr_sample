import Foundation
import NVRKit

// Mac mini 시연 도구. 사용법은 tools/README.md.

// 파일로 넘겨도 한 줄씩 바로 보이게 한다.
setvbuf(stdout, nil, _IOLBF, 0)

let videoPort: UInt16 = 8080
let adminPort: UInt16 = 8081
let usage = """
    사용법: swift run nvr [--interface <이름>] [--remote-admin]
           swift run nvr make-vod
      --interface <이름>  영상 서버를 열 Wi‑Fi 인터페이스(기본 en1, 인터넷 공유 중이면 bridge100)
      --remote-admin      같은 Wi‑Fi의 휴대폰·PC에서도 관리자 페이지를 연다(Wi‑Fi 서브넷에서 온 요청만 받는다)
      make-vod            지난 날 VOD를 만든다(한 번만. 다시 만들면 이전 결과를 덮어쓴다)
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("오류: \(message)\n".utf8))
    exit(1)
}

// 인자
var interfaceName = "en1"
var remoteAdmin = false
var makeVOD = false
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    switch argument {
    case "--interface":
        guard let value = arguments.popFirst() else { fail("--interface 뒤에 인터페이스 이름이 필요합니다\n\(usage)") }
        interfaceName = value
    case "--remote-admin":
        remoteAdmin = true
    case "make-vod":
        makeVOD = true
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

let repositoryDirectory = toolsDirectory.deletingLastPathComponent()
// 지난 날 VOD는 서버를 켜지 않고 변환만 하고 끝난다.
if makeVOD {
    let hlsRoot = dataDirectory.appendingPathComponent("hls")
    do {
        let configuration = VODConfiguration(
            hlsRoot: hlsRoot,
            mediaDirectory: dataDirectory.appendingPathComponent("media"),
            mediaManifest: toolsDirectory.appendingPathComponent("media.json"),
            ffmpegPath: try FFmpegLocator.locate())
        try VODConverter.convertAll(configuration) { print($0) }
    } catch let error as NVRStartError {
        fail(error.description)
    } catch {
        fail("\(error)")
    }
    print("지난 날 VOD를 만들었습니다: \(hlsRoot.appendingPathComponent("vod").path)")
    exit(0)
}
let interface = interfaceName

// 켠 뒤 Wi‑Fi 주소가 바뀌면 영상 서버가 새 주소로 다시 열리고 여기로 알려 온다.
let announceAddress: @Sendable (String?) -> Void = { address in
    if let address {
        print("""
            Wi‑Fi 주소가 바뀌어 영상 서버를 새 주소로 다시 열었습니다.
              영상 서버: http://\(address)/
              앱 실행: \(NVRServer.appRunCommand(videoAddress: address))
            """)
    } else {
        print("Wi‑Fi 인터페이스(\(interface))에 IPv4 주소가 없어 영상 서버를 닫았습니다. 주소가 생기면 다시 엽니다.")
    }
}

// 원격 모드에서 Wi‑Fi 주소가 바뀌면 원격 관리자 페이지도 새 주소로 다시 열리고 여기로 알려 온다.
let announceRemoteAdmin: @Sendable (String?) -> Void = { address in
    if let address {
        print("Wi‑Fi 주소가 바뀌어 원격 관리자 페이지를 새 주소로 다시 열었습니다: http://\(address)/")
    } else {
        print("Wi‑Fi 인터페이스(\(interface))에 IPv4 주소가 없어 원격 관리자 페이지를 닫았습니다. "
            + "이 Mac의 관리자 페이지(127.0.0.1)는 그대로입니다.")
    }
}

let server: NVRServer
do {
    let ffmpeg = try FFmpegLocator.locate()
    var configuration = NVRConfiguration(
        videoHost: { try NetworkInterface.ipv4Address(of: interface) },
        videoPort: videoPort,
        adminPort: adminPort,
        hlsRoot: dataDirectory.appendingPathComponent("hls"),
        mediaDirectory: dataDirectory.appendingPathComponent("media"),
        mediaManifest: toolsDirectory.appendingPathComponent("media.json"),
        devices: repositoryDirectory.appendingPathComponent("assets/mock/devices.json"),
        ffmpegPath: ffmpeg)
    if remoteAdmin {
        // 허용 서브넷은 요청마다 인터페이스에서 읽어 주소가 바뀌어도 따라간다.
        configuration.remoteAdminHost = { try NetworkInterface.ipv4Address(of: interface) }
        configuration.adminAllowedSubnets = {
            [.loopback] + [try? NetworkInterface.ipv4Subnet(of: interface)].compactMap { $0 }
        }
        configuration.onRemoteAdminAddressChange = announceRemoteAdmin
    }
    configuration.onVideoAddressChange = announceAddress
    configuration.notificationSettingsFile = toolsDirectory.appendingPathComponent("secrets/config.json")
    server = try await NVRServer.start(configuration)
} catch let error as NVRStartError {
    fail(error.description)
} catch {
    fail("\(error)")
}

let videoAddress = "\(server.videoHost ?? "?"):\(server.videoPort)"
let adminAddress = "http://\(NVRServer.adminHost):\(server.adminPort)/"
let adminLines = if remoteAdmin {
    """
    관리자 페이지: \(adminAddress) (이 Mac)
      원격 관리자 페이지: http://\(server.remoteAdminHost ?? "?"):\(server.adminPort)/ (같은 Wi‑Fi에서)
    """
} else {
    "관리자 페이지: \(adminAddress) (이 Mac에서만)"
}
print("""
    NVR 시연 도구를 켰습니다.
      영상 서버: http://\(videoAddress)/
      송출: \(server.livePlaylistPaths.count)채널
      \(adminLines)
      앱 실행: \(NVRServer.appRunCommand(videoAddress: videoAddress))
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
