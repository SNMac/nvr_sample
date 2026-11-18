import Foundation
import Synchronization

/// 채널마다 ffmpeg 프로세스 하나로 실시간 HLS를 송출한다.
final class LiveStreamer: Sendable {
    private struct Running {
        let process: Process
        let exited: DispatchSemaphore
    }

    private struct State {
        var running: [String: Running] = [:]
        var stopping = false
    }

    private let ffmpegPath: String
    private let state = Mutex(State())

    init(ffmpegPath: String) {
        self.ffmpegPath = ffmpegPath
    }

    func start(_ channel: MediaManifest.Channel, source: URL, outputDirectory: URL) throws {
        for variant in LiveStreamArguments.variantNames {
            try FileManager.default.createDirectory(
                at: outputDirectory.appendingPathComponent(variant), withIntermediateDirectories: true)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        process.arguments = LiveStreamArguments.make(source: source, outputDirectory: outputDirectory)
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        let label = channel.label
        process.terminationHandler = { [weak self] process in
            exited.signal()
            guard let self, !self.state.withLock({ $0.stopping }) else { return }
            Self.log("\(label) ffmpeg가 끝났습니다(종료 코드 \(process.terminationStatus))")
        }
        try process.run()
        state.withLock { $0.running[channel.label] = Running(process: process, exited: exited) }
    }

    /// 모든 ffmpeg에 SIGTERM을 보내고 끝날 때까지 기다린다. 오래 걸리면 SIGKILL.
    func stopAll() {
        let processes = state.withLock { state in
            state.stopping = true
            defer { state.running = [:] }
            return Array(state.running.values)
        }
        for item in processes where item.process.isRunning { item.process.terminate() }
        for item in processes where item.exited.wait(timeout: .now() + 5) == .timedOut {
            kill(item.process.processIdentifier, SIGKILL)
            _ = item.exited.wait(timeout: .now() + 1)
        }
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}

/// 실시간 송출 ffmpeg 인자. 규칙은 `tools/README.md` 「실시간 송출」.
enum LiveStreamArguments {
    static let variantNames = ["1080", "480"]

    static func make(source: URL, outputDirectory: URL) -> [String] {
        let out = outputDirectory.path
        // 오른쪽 위에 송출 순간의 시각(시:분:초). 왼쪽 위는 앱이 채널 이름을 얹으므로 비운다.
        let clock = [
            "fontfile=/System/Library/Fonts/Menlo.ttc",
            "text='%{localtime\\:%T}'",
            "x=w-tw-32", "y=32",
            "fontsize=48", "fontcolor=white",
            "box=1", "boxcolor=black@0.5", "boxborderw=8",
        ].joined(separator: ":")
        let filter = "[0:v]drawtext=\(clock),split=2[v1080][v480in];[v480in]scale=854:480[v480]"

        return [
            "-hide_banner", "-nostdin", "-loglevel", "warning",
            // 샘플을 실시간 속도로 끝없이 반복한다. 음성·데이터·자막 스트림은 버린다.
            "-re", "-stream_loop", "-1", "-i", source.path,
            "-an", "-dn", "-sn",
            "-filter_complex", filter,
            "-map", "[v1080]", "-map", "[v480]",
            // 인코더가 프레임을 오래 쥐지 않게 해 OSD와 program_date_time의 차이를 줄인다.
            "-c:v", "libx264", "-preset", "veryfast", "-tune", "zerolatency", "-pix_fmt", "yuv420p",
            "-b:v:0", "4M", "-maxrate:v:0", "4M", "-bufsize:v:0", "8M",
            "-b:v:1", "1M", "-maxrate:v:1", "1M", "-bufsize:v:1", "2M",
            // 키프레임을 2초마다 강제로 넣어 조각 경계와 맞춘다.
            "-force_key_frames", "expr:gte(t,n_forced*2)", "-sc_threshold", "0",
            "-f", "hls",
            "-hls_time", "2",
            "-hls_segment_type", "fmp4",
            // 조각 900개(30분)를 남기고 오래된 조각은 지운다. 다시 켜면 이어 쓴다.
            "-hls_list_size", "900",
            "-hls_flags", "delete_segments+append_list+program_date_time+independent_segments",
            "-hls_segment_filename", "\(out)/%v/seg_%d.m4s",
            "-master_pl_name", "master.m3u8",
            "-var_stream_map", "v:0,name:1080 v:1,name:480",
            "\(out)/%v/index.m3u8",
        ]
    }
}
