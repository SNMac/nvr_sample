import Foundation

/// 도구가 정리하지 못하고 끝났을 때(Xcode 정지 버튼, 크래시 등) 남는 송출 ffmpeg를 치운다.
/// 정지 버튼은 SIGKILL로 끝내서 도구의 Ctrl‑C 처리가 돌지 않고, macOS에는 부모와 함께 자식을 끝내는 설정이 없다.
/// 그래서 ffmpeg를 "이 출력 폴더에 쓰는 ffmpeg"라는 인자로 찾아 끝낸다.
enum LeftoverFFmpeg {
    /// 켤 때: 같은 출력 폴더에 쓰고 있는 ffmpeg를 끝낸다. 두 ffmpeg가 같은 목록에 쓰면 목록이 꼬인다.
    static func terminate(liveRoot: URL) {
        let pids = find(liveRoot: liveRoot)
        guard !pids.isEmpty else { return }
        log("지난 실행에서 남은 ffmpeg \(pids.count)개를 끝냅니다")
        pids.forEach { kill($0, SIGTERM) }
        let deadline = Date().addingTimeInterval(5)
        while pids.contains(where: isAlive), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        pids.filter(isAlive).forEach { kill($0, SIGKILL) }
    }

    /// 도구를 지켜보다가 도구가 사라지면(어떻게 끝났든) 1초 안에 ffmpeg를 끝내는 감시 셸을 띄운다.
    /// 도구가 정상으로 끝낼 때는 `Process.terminate()`로 감시 셸도 끝낸다.
    static func startWatchdog(liveRoot: URL) throws -> Process {
        let script = """
            while kill -0 "$1" 2>/dev/null; do sleep 1; done
            pkill -TERM -f "$2" && sleep 5 && pkill -KILL -f "$2"
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "nvr-watchdog", String(getpid()), pattern(liveRoot: liveRoot)]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    /// 이 출력 폴더에 조각을 쓰는 ffmpeg의 명령줄과 맞는 `pgrep -f` 패턴.
    /// `[f]fmpeg`는 패턴 글자 자체가 감시 셸의 명령줄에서 걸리지 않게 하는 장치다.
    private static func pattern(liveRoot: URL) -> String {
        "[f]fmpeg .*-hls_segment_filename " + NSRegularExpression.escapedPattern(for: liveRoot.path + "/")
    }

    private static func find(liveRoot: URL) -> [pid_t] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-f", pattern(liveRoot: liveRoot)]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { pid_t($0) }
    }

    private static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
