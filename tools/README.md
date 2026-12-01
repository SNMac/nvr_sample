# 시연 도구(Mac mini)

같은 망의 Mac mini가 "영상을 내보내고, 최근 영상을 보관하고, 이벤트를 알리는 NVR" 역할을 맡는다. 시연과 개발에만 쓰고, 앱 화면 설계에는 넣지 않는다.

| 구성 | 내용 |
|---|---|
| 실시간 송출 | 채널별 ffmpeg 프로세스. `devices.json`에서 켜진 7채널(`nvr-1` 4개, `nvr-2` 3개), 1080p·480p. 최근 30분을 목록에 남긴다 |
| 지난 날 VOD | 미리 변환해 둔 HLS VOD. 7채널 × 지난 날 3곳 × 10분([ADR 0006](../docs/adr/0006-지난-날-vod도-mac-mini가-내보낸다.md)) |
| 영상 서버 | HLS 출력 폴더만 읽기 전용으로, GET만. Wi‑Fi IPv4 주소의 `8080` |
| 알림 발송 | APNs 키(.p8)로 ES256 서명한 JWT를 만들어 APNs 개발 환경(sandbox)에 HTTP/2로 요청 |
| 관리자 페이지 | 기본 HTML 페이지. `127.0.0.1:8081`. 원격 모드에서는 같은 Wi‑Fi에서도 열린다 |

## 구현

Swift로 만든 SwiftPM 실행 패키지 하나다(`tools/nvr/`, [ADR 0007](../docs/adr/0007-mac-mini-도구는-의존성-없는-swift.md)). 외부 패키지 없이 macOS 기본 프레임워크만 쓴다.

| 맡은 일 | 쓰는 것 |
|---|---|
| 영상 서버, 관리자 페이지 | Network.framework `NWListener` 위에 GET·POST만 처리하는 최소 HTTP |
| ffmpeg 프로세스 관리 | `Foundation.Process` |
| JWT 서명 | CryptoKit `P256.Signing.PrivateKey(pemRepresentation:)`. 서명의 `rawRepresentation`이 JWT의 ES256 형식이다. 헤더는 `alg`·`kid`(Key ID), 클레임은 `iss`(Team ID)·`iat`. 만든 토큰은 40분 동안 다시 쓴다(Apple 규칙: 20분보다 자주 바꾸지 않고, 60분 안에는 바꾼다). 설정을 저장하거나 APNs가 토큰이 만료·무효라고(403 `ExpiredProviderToken`·`InvalidProviderToken`) 답하면 다음 보내기에 새로 만든다 |
| APNs 요청 | `URLSession`(HTTP/2). 개발 환경 `api.sandbox.push.apple.com`에 `POST /3/device/<기기 토큰>`. 헤더는 `authorization: bearer <JWT>`, `apns-topic`(앱 번들 ID `com.snmac.nvrsample`, 도구 상수), `apns-push-type: alert`. 응답이 올 때까지(최대 10초) 기다려 관리자 페이지에 보여 준다 |

실행:

```sh
cd tools/nvr
swift run nvr                      # 관리자 페이지는 이 Mac에서만
swift run nvr --remote-admin       # 같은 Wi‑Fi의 휴대폰·PC에서도 관리자 페이지
swift run nvr --interface bridge100   # Wi‑Fi 인터페이스를 직접 고를 때(기본 en1. 인터넷 공유 중이면 bridge100)
swift run nvr make-vod             # 지난 날 VOD 변환(한 번만)
```

