import Foundation
import Synchronization

/// 채널의 송출 상태. 관리자 페이지에 보인다.
enum ChannelStatus: Sendable, Equatable {
    case streaming
    /// ffmpeg가 스스로 끝나 잠시 뒤 다시 띄우려고 기다리는 중.
    case restarting
    /// 관리자 페이지로 멈췄다. 다시 띄우지 않는다.
    case stoppedByAdmin
    /// 다시 띄워도 곧바로 끝나기를 되풀이해 멈췄다.
    case crashLoop

    /// 송출 중이거나 곧 다시 띄울 채널. 영상 서버가 실시간 목록을 내주고, 관리자 페이지에 정지 버튼이 보인다.
    var isLive: Bool {
        switch self {
        case .streaming, .restarting: true
        case .stoppedByAdmin, .crashLoop: false
        }
    }
}

/// 채널마다 ffmpeg 프로세스 하나로 실시간 HLS를 송출한다. 채널별로 멈추고 다시 켜며,
/// ffmpeg가 스스로 끝나면 `RestartPolicy`대로 다시 띄운다.
///
/// 상태는 `Mutex` 하나로 지킨다. 잠금 안에서 부르는 내부 함수는 `inout State`를 받는다.
/// `Mutex`는 재진입이 안 되므로 잠금 안에서 공개 메서드를 부르지 않는다.
/// 프로세스가 끝나기를 기다리는 일은 늘 잠금 밖에서 한다.
final class LiveStreamer: Sendable {
    private struct Running: Sendable {
        let process: Process
        /// 프로세스가 끝나면 풀린다. 정지와 다시 시작이 함께 기다릴 수 있도록 그룹을 쓴다.
        let exited: DispatchGroup
        let startedAt: ContinuousClock.Instant
    }

    private struct Slot: Sendable {
        let channel: LiveChannel
        var status = ChannelStatus.stoppedByAdmin
        var running: Running?
        /// 띄우거나 멈출 때마다 올린다. 예약해 둔 다시 띄우기가 그 사이에 바뀐 상태를 덮지 않게 한다.
        var generation = 0
        var quickExits = 0
    }

    private struct State: Sendable {
        var slots: [String: Slot] = [:]
        var stopping = false
    }

    private let ffmpegPath: String
    private let liveRoot: URL
    private let policy: RestartPolicy
    private let state: Mutex<State>

    init(ffmpegPath: String, channels: [LiveChannel], liveRoot: URL, policy: RestartPolicy) {
        self.ffmpegPath = ffmpegPath
        self.liveRoot = liveRoot
        self.policy = policy
        var initial = State()
        for channel in channels { initial.slots[channel.livePath] = Slot(channel: channel) }
        state = Mutex(initial)
    }

    /// 모든 채널을 띄운다. 하나라도 띄우지 못하면 던진다(켤 때 검사).
    func startAll() throws {
        try state.withLock { state in
            for path in state.slots.keys.sorted() { try launch(path, in: &state) }
        }
    }

    /// 멈춘 채널을 다시 띄운다. 모르는 채널이면 false.
    /// 멈추는 중인 이전 ffmpeg가 아직 살아 있으면 끝날 때까지 기다린 뒤 띄운다.
    /// 두 ffmpeg가 같은 목록에 쓰면 목록이 꼬이기 때문이다. 기다리는 동안 잠금은 쥐지 않는다.
    func start(_ path: String) -> Bool {
        enum Step { case unknown, done, wait(DispatchGroup) }
        while true {
            let step: Step = state.withLock { state in
                guard let slot = state.slots[path] else { return .unknown }
                guard !state.stopping, slot.status != .streaming else { return .done }
                if let previous = slot.running { return .wait(previous.exited) }
                state.slots[path]?.generation += 1
                state.slots[path]?.quickExits = 0
                launchOrRecordFailure(path, in: &state)
                return .done
            }
            switch step {
            case .unknown: return false
            case .done: return true
            case .wait(let exited): _ = exited.wait(timeout: .now() + 7)
            }
        }
    }

