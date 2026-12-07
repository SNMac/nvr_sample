# CLAUDE.md

TRUEN 인턴 평가 Project 3의 NVR 샘플 앱이다. Flutter로 화면을 그리고, 영상 재생은 iOS 네이티브(AVPlayer)가 맡는다. iOS 전용이며 최소 iOS 15다. 문서와 화면 문구는 한국어로 쓴다.

## 먼저 읽을 문서

작업에 해당하는 문서를 읽고 시작한다. 같은 내용을 두 문서에 쓰지 않으므로, 각 문서가 맡은 것은 그 문서에서만 찾는다.

| 문서 | 맡은 것 | 읽는 때 |
|---|---|---|
| `GLOSSARY.md` | 용어. 화면 문구와 코드 이름이 따른다 | 문구·이름을 정할 때마다 |
| `docs/spec/` | 화면·기능별 동작 계약과 완료 기준(F-번호), 모의 데이터 모양 | 기능을 구현하거나 확인할 때. `00-공통.md`부터 |
| `docs/design/tokens.md` | 색·글자·간격 값, 조작 규칙(오버레이, 타임라인, 배지) | 화면을 그릴 때 |
| `docs/adr/` | 구조 결정의 이유 | 결정을 바꾸고 싶을 때 |
| `README.md` | 범위: 실제로 동작하는 것, 모의 데이터, 만들지 않는 것 | 기능을 더하거나 뺄지 판단할 때 |
| `docs/구현/` | 기술 방식: `영상-소스.md`(HLS 구성, 시각 → 재생 위치), `녹화.md`, `플랫폼-채널.md`(Flutter↔Native 채널, 최소 iOS·API 표), `측정.md`, `서버-앱-계약.md`(Mac mini 도구와 앱이 만나는 곳의 지도) | 그 영역을 구현할 때 |
| `tools/README.md` | 시연용 Mac mini 도구(실시간 송출, 관리자 페이지, APNs 발송, 보안 원칙) | `tools/`를 만들 때 |

과제 진행 관리(시연 시나리오, 정하지 않은 것 목록, 진행 상황)는 저장소 밖 Obsidian 볼트의 구현 계획에 있다: `/Users/snmac/Library/Mobile Documents/iCloud~md~obsidian/Documents/Truen Vault/인턴평가-NVR 샘플앱/Project3. NVR 샘플앱 구현/NVR 샘플 앱 구현 계획.md`. 시연할 때 알아 둘 것은 같은 폴더의 `NVR 샘플 앱 시연 메모.md`에 있다.

## 화면 설계(Figma)

- Figma를 읽고 고칠 때는 figwright를 먼저 쓴다. figwright로 할 수 없는 일에만 공식 Figma 도구(`plugin:figma`)를 쓴다.
- 파일 'NVR 샘플 앱 화면 설계'(fileKey `aU9CzNLwA6WpgULDU2H1Fg`). '화면' 페이지에 화면 31개(프레임 이름은 `PLY-03 지난 영상 4분할` 같은 화면 코드, 규칙은 `docs/spec/00-공통.md`), '설계' 페이지에 토큰 변수와 컴포넌트가 있다.
- 화면별 Figma 노드 id는 `docs/spec/` 각 파일의 화면 표에 있다. 치수·색·글자는 그 노드에서 읽는다(figwright `get_design_context`). 스크린샷으로 값을 재지 않는다.
- Figma 컴포넌트는 안쪽 여백이 있어 틀 사이 숫자와 보이는 간격이 다르다. tokens.md가 "보이는 간격"으로 정한 값은 그대로 맞춘다.
- iOS가 그리는 요소(상태 바, 권한 창, 알림)는 Figma에서 iOS 27 키트로 그렸다. 앱에서 따로 만들지 않는다.

## 구현 원칙

- **화면 UI는 Flutter로 그린다.** 네이티브는 영상 재생 영역(재생, 스냅샷, 녹화, 연결 시간 측정)과 Flutter로 할 수 없는 일(APNs 알림 콜백)에만 쓴다. iOS 네이티브 UI 컴포넌트를 끼우는 방식은 쓰지 않는다.
- Cupertino 위젯은 `cupertino_ui` 패키지(flutter.dev)를 쓴다. 풀다운 메뉴는 `CupertinoMenuAnchor`다.
- Flutter↔Native는 플레이어 채널과 알림 채널 두 갈래다(`docs/구현/플랫폼-채널.md`). 4분할은 플레이어 ID로 채널을 구분한다.
- 실제 장비나 별도 서버가 필요한 기능은 화면도 만들지 않는다(`README.md` 「만들지 않는 것」).

