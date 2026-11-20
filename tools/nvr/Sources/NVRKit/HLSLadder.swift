import Foundation

/// 실시간 송출과 지난 날 VOD가 함께 쓰는 HLS 구성: OSD 시각의 모양, 화질 단계, 키프레임, fMP4 HLS 출력.
/// 값의 이유는 `docs/구현/영상-소스.md` 「구성」.
enum HLSLadder {
    /// 화질 단계 하나. 출력 폴더 이름(`1080`, `480`)과 HLS 목록 이름이 `name`이다.
    struct Variant {
        let name: String
        /// 평균·최대 비트레이트.
        let bitrate: String
        /// 비트레이트를 맞추는 버퍼(2초 분량).
        let bufferSize: String
        /// 원본(1920×1080)에서 줄이는 크기. nil이면 원본 크기 그대로.
        let scale: String?
    }

    static let variants = [
        Variant(name: "1080", bitrate: "4M", bufferSize: "8M", scale: nil),
        Variant(name: "480", bitrate: "1M", bufferSize: "2M", scale: "854:480"),
    ]

    static var variantNames: [String] { variants.map(\.name) }

    /// OSD를 박은 장면을 화질 단계마다 나누는 필터 그래프. 출력 이름은 `[v<화질 이름>]`이다.
    /// - Parameters:
    ///   - clock: OSD에 찍는 시각(drawtext `text`). 예: `%{localtime\:%T}`
    ///   - branches: 같은 장면을 더 받는 갈래(`split` 출력 이름, 그 뒤 필터). 화질 단계 뒤에 붙는다.
    static func filter(clock: String, branches: [(label: String, chain: String)] = []) -> String {
        // 오른쪽 위에 시각(시:분:초). 왼쪽 위는 앱이 채널 이름을 얹으므로 비운다.
        let osd = [
            "fontfile=/System/Library/Fonts/Menlo.ttc",
            "text='\(clock)'",
            "x=w-tw-32", "y=32",
            "fontsize=48", "fontcolor=white",
            "box=1", "boxcolor=black@0.5", "boxborderw=8",
        ].joined(separator: ":")
        let outputs = variants.map { $0.scale == nil ? "[v\($0.name)]" : "[v\($0.name)in]" }
            + branches.map { "[\($0.label)]" }
        let scales = variants.compactMap { variant in
            variant.scale.map { "[v\(variant.name)in]scale=\($0)[v\(variant.name)]" }
        }
        return (["[0:v]drawtext=\(osd),split=\(outputs.count)\(outputs.joined())"]
            + scales
            + branches.map { "[\($0.label)]\($0.chain)" })
            .joined(separator: ";")
    }

    /// 화질 단계 출력을 차례로 고른다.
    static var mapArguments: [String] {
        variants.flatMap { ["-map", "[v\($0.name)]"] }
    }

    /// 화질 단계마다 비트레이트.
    static var rateArguments: [String] {
        variants.enumerated().flatMap { index, variant in
            [
                "-b:v:\(index)", variant.bitrate,
                "-maxrate:v:\(index)", variant.bitrate,
                "-bufsize:v:\(index)", variant.bufferSize,
            ]
        }
    }

    /// 키프레임을 2초마다 강제로 넣어 조각 경계와 맞춘다. GOP도 2초로 둔다(원본은 30fps로 맞춰 둔다).
    static let keyframeArguments = ["-force_key_frames", "expr:gte(t,n_forced*2)", "-g", "60"]

    /// 2초 fMP4 조각의 HLS. 이 뒤에 목록 규칙(보관 개수, 플래그)을 붙이고 `outputArguments`로 끝낸다.
    static let hlsArguments = ["-f", "hls", "-hls_time", "2", "-hls_segment_type", "fmp4"]

    /// 조각·화질별 목록·마스터 목록의 경로. 마지막 인자가 HLS 출력이다.
    static func outputArguments(_ outputDirectory: URL) -> [String] {
        let out = outputDirectory.path
        let streamMap = variants.enumerated().map { "v:\($0.offset),name:\($0.element.name)" }.joined(separator: " ")
        return [
            "-hls_segment_filename", "\(out)/%v/seg_%d.m4s",
            "-master_pl_name", "master.m3u8",
            "-var_stream_map", streamMap,
            "\(out)/%v/index.m3u8",
        ]
    }
}
