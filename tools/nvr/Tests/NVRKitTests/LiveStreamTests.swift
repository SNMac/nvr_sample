import Foundation
import NVRKit
import Testing

@Suite("실시간 송출")
struct LiveStreamTests {
    @Test("켜면 채널 짝 파일의 채널마다 ffmpeg가 송출 규칙대로의 인자로 뜬다")
    func launchesFFmpegWithRules() async throws {
        let env = try TestEnvironment()
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        let launches = try await env.ffmpegLaunches(expected: 1)
        try #require(launches.count == 1)
        let args = try #require(launches.values.first)

        // 샘플을 실시간 속도로 끝없이 반복 입력하고, 영상 말고는 버린다.
        #expect(args.contains("-re"))
        #expect(args.value(after: "-stream_loop") == "-1")
        #expect(args.value(after: "-i") == env.mediaDirectory.appendingPathComponent("building-entrance.mp4").path)
        #expect(["-an", "-dn", "-sn"].allSatisfy(args.contains))
        // 1080(4Mbps)·480(1Mbps)와 마스터 목록.
        // 하드웨어 H.265 인코더(ADR 0009). AVPlayer가 재생하도록 hvc1 태그, 키프레임 간격은 조각과 같은 2초.
        #expect(args.value(after: "-c:v") == "hevc_videotoolbox")
        #expect(args.value(after: "-tag:v") == "hvc1")
        #expect(args.value(after: "-g") == "60")
        // B 프레임이 없어야 인코더가 프레임을 쥐지 않아 OSD와 program_date_time이 맞는다.
        #expect(args.value(after: "-bf") == "0")
        #expect(args.value(after: "-b:v:0") == "4M")
        #expect(args.value(after: "-b:v:1") == "1M")
        let streamMap = try #require(args.value(after: "-var_stream_map"))
        #expect(streamMap.contains("name:1080") && streamMap.contains("name:480"))
        #expect(args.value(after: "-master_pl_name") == "master.m3u8")
        // 2초 fMP4 조각, 키프레임 2초마다, 조각 900개(30분) 보관.
        #expect(args.value(after: "-hls_time") == "2")
        #expect(args.value(after: "-force_key_frames") == "expr:gte(t,n_forced*2)")
        #expect(args.value(after: "-hls_segment_type") == "fmp4")
        #expect(args.value(after: "-hls_list_size") == "900")
        let flags = try #require(args.value(after: "-hls_flags")).split(separator: "+")
        #expect(["delete_segments", "append_list", "program_date_time"].allSatisfy { flags.contains($0[...]) })
        // 오른쪽 위에 송출 순간의 시각.
        let filter = try #require(args.value(after: "-filter_complex"))
        #expect(filter.contains("drawtext") && filter.contains("localtime") && filter.contains("x=w-tw"))
        // 출력은 `hls/live/<deviceId>/ch<번호>/` 아래.
        let output = try #require(args.last)
        #expect(output.hasPrefix(env.hlsRoot.appendingPathComponent("live/nvr-1/ch1").path + "/"))
    }

    @Test("끄면 ffmpeg도 끝난다")
    func stopTerminatesFFmpeg() async throws {
        let env = try TestEnvironment()
        let server = try await NVRServer.start(env.configuration())
        let pid = try #require(try await env.ffmpegLaunches(expected: 1).keys.first)
        #expect(processIsAlive(pid))

        server.stop()

        #expect(!processIsAlive(pid))
    }

    @Test("같은 ffmpeg가 OSD가 박힌 장면을 1분마다 채널 폴더의 still.jpg(640×360)로 덮어쓴다")
    func stillImageOutput() async throws {
        let env = try TestEnvironment()
        let server = try await NVRServer.start(env.configuration())
        defer { server.stop() }

        let args = try #require(try await env.ffmpegLaunches(expected: 1).values.first)

        // 송출 영상과 같은 OSD를 거친 뒤 셋으로 나눈다. 정지 이미지는 켜자마자 한 장, 그 뒤 1분마다.
        let filter = try #require(args.value(after: "-filter_complex"))
        let osd = try #require(filter.range(of: "drawtext"))
        let split = try #require(filter.range(of: "split=3"))
        #expect(osd.lowerBound < split.lowerBound)
        #expect(filter.contains("fps=fps=1/60:round=up"))
        #expect(filter.contains("scale=640:360[still]"))
        // 정지 이미지 출력은 HLS 출력 뒤에 붙는다.
        let hlsOutput = try #require(args.firstIndex(of: env.hlsRoot.appendingPathComponent(
            "live/nvr-1/ch1/%v/index.m3u8").path))
        let still = Array(args[(hlsOutput + 1)...])
        #expect(still.value(after: "-map") == "[still]")
        #expect(still.value(after: "-c:v") == "mjpeg")
        // 프레임 스레딩이 이미지를 쥐고 있으면 끌 때까지 파일이 생기지 않는다.
        #expect(still.value(after: "-threads") == "1")
        #expect(still.value(after: "-f") == "image2")
        #expect(still.value(after: "-update") == "1")
        // 임시 파일에 쓴 뒤 이름을 바꿔, 반쯤 쓴 파일을 내주지 않는다.
        #expect(still.value(after: "-atomic_writing") == "1")
        #expect(still.last == env.hlsRoot.appendingPathComponent("live/nvr-1/ch1/still.jpg").path)
        // 다시 켤 때 still.jpg가 이미 있다. 덮어쓰기를 허락하지 않으면 ffmpeg가 묻지도 못하고(-nostdin) 끝난다.
        #expect(args.contains("-y"))
    }
}

extension Array where Element == String {
    func value(after flag: String) -> String? {
        guard let index = firstIndex(of: flag), index + 1 < count else { return nil }
        return self[index + 1]
    }
}