## 명령

Flutter 3.50.0으로 만든 프로젝트다. 전역 `flutter`(3.47.9)는 pubspec의 Dart ≥3.14 조건을 맞추지 못하므로 fvm으로 실행한다.

```sh
fvm flutter pub get
fvm flutter analyze
fvm flutter test
xcodebuild test -workspace ios/Runner.xcworkspace -scheme Runner -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5'   # RunnerTests(Swift Testing). iPhone 17 Pro는 iOS 26.5 런타임에만 있어 OS를 빼면 기기를 못 찾는다
fvm flutter run -d <기기 id> --dart-define=NVR_HOST=<Mac mini Wi‑Fi 주소>:8080   # 기기 목록: fvm flutter devices
```

Mac mini 도구(`tools/nvr/`, Swift)는 `cd tools/nvr && swift run nvr`로 켠다. 옵션과 파일 위치는 `tools/README.md`.


Dart·Flutter 코드를 바꾼 뒤에는 실행 중인 앱에 hot reload 또는 hot restart를 한다. 네이티브(Swift) 코드를 바꿨으면 앱을 다시 빌드한다.

## 문서를 고칠 때

- 결정이 바뀌면 맡은 문서 하나를 고친다: 동작은 `docs/spec/`, 값과 조작 규칙은 tokens.md, 기술 방식은 `docs/구현/`, 범위는 README.md, 새 용어는 GLOSSARY.md. 이유가 남을 만한 구조 결정이면 `docs/adr/`에 새 번호로 쓴다.
- 문서에는 지금 상태만 적는다. 이전 값은 남기지 않는다(이유는 ADR에).
- 작업을 마치면 볼트 구현 계획의 진행 상황을 지금 상태로 고치고(지난 기록은 쌓지 않는다), 정한 미정 사항은 그 목록에서 지운다.
- 시연할 때 알아 둘 것(기술 원리, 시연 전 준비, 시연 중 참고할 숫자나 동작)이 생기면 볼트의 시연 메모에 넣는다.
- 볼트의 구현 계획과 시연 메모는 사람이 읽는 문서다. 명사형으로 끝나는 짧은 불릿으로 쓰고, 한 불릿에 여러 문장을 잇지 않는다.
- 파일 이름은 NFC로 저장한다(한글 자모가 분리된 NFD 이름은 Obsidian 링크가 깨진다).

## 건드리지 않는 것

- `.obsidian/`: 사용자의 Obsidian 설정이다.
- APNs 키(`*.p8`)와 `tools/**/secrets/`: 저장소에 두지 않는다(ADR 0002, `.gitignore`).

## Git

회사 Git Flow 규칙 중 개발 흐름만 쓴다. 공용 브랜치 `develop`에서 작업 브랜치를 만들고, 끝나면 rebase한 뒤 리뷰를 거쳐 `develop`으로 병합하고, 병합한 작업 브랜치는 지운다. 이 앱은 배포하지 않으므로 배포에 딸린 것(`master`·`release`·`bugfix`·`hotfix` 브랜치, 버저닝, 태깅)은 쓰지 않는다.

- 원격은 `SNMac/nvr_sample`이다. 커밋은 묻지 않고 해도 된다. push는 사용자의 승인을 받고 한다.
- **`develop`**: 기본 브랜치이자 통합 브랜치. 작업 브랜치는 모두 여기서 나와 여기로 들어간다.
- **`main`**: 큰 단위가 끝났을 때(예: Mac mini 서버 코드 완성) 사용자가 `develop`을 병합한다. 작업 브랜치를 `main`에서 만들거나 `main`으로 병합하지 않는다.
- **작업 브랜치**: `develop`에서 `feature/#{이슈 번호}_{기능명}_snmac`으로 만든다. 기능명은 짧은 영어 kebab-case다(예: `feature/#12_live-hls-ch1_snmac`). 이슈가 없으면 번호 없이 `feature/{기능명}_snmac`이다. 기능 추가가 아닌 수정·문서 작업도 이 형식을 쓴다. zsh에서는 `#`이 glob 문자가 될 수 있어 브랜치 이름을 따옴표로 감싼다.
- **병합**:
  1. `develop`을 pull하고 작업 브랜치를 `develop`으로 rebase한 뒤 `git push -f`
  2. `develop`으로 GitHub PR을 연다. 작업 브랜치의 병합은 모두 PR로 한다. 리뷰어가 없으므로 `/mattpocock-skills:code-review`로 검토한 뒤 직접 병합한다(merge commit). 기본 제공 `/code-review`가 아니다
  3. 병합 후 작업 브랜치를 로컬과 원격에서 지운다
