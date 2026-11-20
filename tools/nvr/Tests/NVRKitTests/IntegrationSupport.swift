import Foundation
import Testing

// 진짜 ffmpeg를 쓰는 통합 테스트(`NVR_INTEGRATION=1 swift test --filter Integration`)의 공용 도우미.

/// ffmpeg 내장 테스트 영상(`lavfi testsrc`)으로 1080p·30fps 원본을 만든다.
func makeTestSource(ffmpeg: String, to url: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ffmpeg)
    process.arguments = [
        "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "testsrc=size=1920x1080:rate=30", "-t", "5",
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", url.path,
    ]
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
}

func findExecutable(_ name: String) -> String? {
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    return (path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"])
        .map { "\($0)/\(name)" }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}
