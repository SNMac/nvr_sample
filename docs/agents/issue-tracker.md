# 이슈 트래커: GitHub

이 저장소의 이슈와 스펙은 GitHub Issues에 둔다. 모든 작업은 `gh` CLI로 한다.

## 사용법

- **이슈 만들기**: `gh issue create --title "..." --body "..."`. 여러 줄 본문은 heredoc으로 넘긴다.
- **이슈 읽기**: `gh issue view <번호> --json number,title,body,labels,comments`
- **이슈 목록**: `gh issue list --state open --json number,title,body,labels,comments --jq '[.[] | {number, title, body, labels: [.labels[].name], comments: [.comments[].body]}]'`. 필요하면 `--label`, `--state`로 거른다.
- **하위 이슈로 묶기**: `gh issue create --parent <부모> ...`, 또는 만든 뒤 `gh issue edit <부모> --add-sub-issue <자식>`(`gh` 2.94 이상). 하위 이슈를 쓸 수 없으면 자식 본문 맨 위에 `Part of #<부모>`를 쓴다.
- **댓글**: `gh issue comment <번호> --body "..."`
- **라벨 붙이기·떼기**: `gh issue edit <번호> --add-label "..."` / `--remove-label "..."`
- **닫기**: `gh issue close <번호> --comment "..."`

저장소는 `git remote -v`로 정해진다. 클론 안에서 실행하면 `gh`가 알아서 찾는다.

## PR을 요청 창구로 쓰는지

**PRs as a request surface: no.** _(외부 PR을 기능 요청으로 다루려면 `yes`로 바꾼다. `/triage`가 이 값을 읽는다.)_

`yes`이면 PR도 이슈와 같은 라벨·상태로 다루고, `gh pr` 명령을 쓴다.

- **PR 읽기**: `gh pr view <번호> --comments`, 변경 내용은 `gh pr diff <번호>`
- **분류할 외부 PR 목록**: `gh api --paginate 'repos/{owner}/{repo}/pulls?state=open' --jq '.[] | select(.author_association | IN("OWNER","MEMBER","COLLABORATOR") | not) | {number, title, author: .user.login, author_association, labels: [.labels[].name]}'`
- **댓글·라벨·닫기**: `gh pr comment`, `gh pr edit --add-label`/`--remove-label`, `gh pr close`

GitHub는 이슈와 PR이 번호를 함께 쓰므로 `#42`는 둘 중 무엇이든 될 수 있다. `gh pr view 42`로 먼저 보고, 없으면 `gh issue view 42`로 본다.

## 스킬이 "이슈 트래커에 올리라"고 할 때

GitHub 이슈를 만든다.

## 스킬이 "해당 티켓을 가져오라"고 할 때

위 **이슈 읽기**대로 읽는다.

## Wayfinding

`/wayfinder`가 쓴다. **지도**는 이슈 하나이고, 그 **자식** 이슈가 티켓이다.

- **지도**: `wayfinder:map` 라벨을 붙인 이슈 하나. 본문은 Notes / Decisions-so-far / Fog. `gh issue create --label wayfinder:map`
- **자식 티켓**: 지도의 GitHub 하위 이슈로 연결한다(위 **하위 이슈로 묶기**). 하위 이슈를 쓸 수 없으면 지도 본문의 작업 목록에 넣고 자식 본문 맨 위에 `Part of #<지도>`를 쓴다. 라벨은 `wayfinder:<유형>`(`research`/`prototype`/`grilling`/`task`). 맡으면 작업자를 담당자로 지정한다.
- **차단 관계**: GitHub 기본 기능인 **issue dependencies**로 나타낸다. `gh api --method POST repos/<owner>/<repo>/issues/<자식>/dependencies/blocked_by -F issue_id=<차단 이슈 db-id>`. `<차단 이슈 db-id>`는 숫자 **database id**다(`gh api repos/<owner>/<repo>/issues/<n> --jq .id`. `#번호`나 `node_id`가 아니다). 열린 차단 이슈 수는 `issue_dependencies_summary.blocked_by`에 나온다. dependencies를 쓸 수 없으면 자식 본문 맨 위에 `Blocked by: #<n>, #<n>` 줄을 쓴다. 차단 이슈가 모두 닫히면 풀린다.
- **지금 할 수 있는 티켓 찾기**: 지도의 열린 자식(`gh issue list --state open`, 지도의 하위 이슈나 작업 목록 범위)에서 열린 차단 이슈가 있거나(`issue_dependencies_summary.blocked_by > 0`, 또는 `Blocked by` 줄의 이슈가 열려 있음) 담당자가 있는 것을 뺀다. 지도 순서상 첫 번째를 고른다.
- **맡기**: 세션의 첫 쓰기로 `gh issue edit <n> --add-assignee @me`
- **끝내기**: `gh issue comment <n> --body "<답>"`, 이어서 `gh issue close <n>`, 그다음 지도의 Decisions-so-far에 요지와 링크를 덧붙인다.