- **develop에 바로 넣기**: 사용자가 develop에 바로 넣으라고 하면 작업 브랜치와 PR 없이 `develop`에 바로 커밋한다. 이미 만든 작업 브랜치에 커밋이 없으면 지운다. 커밋 메시지 규칙은 같다. 이슈를 닫는 작업이면 커밋 메시지 본문에 `Closes #번호`를 쓴다. push는 사용자의 승인을 받고 한다.
- **티켓과 PR**: 티켓(GitHub 이슈) 하나에 작업 브랜치 하나, PR 하나가 기본이다. PR 본문에 `Closes #번호`를 써서 병합하면 이슈가 닫히게 한다.
  - PR 하나가 여러 티켓을 닫아도 된다. 묶는 티켓은 차단 관계로 이어져 있거나 같은 부분을 고치는 작은 티켓이어야 한다. PR 본문에 티켓마다 `Closes #번호`를 쓰고, 각 티켓의 완료 기준을 체크한다.
  - 한 스펙의 `ready-for-agent` 티켓을 `/mattpocock-skills:implement-spec`으로 한꺼번에 구현할 때는 차단 관계가 없는 티켓도 PR 하나로 묶는다. 작업 브랜치 하나(`feature/#{스펙 이슈 번호}_{기능명}_snmac`)를 그 스킬의 integration branch로 쓰고, 구현 서브에이전트의 worktree 브랜치는 PR 없이 여기에 로컬로 병합한다. 구현 서브에이전트는 보고하기 전에 자기 브랜치를 integration branch 끝으로 rebase하고(스킬의 "integration branch 끝을 merge" 단계를 이것으로 바꾼다), integration branch에는 `--no-ff`로 병합한다. 그래야 티켓마다 병합 거품 하나가 차례로 쌓인다. 다음에 시작할 티켓은 integration branch에 병합된 티켓으로 정한다(GitHub의 차단 수는 PR을 병합해야 줄어든다). 끝의 리뷰는 `/mattpocock-skills:code-review` 한 번이다.
  - 사람 티켓(`ready-for-human`)은 저장소에 남길 것이 없으면 PR 없이 이슈만 닫는다. 결과가 저장소에 들어가야 하면 그 결과를 쓰는 티켓의 PR에 함께 넣는다.
  - 이슈·PR 본문과 댓글은 내용으로 끝낸다. 도구가 덧붙이는 생성 표시 줄(`🤖 Generated with Claude Code`)은 넣지 않는다.
- **커밋 메시지**: `<type>(<범위>): <한국어 요약>`
  - type: `feat`(기능), `fix`(버그), `docs`(문서), `style`(포매팅), `refactor`(동작 변화 없는 구조 개선), `test`(테스트), `chore`(패키지 등 기타)
  - 범위: 앱은 `iOS`, Mac mini 도구는 `tools`. 문서만 바꾸면 범위 없이 `docs: ...`
  - GitHub 이슈에 딸린 커밋은 type과 상관없이 요약 앞에 `#번호 - `를 적는다: `fix(tools): #4 - 정지 중 다시 시작해도 ffmpeg가 겹치지 않게 함`. `fix`는 늘 이슈 번호를 적는다. 이슈가 없는 커밋은 번호 없이 요약만 쓴다
  - 예: `feat(tools): #3 - 채널별 라이브 HLS 송출`, `docs: ADR 0006 VOD를 Mac mini에서 내보냄`

## Agent skills

### Issue tracker

이슈와 스펙은 이 저장소의 GitHub Issues에 둔다(`gh` CLI). `docs/agents/issue-tracker.md` 참고.

### Triage labels

기본 다섯 역할 이름을 라벨 문자열로 그대로 쓴다(`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). `docs/agents/triage-labels.md` 참고.

### Domain docs

단일 컨텍스트: 루트 `GLOSSARY.md`와 `docs/adr/`. `docs/agents/domain.md` 참고.