    /// 채널 하나의 ffmpeg를 끝내고 끝날 때까지 기다린다. 다시 띄우지 않는다. 모르는 채널이면 false.
    /// 기다리는 동안 잠금을 쥐지 않는다. 쥐면 다른 채널의 상태 읽기(실시간 목록 요청)까지 막힌다.
    func stop(_ path: String) -> Bool {
        let found: (Bool, Running?) = state.withLock { state in
            guard state.slots[path] != nil else { return (false, nil) }
            state.slots[path]?.generation += 1
            state.slots[path]?.status = .stoppedByAdmin
            return (true, state.slots[path]?.running)
        }
        if let running = found.1 { Self.terminate([running]) }
        return found.0
    }

    func status(_ path: String) -> ChannelStatus? {
        state.withLock { $0.slots[path]?.status }
    }

    /// 모든 ffmpeg를 끝내고 기다린다. 이 뒤로는 아무것도 다시 띄우지 않는다.
    func stopAll() {
        let running: [Running] = state.withLock { state in
            state.stopping = true
            return state.slots.values.compactMap(\.running)
        }
        Self.terminate(running)
    }

    // MARK: - 잠금 안에서만 부른다(inout State)

    private func launch(_ path: String, in state: inout State) throws {
        guard let channel = state.slots[path]?.channel else { return }
        let outputDirectory = liveRoot.appendingPathComponent(path)
        for variant in LiveStreamArguments.variantNames {
            try FileManager.default.createDirectory(
                at: outputDirectory.appendingPathComponent(variant), withIntermediateDirectories: true)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        process.arguments = LiveStreamArguments.make(source: channel.source, outputDirectory: outputDirectory)
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchGroup()
        exited.enter()
        process.terminationHandler = { [weak self] process in
            // 상태 정리를 마친 뒤 그룹을 푼다. 기다리던 다시 시작이 잠글 때는 정리가 끝나 있다.
            // 띄운 직후 끝나도 잠금이 풀린 뒤(running을 적은 뒤) 정리한다.
            self?.handleExit(path, process)
            exited.leave()
        }
        do {
            try process.run()
        } catch {
            exited.leave()
            throw error
        }
        state.slots[path]?.running = Running(process: process, exited: exited, startedAt: .now)
        state.slots[path]?.status = .streaming
    }

    private func launchOrRecordFailure(_ path: String, in state: inout State) {
        do {
            try launch(path, in: &state)
        } catch {
            Self.log("\(state.slots[path]?.channel.label ?? path) ffmpeg를 띄우지 못했습니다: \(error)")
            recordExit(path, ran: .zero, in: &state)
        }
    }

    /// 스스로 끝난 채널을 다시 띄우도록 예약하거나, 되풀이해 끝나면 멈춤으로 둔다.
    private func recordExit(_ path: String, ran: Duration, in state: inout State) {
        guard var slot = state.slots[path] else { return }
        slot.quickExits = ran < policy.quickExit ? slot.quickExits + 1 : 0
        if slot.quickExits >= policy.maxQuickExits {
            slot.status = .crashLoop
            Self.log("\(slot.channel.label) ffmpeg가 곧바로 끝나기를 되풀이해 멈춤으로 둡니다. 관리자 페이지에서 다시 시작할 수 있습니다")
        } else {
            slot.status = .restarting
            let generation = slot.generation
            DispatchQueue.global().asyncAfter(deadline: .now() + policy.delay.timeInterval) { [weak self] in
                self?.restart(path, generation: generation)
            }
        }
        state.slots[path] = slot
    }

    // MARK: - 잠금 밖에서 불린다(프로세스 종료, 예약한 다시 띄우기)

    private func handleExit(_ path: String, _ process: Process) {
        state.withLock { state in
            guard let running = state.slots[path]?.running, running.process === process else { return }
            state.slots[path]?.running = nil
            guard !state.stopping, state.slots[path]?.status == .streaming else { return }
            Self.log("\(state.slots[path]?.channel.label ?? path) ffmpeg가 끝났습니다(종료 코드 \(process.terminationStatus))")
            recordExit(path, ran: .now - running.startedAt, in: &state)
        }
    }

    private func restart(_ path: String, generation: Int) {
        state.withLock { state in
            guard !state.stopping, let slot = state.slots[path],
                  slot.generation == generation, slot.status == .restarting
            else { return }
            Self.log("\(slot.channel.label) ffmpeg를 다시 띄웁니다")
            launchOrRecordFailure(path, in: &state)
        }
    }

    // MARK: -

    /// SIGTERM을 보내고 끝날 때까지 기다린다. 오래 걸리면 SIGKILL.
    private static func terminate(_ processes: [Running]) {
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

extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}

/// 실시간 송출 ffmpeg 인자. 규칙은 `tools/README.md` 「실시간 송출」.
enum LiveStreamArguments {
    static let variantNames = ["1080", "480"]
    static let encoder = "hevc_videotoolbox"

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
        // OSD를 박은 장면을 셋으로 나눠 1080, 480, 정지 이미지로 보낸다.
        // 정지 이미지는 켜자마자 한 장, 그 뒤 1분마다 한 장이다. round=up이 아니면 첫 장이 30초 뒤에야 나온다.
        let filter = [
            "[0:v]drawtext=\(clock),split=3[v1080][v480in][vstill]",
            "[v480in]scale=854:480[v480]",
            "[vstill]fps=fps=1/60:round=up,scale=640:360[still]",
        ].joined(separator: ";")

        return [
            // 다시 켤 때 채널 폴더에 still.jpg가 이미 있다. 덮어쓰기(-y)를 허락하지 않으면 ffmpeg는
            // 물을 수 없어(-nostdin) 곧바로 끝난다.
            "-hide_banner", "-nostdin", "-y", "-loglevel", "warning",
            // 샘플을 실시간 속도로 끝없이 반복한다. 음성·데이터·자막 스트림은 버린다.
            "-re", "-stream_loop", "-1", "-i", source.path,
            "-an", "-dn", "-sn",
            "-filter_complex", filter,
            "-map", "[v1080]", "-map", "[v480]",
            // 하드웨어 H.265 인코더(ADR 0009). 7채널 × 2화질을 실시간으로 감당하는 것은 이것뿐이다.
            // 실시간 모드와 B 프레임 없음으로 인코더가 프레임을 오래 쥐지 않게 해 OSD와 program_date_time의
            // 차이를 줄인다. AVPlayer는 hvc1 태그의 HEVC만 재생한다.
            "-c:v", encoder, "-realtime", "1", "-bf", "0", "-profile:v", "main", "-tag:v", "hvc1",
            "-pix_fmt", "yuv420p",
            "-b:v:0", "4M", "-maxrate:v:0", "4M", "-bufsize:v:0", "8M",
            "-b:v:1", "1M", "-maxrate:v:1", "1M", "-bufsize:v:1", "2M",
            // 키프레임을 2초마다 강제로 넣어 조각 경계와 맞춘다. GOP도 2초로 둔다(원본은 30fps로 맞춰 둔다).
            // VideoToolbox는 지정하지 않으면 ffmpeg 기본값 12프레임마다 키프레임을 넣어 화질이 떨어진다.
            "-force_key_frames", "expr:gte(t,n_forced*2)", "-g", "60",
            "-f", "hls",
            "-hls_time", "2",
            "-hls_segment_type", "fmp4",
            // 조각 900개(30분)를 남기고 오래된 조각은 지운다. 다시 켜면 이어 쓴다.
            // 멈춰도 목록 끝 표시(EXT-X-ENDLIST)를 넣지 않는다. 실시간 목록이 녹화 영상처럼 보이지 않도록.
            "-hls_list_size", "900",
            "-hls_flags", "delete_segments+append_list+program_date_time+independent_segments+omit_endlist",
            "-hls_segment_filename", "\(out)/%v/seg_%d.m4s",
            "-master_pl_name", "master.m3u8",
            "-var_stream_map", "v:0,name:1080 v:1,name:480",
            "\(out)/%v/index.m3u8",
            // 정지 이미지. 앞의 HLS 출력 옵션이 섞이지 않도록 HLS 출력 뒤에 둔다.
            // mjpeg 인코더의 프레임 스레딩은 이미지를 쥐고 있다가 끌 때에야 내놓으므로 스레드를 하나로 둔다.
            // 한 파일을 덮어쓰되, 앱이 반쯤 쓴 파일을 받지 않게 임시 파일에 쓴 뒤 이름을 바꾼다.
            "-map", "[still]", "-c:v", "mjpeg", "-q:v", "3", "-threads", "1",
            "-f", "image2", "-update", "1", "-atomic_writing", "1",
            "\(out)/still.jpg",
        ]
    }
}
