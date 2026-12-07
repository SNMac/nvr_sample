# 지난 날 VOD도 Mac mini가 내보낸다

지난 날 타임라인의 HLS VOD는 GitHub Pages가 아니라 Mac mini 영상 서버가 실시간 송출과 함께 같은 망 HTTP로 내보낸다. GitHub Pages는 사이트 하나가 1GB를 넘을 수 없어 7채널 VOD를 담으려면 비트레이트를 실시간보다 낮추고 구간을 1분 안팎으로 줄여야 했고, private 저장소에서 Pages를 쓰려면 유료 요금제나 VOD 전용 공개 저장소가 필요했다. Mac mini에 닿지 않으면 실시간, 오늘 타임라인, 알림 → 알람 상세가 이미 모두 안 되므로, GitHub Pages가 살려 주는 것은 지난 날 타임라인 하나뿐이라 그 대가를 치를 이유가 작았다.

## Consequences

- VOD는 실시간과 같은 화질 단계(1080 4Mbps, 480 1Mbps)로 만들고, 구간을 지난 날 3곳 × 10분으로 넉넉히 둔다. Mac mini 저장 공간을 약 8GB 더 쓴다.
- 로컬 네트워크 권한을 끄면 실시간뿐 아니라 타임라인도 연결 실패(PLY-02-S4)가 된다.
- 앱의 영상 주소는 모두 Mac mini를 가리킨다. 앱은 실행할 때 `--dart-define=NVR_HOST`로 Mac mini 주소를 받는다.
- 회사 Wi‑Fi가 AP 격리 등으로 아이폰과 Mac mini를 막으면, 다른 호스팅이 아니라 Mac mini 인터넷 공유로 별도 Wi‑Fi를 열어 대비한다. APNs로 나가는 인터넷은 유선으로 유지된다.