- 켜면 `devices.json`에서 켜진 채널(`online: true`, 7채널)의 송출을 바로 시작한다. 끄면(Ctrl‑C) ffmpeg도 모두 멈춘다.
- Ctrl‑C 처리가 돌지 못하고 끝나도(Xcode 정지 버튼, 크래시) ffmpeg를 남기지 않는다. 도구를 지켜보는 감시 셸이 도구가 사라지면 1초 안에 ffmpeg를 끝낸다. 그래도 남은 것은 다음에 켤 때 같은 출력 폴더에 쓰는 ffmpeg를 찾아 끝낸다. 두 ffmpeg가 같은 목록에 쓰면 목록이 꼬이기 때문이다.
- 터미널에 영상 서버 주소, 관리자 페이지 주소(원격 모드면 원격 관리자 페이지 주소 `http://<Wi‑Fi 주소>:8081/`도), 앱 실행 명령(`fvm flutter run --dart-define=NVR_HOST=<Wi‑Fi 주소>:8080`)을 찍는다. 관리자 페이지에도 앱 실행 명령을 보여 준다.
- 켤 때 검사해서 원인을 알려 주고 멈추는 것: ffmpeg가 없거나 drawtext 필터나 `hevc_videotoolbox` 인코더가 없음, `devices.json`이나 채널 짝 파일을 읽을 수 없음, 켜진 채널의 짝이 채널 짝 파일에 없음, 원본 파일이 없음, Wi‑Fi 인터페이스에 IPv4 주소가 없음, 포트가 쓰이고 있음.
- **Wi‑Fi 주소가 바뀌면:** 3초마다 인터페이스의 주소를 다시 읽는다. 바뀌면 영상 서버를 새 주소의 같은 포트로 다시 열고, 터미널과 관리자 페이지에 새 주소와 앱 실행 명령을 보여 준다. 주소가 사라지면 영상 서버를 닫고 그 사실을 알린 뒤, 주소가 생기면 다시 연다. 새 주소에 열지 못하면 3초마다 다시 해 본다. 원격 모드면 원격 관리자 페이지도 같은 방식으로 새 주소의 같은 포트로 다시 열고 터미널에 알린다. 주소가 사라지면 원격 관리자 페이지만 닫고 127.0.0.1의 관리자 페이지는 그대로 둔다. 허용 서브넷과 `Host` 허용 목록은 요청마다 인터페이스에서 읽으므로 새 주소를 바로 따른다.

테스트(Swift Testing):

```sh
cd tools/nvr
swift test                                          # 빠른 테스트. 가짜 ffmpeg로 도구를 프로세스 안에서 띄워 HTTP로만 확인한다
NVR_INTEGRATION=1 swift test --filter Integration   # 느린 통합 테스트. 진짜 ffmpeg로 testsrc를 몇 초 송출해 결과물을 확인한다
```

## 파일 위치

| 위치 | 내용 | 저장소 |
|---|---|---|
| `tools/media.json` | 채널(`deviceId`, 채널 번호)과 샘플 원본 파일의 짝, 원본의 출처 URL과 라이선스 | 커밋 |
| `assets/mock/devices.json`(앱) | 장치·채널 이름. 알림 문구, 관리자 페이지 채널 목록, 송출할 채널(`online: true`)의 원본 | 커밋 |
| `tools/secrets/config.json` | APNs Key ID, Team ID, .p8 경로, 기기 토큰. 관리자 페이지에서 입력하면 저장한다 | `.gitignore` |
| `../nvr-sample_fragments/`(저장소 옆 폴더) | `AuthKey_*.p8`, `media/`(샘플 원본), `hls/live/`, `hls/vod/` | 저장소 밖 |

## 샘플 영상

- Pexels·Pixabay처럼 무료 라이선스 영상에서 고르고, 모자라면 직접 촬영한다. 직접 찍을 때는 사람 얼굴을 알아볼 수 있게 찍지 않는다.
- 조건: 1080p 이상, CCTV처럼 고정된 시점, 10초 이상(길수록 반복 이음새가 덜 보인다), 채널마다 다른 영상.
- 받은 원본은 `media/original/`에 두고, ffmpeg로 1920×1080·30fps·음성과 데이터 스트림 없음(`-an -dn -sn`)·높은 화질(x264 CRF 18)로 한 번 맞춘 파일을 `media/`에 둔다. 송출, VOD, 정지 이미지는 모두 이 파일에서 시작한다. 원본마다 해상도(4K, 1440p)와 fps(23.976~30)가 달라 실시간 부하가 커지고 2초 조각이 어긋나는 것을 막는다.
- 고른 영상은 `tools/media.json`에 출처 URL과 라이선스를 적는다. 다른 컴퓨터에서도 이 파일로 원본을 다시 받는다.
- 장치 목록 정지 이미지는 실시간 송출이 만든다(「실시간 송출」).

## 실시간 송출

