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
}

extension Array where Element == String {
    func value(after flag: String) -> String? {
        guard let index = firstIndex(of: flag), index + 1 < count else { return nil }
        return self[index + 1]
    }
}
