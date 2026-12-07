# Mac mini 도구는 외부 의존성 없는 Swift로 만든다

Mac mini 도구(`tools/nvr/`)는 SwiftPM 실행 패키지 하나로, 외부 패키지 없이 macOS 기본 프레임워크만 쓴다: 영상 서버와 관리자 페이지는 Network.framework `NWListener` 위의 최소 HTTP, JWT 서명은 CryptoKit, APNs 요청은 `URLSession`(HTTP/2), ffmpeg 관리는 `Process`. 앱 네이티브 코드(AVPlayer, 알림 채널)와 같은 언어라 직접 읽고 고치기 쉽고, APNs 쪽(.p8 PEM 읽기, ES256 서명, HTTP/2)은 Swift가 오히려 간단해서다.

## Considered Options

- **Node(내장 모듈만):** `http`, `http2`, `crypto`, `child_process`로 파일 하나에 모두 들어가고 빌드도 없어 코드가 가장 짧다. 앱과 다른 언어라 택하지 않았다.
- **Swift + Hummingbird 같은 서버 프레임워크:** HTTP 처리를 직접 짜지 않아도 되지만 swift-nio 등 패키지 십수 개가 따라오고 첫 빌드가 몇 분 걸린다.
- **Python:** 표준 라이브러리에 HTTP/2와 ES256이 없어 외부 패키지가 필요하다.

## Consequences

- HTTP 처리(요청 줄 해석, 경로 정규화와 `..` 차단, HLS `Content-Type`·`Cache-Control`)를 직접 짠다. GET·POST만 받는 최소 구현으로 한정한다.
- Swift 6의 엄격한 동시성 검사를 서버·프로세스 코드에서 맞춰야 한다.