- `ffmpeg -re -stream_loop -1 -i <샘플> ...`로 샘플 영상을 실시간 속도로 반복 입력하고, 1080(4Mbps)·480(1Mbps) 2단계와 마스터 목록을 만든다. 키프레임은 2초마다 강제로 넣어 조각 경계와 맞춘다.
- 경로: `hls/live/<deviceId>/ch<번호>/master.m3u8`, 화질별 목록은 그 아래 `1080/index.m3u8`·`480/index.m3u8`(예: `nvr-1/ch1/master.m3u8`). 앱의 `devices.json` `live` URL과 맞춘다.
- 목록에는 최근 30분의 조각을 남긴다(2초 조각 900개, `-hls_list_size 900`, `delete_segments`). 이 30분이 앱의 오늘 타임라인이다([ADR 0004](../docs/adr/0004-오늘-타임라인은-실시간-송출의-최근-30분.md)).
- `program_date_time`을 넣는다. 오늘 타임라인 이동과 4분할 녹화의 채널 간 시각 맞추기에 쓴다.
- 조각은 fMP4로 만든다([ADR 0003](../docs/adr/0003-녹화는-hls-조각을-받아-이어-붙인다.md)).
- **정지 이미지:** 같은 ffmpeg가 OSD가 박힌 장면을 채널 폴더의 `still.jpg`(640×360 JPEG)로 덮어쓴다. 송출을 켜자마자 한 장, 그 뒤 1분마다 한 장이다(`fps=fps=1/60:round=up`, `-update 1`. 기본 반올림이면 첫 장이 30초 뒤에야 나온다). mjpeg 인코더는 프레임 스레딩을 쓰면 이미지를 쥐고 있다가 ffmpeg가 끝날 때에야 내놓으므로 `-threads 1`로 인코딩한다. 앱이 반쯤 쓴 파일을 받지 않게 임시 파일에 쓴 뒤 이름을 바꾼다(`-atomic_writing 1`). 다시 켤 때 남아 있는 `still.jpg`를 덮어쓰도록 `-y`를 붙인다(없으면 ffmpeg가 곧바로 끝난다). 경로는 `hls/live/<deviceId>/ch<번호>/still.jpg`이고 앱의 `devices.json` `still` URL과 맞춘다. 영상 서버는 응답에 파일 수정 시각을 `Last-Modified`로, 캐시하지 말라는 `Cache-Control: no-cache`를 붙인다. 앱은 `Last-Modified`를 "기준" 시각으로 쓴다(기능명세 F-장치-02). 송출을 멈춰도 마지막 이미지는 남는다([ADR 0010](../docs/adr/0010-정지-이미지는-mac-mini가-내보낸다.md)).
- 영상 OSD로 송출 순간의 시각(`localtime`)을 오른쪽 위에 박는다([영상 소스](../docs/구현/영상-소스.md#구성)). 앱의 패널 시각(`program_date_time` 기준)과 0.5초 안으로 맞아야 하므로, 인코더가 프레임을 오래 쥐지 않게 한다(`-realtime 1 -bf 0`, [영상 소스 「실시간」](../docs/구현/영상-소스.md#실시간)).
- **인코더: 하드웨어 H.265 `hevc_videotoolbox`**(`-realtime 1 -bf 0 -profile:v main -tag:v hvc1 -g 60`, [ADR 0009](../docs/adr/0009-영상은-h265로-인코딩한다.md)). `hvc1` 태그여야 AVPlayer가 재생하고, GOP는 조각과 같은 2초다.
- **다시 켤 때:** 채널을 멈췄다 다시 켜거나 도구를 다시 켜도 목록을 이어 쓴다(`append_list`). 꺼져 있던 동안은 빈 시간이 되고, 그 자리에 `EXT-X-DISCONTINUITY`가 들어간다. ffmpeg는 목록을 처음 쓸 때도 맨 앞에 `EXT-X-DISCONTINUITY`를 하나 넣는다.
- **켤 때 정리:** 채널 폴더 안 마지막 조각(`.m4s`)이 30분보다 오래되었으면 그 채널 폴더를 지우고 새로 시작한다. 30분 안이면 이어 쓴다. 조각이 없는 폴더는 그대로 둔다.
- **멈출 때:** 목록 끝 표시(`EXT-X-ENDLIST`)를 넣지 않는다(`omit_endlist`). 실시간 목록이 녹화 영상처럼 보이지 않게 한다.

### 인코더 측정

Mac mini(M2 Pro 10코어), ffmpeg 9.0.2. 실제 샘플 7편을 송출 인자 그대로(1080 4Mbps + 480 1Mbps, OSD 포함) 7개 ffmpeg로 동시에 2분 30초가량 돌렸다. 2026-11-18에는 인코더 옵션만 바꿔 네 인코더를 쟀고(H.265는 `-tag:v hvc1`을 붙였다), 2026-11-20에는 고른 인코더에 정지 이미지 출력을 더한 지금의 송출 인자를 도구가 만드는 그대로 쟀다. CPU는 `top` 표본의 평균이다(코어 하나 = 100%). 2026-11-18의 측정 전 시스템 사용률은 약 11%였다. 하드웨어 인코더 둘은 GOP 2초(`-g 60`)로 다시 재도 결과가 같았다.

| 날짜 | 인코더 | ffmpeg 7개 합계 CPU | 시스템 사용률 | 실시간 속도 | 1080 평균 비트레이트 |
|---|---|---|---|---|---|
| 2026-11-18 | `libx264` `-preset veryfast -tune zerolatency` | 463%(4.6코어) | 74% | 따라감(160초에 조각 80개) | 3.9Mbps |
| 2026-11-18 | `h264_videotoolbox` `-realtime 1` | 90%(0.9코어) | 23~32% | 못 따라감(151초에 조각 51개, 약 0.68배. 채널마다 입력 지연 경고 약 160줄. 두 번 재도 같음) | 2.7Mbps |
| 2026-11-18 | `libx265` `-preset veryfast -tune zerolatency` | 468%(4.7코어) | 100% | 못 따라감(150초에 조각 21~26개, 약 0.3배) | 3.8Mbps |
| 2026-11-18 | `hevc_videotoolbox` `-realtime 1` | 132%(1.3코어) | 32% | 따라감(154초에 조각 78개) | 2.7Mbps |
| 2026-11-20 | `hevc_videotoolbox` `-realtime 1` + 정지 이미지(1분마다 640×360 JPEG) | 171%(1.7코어) | 37%(측정 전 17~35%) | 따라감(152초에 조각 75개, 정지 이미지 1·60·120초. 정지 이미지를 뺀 같은 인자 174%) | 2.6Mbps |

정지 이미지 출력은 CPU를 눈에 띄게 더하지 않는다(같은 날 정지 이미지를 뺀 같은 인자가 174%). 2026-11-20의 CPU가 2026-11-18의 132%보다 높은 것은 그날 다른 앱의 부하가 더 컸기 때문이다. 2026-11-20 측정에서 출력이 밀렸다는 경고(`past duration`)는 없었고, 입력을 잠깐 늦게 읽었다는 경고(`Resumed reading`)는 시작과 원본 반복 지점에서 7채널 합쳐 14줄 나왔을 뿐 쌓이지 않았다.

실시간보다 느리면 목록이 늦게 갱신되어 앱이 버퍼링하고 OSD 시각이 밀린다. 이 결과로 고른 인코더와 이유는 [ADR 0009](../docs/adr/0009-영상은-h265로-인코딩한다.md).

## 지난 날 VOD

- 샘플 원본을 ffmpeg로 미리 변환해 `hls/vod/`에 둔다. `swift run nvr make-vod`를 한 번 돌리면 채널 짝 파일(`tools/media.json`)의 채널 전부(7채널)를 구간마다 하나씩 차례로 변환하고 끝난다. 서버는 켜지 않는다. 변환과 실시간 송출이 CPU를 다투지 않도록 도구를 끈 상태에서 돌린다.
- 구간: 채널마다 어제 14:00, 3일 전 09:00, 5일 전 22:00부터 10분. 원본이 10분보다 짧으면 반복해 채운다(`-stream_loop -1`, `-t 600`).
- 경로: `hls/vod/<deviceId>/ch<번호>/d<며칠 전>-<시작 시각>/master.m3u8`(예: `nvr-1/ch2/d1-1400/master.m3u8`), 화질별 목록은 그 아래 `1080/index.m3u8`·`480/index.m3u8`. 앱의 `timeline.json` URL과 맞춘다.
- HLS 구성(화질 단계, 조각, 키프레임, 코덱)은 실시간과 같다([영상 소스 「구성」](../docs/구현/영상-소스.md#구성)). 미리 변환하므로 하드웨어 인코더 대신 같은 비트레이트에서 화질이 나은 `libx265 -preset slow`를 쓴다([ADR 0009](../docs/adr/0009-영상은-h265로-인코딩한다.md)). 키프레임은 IDR로 넣고 장면 전환 키프레임과 열린 GOP는 막아 조각마다 따로 재생된다(`-x265-params keyint=60:min-keyint=60:scenecut=0:open-gop=0`, `-forced-idr 1`).
- 목록은 끝이 있는 VOD 목록이다(`-hls_playlist_type vod`: `EXT-X-PLAYLIST-TYPE:VOD`, `EXT-X-ENDLIST`, 조각을 모두 남김). `program_date_time`은 넣지 않는다.
- OSD: 구간의 모의 시각을 박는다([영상 소스 「구성」](../docs/구현/영상-소스.md#구성)). 자리·모양은 실시간과 같고, 시각은 `%{pts:gmtime:<시작 초>:%T}`로 구간 시작 시각부터 흐르므로 원본을 반복해도 이어진다.
- 다시 돌리면 이전 결과를 덮어쓴다. 구간마다 폴더를 지우고 새로 만들므로 조각 수가 줄어도 옛 조각이 남지 않는다.
- 변환을 시작하기 전에 검사해서 원인을 알려 주고 멈추는 것: ffmpeg가 없거나 drawtext 필터나 `libx265` 인코더가 없음, 채널 짝 파일을 읽을 수 없음, 원본 파일이 하나라도 없음. 변환 중 ffmpeg가 실패하면 그 구간(예: `nvr-1 CH2 d1-1400`)과 종료 코드를 알리고 멈춘다.
- 진행: 터미널에 `변환 중: nvr-1 CH2 d1-1400 (5/21)`처럼 찍는다. 걸리는 시간: `slow`는 1080p testsrc를 두 화질로 함께 만들 때 영상 길이만큼 걸린다(약 1배속, 코어 약 6개). 실제 샘플은 testsrc보다 무거워 21구간 × 10분에 약 5시간 반 걸렸다(구간마다 15~19분, 2026-11-20 측정. Mac mini는 「인코더 측정」과 같다).
- 영상 서버는 VOD도 실시간과 같은 규칙(`Content-Type`, 폴더 밖 차단)으로 내준다. 실시간 목록에만 붙는 `Cache-Control: no-cache`와 멈춘 채널의 404는 VOD에 걸리지 않는다.
- 느린 통합 테스트는 testsrc를 6초 구간으로 두 번 변환해(`ultrafast`) 경로, 마스터 목록의 1080·480과 `CODECS="hvc1.…"`, fMP4 조각을 확인한다.

## 관리자 페이지

- **알림 보내기(`/notifications`):** 켜진 채널("장치 이름 · CH 번호 이름")을 고르고 알람 유형(모션 감지, 라인 크로스, 침입, 알람 입력) 버튼을 누르면 보낸다. 채널 목록과 알림 문구의 이름은 `devices.json`에서 읽는다. 알람 시각은 누른 순간이다. 페이로드 모양은 [기능명세 F-알람-05](../docs/spec/03-알림-알람.md). 고른 채널이 지워지지 않게 이 화면은 자동으로 새로 고치지 않는다.
  - APNs 응답을 같은 화면에 바로 표시한다. 성공이면 "보냈습니다: 침입 · 본사 1층 NVR · CH2 주차장 (APNs 200)", 거절이면 상태와 사유(예: "보내지 못했습니다: APNs 400 BadDeviceToken"), 닿지 못하면 "APNs에 연결하지 못했습니다: <오류>".
  - 보내지 않고 알려 주는 것: 설정이 비어 있음(빠진 항목만, 예: "설정이 비어 있어 보내지 않았습니다: Key ID, Team ID"), 기기 토큰이 16진수가 아님, 키 파일을 읽지 못함, 키 파일이 .p8(PEM) 형식이 아님.
- **실시간 송출:** 켜진 채널마다 "장치 이름 · CH 번호 이름"(예: 본사 1층 NVR · CH2 주차장), 상태, 정지·다시 시작 버튼. 앱의 연결 실패 → 재연결 시연에 쓴다(기능명세 F-공통-04). 페이지는 5초마다 새로 고친다.
  - 상태는 송출 중, 다시 띄우는 중, 멈춤, 멈춤(ffmpeg가 곧바로 끝나기를 되풀이함) 넷이다.
  - 정지하면 그 채널의 ffmpeg만 끝난다. 멈춘 채널의 실시간 목록(`.m3u8`)은 영상 서버가 404로 답해 앱이 "영상을 받을 수 없음"으로 구분한다. 조각 파일은 그대로 둔다. 앱에 미치는 영향은 [영상 소스 「실시간」](../docs/구현/영상-소스.md#실시간).
  - ffmpeg가 스스로 끝나면 3초 뒤 다시 띄운다. 띄운 지 10초 안에 끝나기를 3번 잇달아 되풀이하면 다시 띄우지 않고 멈춤으로 둔다. 관리자 페이지로 멈춘 채널은 다시 띄우지 않는다.
- **설정(`/settings`):** 기기 토큰 붙여 넣기(앱이 Xcode 콘솔에 찍은 값. `<>`와 공백은 지운다), APNs Key ID, Team ID, 키 파일 경로(저장소 밖 `nvr-sample_fragments/AuthKey_<Key ID>.p8`). 저장하면 `tools/secrets/config.json`(키 `deviceToken`·`keyId`·`teamId`·`keyPath`, 이 사용자만 읽기)에 쓰고, 도구를 켤 때 읽는다. 키 파일은 토큰을 만들 때 읽으므로 키를 바꿨으면 설정을 다시 저장한다.
- **앱 실행 명령:** 지금 Wi‑Fi 주소를 넣은 `fvm flutter run --dart-define=NVR_HOST=...` 명령.

## 준비물

- 유료 Apple Developer Program 계정(개인 계정), APNs 키(.p8), 앱의 Push Notifications 기능
- `ffmpeg-full`(Homebrew). 기본 `ffmpeg` 포뮬러는 freetype 없이 빌드되어 OSD에 쓰는 `drawtext` 필터가 없다. 실시간 송출의 `hevc_videotoolbox`와 VOD의 `libx265`도 `ffmpeg-full`에 들어 있다. `brew install ffmpeg-full && brew unlink ffmpeg && brew link --force ffmpeg-full`로 PATH의 ffmpeg를 바꾼다. 도구는 PATH의 ffmpeg를 쓰고, PATH에 없으면 `/opt/homebrew/bin`·`/usr/local/bin`에서 찾는다
- 저장 공간: 실시간 7채널 × 2화질 × 30분(약 8GB) + 지난 날 VOD 7채널 × 3구간 × 10분(약 8GB)

## 보안 원칙

회사망에 구멍을 내지 않기 위해 지킨다.

| 항목 | 원칙 |
|---|---|
| 외부 접근 | 포트포워딩, 공인 주소, UPnP를 쓰지 않는다. Mac mini는 회사 라우터 NAT 뒤의 사설 IPv4 주소만 갖고, 공인 IPv6 주소도 없다(2026-11-17 확인: 링크 로컬 `fe80::`만). 인터넷에서 Mac mini로 연결을 시작할 수 없다 |
| 리스너 주소 | 모든 주소(`0.0.0.0`, `::`)로 열지 않는다. 지정한 IPv4 주소에만 열도록 코드에 고정한다. IPv6로는 열지 않는다 |
| 영상 서버 | Wi‑Fi IPv4 주소에만 연다. HLS 출력 폴더(`hls/`)만, 읽기 전용, GET만. 경로의 `..`를 막는다. 내보내는 것은 샘플 영상뿐이다 |
| 관리자 페이지 | 기본은 127.0.0.1에만 연다. `--remote-admin`일 때만 Wi‑Fi IPv4 주소의 같은 포트에도 열고, 연결의 원격 주소가 Wi‑Fi 서브넷(인터페이스의 주소와 넷마스크)이나 127.0.0.1인 요청만 받는다(유선망, 다른 서브넷은 거절). 토큰이 없어 같은 Wi‑Fi의 누구나 쓸 수 있으므로 필요할 때만 켠다. `Host`가 `127.0.0.1`·`localhost`(원격 모드면 지금 Wi‑Fi 주소도)가 아닌 요청(DNS 리바인딩)과 `Origin`이 이 페이지가 아닌 POST(다른 사이트가 보낸 폼)는 거절한다 |
| APNs 키(.p8) | 유일한 비밀 정보. 저장소 밖(`nvr-sample_fragments/`)에 두고, `*.p8`을 `.gitignore`로 막는다. 유출 시 Apple 개발자 사이트에서 폐기한다 |
| 나가는 연결 | APNs로 나가는 HTTPS(443)뿐 |
| 실행 | 시연할 때만 직접 켜고 끈다. 부팅 시 자동 실행(launchd)은 등록하지 않는다. 오늘 타임라인에 영상이 쌓이도록 시연 몇 분 전에 켠다 |

**확인할 것:**
- 사내 담당자: 회사망에서 Mac mini 서버를 띄워도 되는지, 관리자 페이지를 회사 Wi‑Fi에 열어도 되는지(`--remote-admin`), 막힐 때 Mac mini 인터넷 공유로 별도 Wi‑Fi를 열어도 되는지
- 회사 Wi‑Fi의 AP 격리 여부. 아이폰이 Mac mini에 닿지 않으면 Mac mini 인터넷 공유(유선 인터넷을 Wi‑Fi로 공유)에 아이폰을 붙이고 `--interface bridge100`으로 켠다([ADR 0006](../docs/adr/0006-지난-날-vod도-mac-mini가-내보낸다.md))
