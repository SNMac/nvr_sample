import Foundation

/// 실행할 때 쓸 ffmpeg를 PATH에서 찾고, 시각 OSD에 필요한 drawtext가 있는지 확인한다.
public enum FFmpegLocator {
    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> String {
        // 터미널 밖에서 켜면 PATH에 Homebrew가 없을 수 있어 기본 위치도 본다.
        let directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin"]
        guard let path = directories.map({ "\($0)/ffmpeg" })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { throw NVRStartError.ffmpegNotFound(path: "PATH의 ffmpeg") }
        return path
    }

    public static func requireDrawtext(ffmpegPath: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        process.arguments = ["-hide_banner", "-filters"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let filters = String(decoding: data, as: UTF8.self)
        guard filters.split(separator: "\n").contains(where: { $0.split(separator: " ").dropFirst().first == "drawtext" })
        else { throw NVRStartError.drawtextMissing(path: ffmpegPath) }
    }
}
