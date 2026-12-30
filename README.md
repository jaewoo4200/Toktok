# 톡톡 (Toktok)

수정키를 두 번 두드려 앱·파일·명령을 찾아 열고, 파일을 끄는 도중 수정키를 한 번 두드려 형식을 바꾸는 개인용 macOS 런처다.
Alfred 5의 "찾아서 연다"와 Tangerine의 "잡아서 바꾼다"를 하나로 합쳤고, UI 는 macOS 26 의 Liquid Glass 로 만들었다.

![런처에 sin 45 를 쳐서 맨 위에 계산 결과 줄이 뜬 모습](docs/images/launcher-calculator.png)

> **비제휴 고지**: Alfred 는 Running with Crayons Ltd. 의 상표이고, Tangerine 은 해당 개발사의 상표다. 톡톡은 이들과 무관한 개인 프로젝트이며 두 앱의 코드·리소스를 쓰지 않는다.
> 이름이 비슷한 Tox 메신저 프로젝트의 TokTok 조직, 네이버 톡톡과도 관계가 없다.

## 톡톡이 하는 일

### 찾아서 연다

⌥ 를 두 번 두드리면 화면 위쪽에 유리 패널이 열린다. 찾을 것을 치고 ↩ 를 누른다.

- **앱과 파일**: 앱은 한글 이름·초성으로도 찾고, 한영 자판을 잘못 두고 친 글자도 알아본다. 파일은 이름, 내용, Finder 태그로 찾는다. 예: `open 보고서`
- **계산기와 웹 검색**: 수식을 치면 결과가, 검색 키워드를 앞에 붙이면 그 사이트의 검색 줄이 나온다. 예: `sin 45`, `g liquid glass`
- **연락처와 북마크**: 연락처는 이름·초성·전화번호로, Safari·Chrome 북마크는 제목·주소로 찾는다. 예: `call 이름`, `bm 검색어`
- **클립보드 기록과 스니펫**: 복사했던 글·이미지·파일이나 자주 쓰는 글을 골라 쓰던 앱에 붙여넣는다. 예: `clip 검색어`, `snip 검색어`
- **시스템 명령**: 앱 종료, 디스크 추출, 볼륨 조절, 잠자기 방지, 터미널 명령을 실행한다. 예: `quit 앱`, `vol 50`
- **Alfred 워크플로**: 이미 설치한 워크플로를 설정에서 켜면 같은 키워드로 실행한다. 지원 범위는 [Alfred 워크플로 호환](#alfred-워크플로-호환)에 있다.

![런처에 g liquid glass 를 쳐서 구글 웹 검색 줄이 뜬 모습](docs/images/launcher-web-search.png)

### 잡아서 바꾼다

파일을 끄는 도중 수정키를 한 번 톡 눌렀다 떼면 커서 자리에 휠이 뜬다. 원하는 칸 위에 파일을 놓으면 실행된다.

- **⇧ 탭 → 변환**: 이미지, PDF, 문서, 슬라이드, 표, 영상, 오디오, 자막, 압축 파일의 형식을 바꾼다. 예: HEIC → JPG
- **⌘ 탭 → 도구**: 압축, 크기 줄이기, 자르기, 회전, 배경 제거, PDF 합치기·나누기 등을 한다. 예: PDF 여러 개를 하나로
- **⌃ 탭 → 액션**: 열기, 경로 복사, AirDrop, 폴더에 복사·이동, 다른 창 위에 띄워 두기 등을 한다. 예: 띄워 두기

변환과 도구는 원본을 덮어쓰지 않는다. 결과는 새 파일로 만들고, 이름이 겹치면 "이름 2.ext" 처럼 번호를 붙인다.
휠에는 끌고 있는 파일에 맞는 항목만 나온다. 일부 형식은 ffmpeg, LibreOffice 같은 외부 도구가 있어야 한다 ([변환 지원 표](#변환-지원-표)).

![이미지 파일을 끄는 중 커서 자리에 뜬 변환 휠: 이미지로 변환, PDF로 변환](docs/images/wheel-convert.png)

![이미지 파일을 끄는 중 커서 자리에 뜬 도구 휠: 압축, 크기 줄이기, 자르기, 회전, 배경 제거, 메타데이터 지우기, QR 코드 읽기](docs/images/wheel-tools.png)

## 이렇게 쓴다

| 입력 | 일어나는 일 |
|---|---|
| `sin 45` | 0.7071… 이 맨 위에 나온다. ↩ 로 복사 |
| `g 검색어` | 구글에서 검색한다. 네이버는 `n`, 네이버 사전은 `nt` |
| `clip` | 클립보드 기록을 최신순으로 보인다. ↩ 로 직전 앱에 붙여넣기 |
| `caf 1h` | 한 시간 동안 Mac 이 잠들지 않게 한다. `caf off` 로 끄기 |
| `open 이름` | 모든 유형의 파일을 이름으로 찾는다. `in 검색어` 는 파일 내용에서 찾기 |
| `/` 또는 `~` | 그 폴더의 내용을 보인다. ↩ 로 하위 폴더에 들어가고 ⌘↑ 로 올라가기 |
| `define 단어` | 사전 뜻을 보인다. ↩ 로 사전 앱에서 보기 |
| `>명령` | 터미널에서 명령을 실행한다 |
| `설정` | 톡톡 설정 창을 여는 줄이 나온다 |
| `?` | 도움말 주제를 보인다. `?keywords` 는 키워드 전부, `?hotkeys` 는 단축키 |

결과를 고른 채 → 를 누르면 그 항목에 할 수 있는 다른 액션이 나온다. 파일이면 휠의 변환·도구·액션도 여기에 있다.
키워드는 `?` 로 찾아보고, 대부분 설정 창에서 바꾸거나 끌 수 있다.

![런처에 ? 를 쳐서 도움말 주제 세 줄이 뜬 모습](docs/images/launcher-help.png)

유리 스타일과 색조, 글자 대비, 표시 줄 수는 설정 창의 "모양" 에서 고른다.

![유리 스타일과 색조, 글자 대비를 고르는 설정 창의 모양 섹션](docs/images/settings-appearance.png)

## 빠르게 시작하기

macOS 26 이상을 쓰는 Apple Silicon Mac, Xcode 27.1 이상, XcodeGen 이 필요하다. 서명에 쓸 Apple ID 로 Xcode 에 로그인해 둔다 ([요구 사항](#요구-사항)).

```bash
brew install xcodegen
cp Local.xcconfig.example Local.xcconfig   # DEVELOPMENT_TEAM 에 자기 팀 ID 를 적는다
zsh tools/install.sh                       # Release 빌드 → /Applications/Toktok.app 설치 → 실행
```

1. 처음 실행하면 시작 안내 창이 열린다. **손쉬운 사용** 을 허용해야 더블 탭, 붙여넣기, 드래그 휠이 동작한다.
2. 파일 및 폴더, 연락처 권한은 해당 검색을 처음 할 때 묻는다. 거부하면 그 검색 결과만 빠진다 ([처음 실행할 때](#처음-실행할-때)).
3. **⌥ 를 두 번** 두드려 패널을 연다. 다른 수정키나 키 조합으로 바꾸려면 설정 창 > 일반 > 호출 단축키 로 간다.

개발용 Debug 빌드는 [빌드와 실행](#빌드와-실행), 설치 옵션은 [설치](#설치-매일-쓰는-톡톡)에 있다.

## 지금 상태

현재 버전은 0.4.0 이고, 혼자 쓰려고 만드는 개인 프로젝트다. 앱을 개인 인증서로 서명하므로 미리 빌드한 앱은 배포하지 않는다. 쓰려면 소스에서 직접 빌드한다.

## 상세

여기부터는 기능별 동작과 제약을 적은 상세 기록이다.

- 준비와 설치: [요구 사항](#요구-사항) · [빌드와 실행](#빌드와-실행) · [설치](#설치-매일-쓰는-톡톡) · [처음 실행할 때](#처음-실행할-때)
- 기능: [지금 되는 것](#지금-되는-것-v040--alfred-기본-기능) · [설정 창](#설정-창) · [스니펫 자동 확장](#스니펫-자동-확장-쓰는-법)
- Alfred: [워크플로 호환](#alfred-워크플로-호환) · [워크플로 핫키](#워크플로-핫키-쓰는-법) · [Alfred 에서 톡톡으로](#alfred-에서-톡톡으로)
- 드래그 휠: [쓰는 법](#드래그-휠-쓰는-법) · [변환 지원 표](#변환-지원-표) · [도구 목록](#도구-목록)
- 개발과 그 밖: [개발용 도구](#개발용-도구) · [폴더](#폴더) · [알려진 제약](#알려진-제약-v040) · [라이선스](#라이선스)

## 요구 사항

| 항목 | 값 |
|---|---|
| macOS | 26 (Tahoe) 이상, Apple Silicon |
| Xcode | 27.1 이상 (SDK macOS 27). `xcode-select` 가 Command Line Tools 를 가리키면 `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` 로 Xcode 를 지정한다 |
| XcodeGen | `brew install xcodegen` (`project.yml` → `Toktok.xcodeproj`, xcodeproj 는 git 에 없다) |
| 서명 | Apple Development 인증서 (Xcode 에 Apple ID 로그인). 팀 ID 는 git 이 추적하지 않는 `Local.xcconfig` 에 적는다: `cp Local.xcconfig.example Local.xcconfig` 후 `DEVELOPMENT_TEAM` 채우기. 없으면 서명 단계에서 실패한다 |
| 권한 | 손쉬운 사용(더블 탭·붙여넣기·드래그 휠), 파일 및 폴더, 연락처. 아래 "처음 실행할 때" |
| 선택 도구 | ffmpeg, pandoc, LibreOffice 등 변환 도구 (`zsh tools/install-converters.sh --dry-run` 으로 설치 명령 확인), 한글 문서용 rhwp ([설치 방법](#한글-문서-hwphwpx)) |

## 지금 되는 것 (v0.4.0 + Alfred 기본 기능)

| 기능 | 상태 |
|---|---|
| F-01 수정키 더블 탭 호출 (기본 ⌥⌥, 설정에서 ⌘⌥⌃⇧ 선택). 판정 기본값은 Alfred 의 동작을 참고해 정했다(눌림→눌림 0.26 s 미만, 첫 탭을 0.3 s 넘게 누르면 무효, 두 번째 눌림 즉시 발동). 탭 사이에 다른 키가 눌리면 무효. 설정 > 호출 단축키 > 호출 방식에서 **키 조합 핫키**(기본 ⌥Space, Alfred 기본값)만 또는 더블 탭과 둘 다로도 연다 (열린 채 다시 누르면 닫힘) | 구현. 손쉬운 사용 권한 필요. 핫키는 전역 입력을 맡은 인스턴스만 등록 |
| F-02 포커스를 뺏지 않는 유리 패널 (마우스가 있는 화면 상단) | 구현 |
| F-03 앱·환경설정 패널 검색 (한글 이름, 초성, 한영 오타 보정) | 구현 |
| F-04 파일/폴더 검색 (Spotlight, 기본은 폴더·이미지·텍스트·문서(pdf, 워드, 한글 hwp/hwpx, 파워포인트, 엑셀)). 빈 검색창에서 **스페이스** 또는 `open `을 치면 Alfred 의 "Open File…"처럼 모든 파일 유형을 찾는 파일 모드로 들어간다. **`'`** 로 시작하면 이름 어디든 부분 일치, **`in `** 은 파일 내용 검색(부제에 "내용 일치"). 한글은 붙여 쓴 이름 중간("머신러닝노트" 의 "머신", "전자회로" 의 "회로")도 찾는다. 결과에서 **⇧ 탭** 또는 **⌘Y**(⌘⇧I) 로 Quick Look 미리보기(↑↓ 로 따라감, 다시 누르거나 Esc 로 닫기). **`find `** 는 ↩ 가 Finder 에서 보기, **`tags `** 는 Finder 태그로 찾기(앱 검색 폴더의 태그 붙은 앱 포함, 태그·Spotlight 주석은 보통 검색에서도 찾는다), 검색어의 **`*`** 는 와일드카드(앱 검색에도) | 구현. 진단: [docs/file-search-diagnosis.md](docs/file-search-diagnosis.md) |
| 파일 시스템 탐색: **`/`** 나 **`~`** 로 시작하면 그 폴더 내용(정렬·폴더 먼저·숨김 파일은 설정 > 검색 범위). 폴더에서 ↩·**⌘↓** 들어가기(보통 결과의 폴더도 ⌘↓, 파일·앱에서는 예전처럼 맨 아래 줄), 입력이 `/` 로 끝날 때 ⌫ 또는 **⌘↑** 상위, ⇥ 경로 채우기, `.` 숨김 파일(macOS 숨김 플래그 항목은 이름을 치면 보임), 읽을 수 없는 폴더·잘린 목록은 안내 줄, **⌥⌘/** 또는 `previous` 를 쳐서 나오는 줄로 마지막 탐색 폴더. **파일 버퍼**: ⌥↑ 넣기·빼기, ⌥↓ 넣고 다음 줄, ⌥→ 버퍼 전체에 액션 목록, ⌥← 마지막 빼기, ⌥⌫ 비우기 | 구현 (2026-11-14) |
| F-05 랭킹 (정확 > 접두 > 단어 시작 > 퍼지, 앱 우선) + 학습 정렬(Alfred 의 동작을 참고한 규칙): 같은 질의로 고른 횟수 → 최근 7일 선택 횟수 → 매칭 순서, 질의당 고정 항목 1개(약/강), 31일 보존. 학습 기록 없는 파일·폴더는 같은 매칭 종류 안에서 최근 사용·수정 순 (앱 등 다른 항목의 자리는 그대로) | 구현 |
| F-06 액션 (↩ 열기, ⌘↩ Finder, ⌥↩ 경로 복사, ⌃↩ 친 글자를 첫 번째 Fallback 으로 웹 검색, → 액션 목록, ⌘1~9). ⌃↩ 웹 검색을 설정 창 > 검색 > 웹 검색 키워드 에서 끄면 ⌃↩ 는 파일을 터미널에서 연다. 결과가 떠 있을 때 **⌘/⌥/⌃ 를 누르고 있으면** 선택된 줄의 부제와 단축키가 그 키로 ↩ 했을 때 실행될 액션(예: "경로 복사 · 전체 경로")으로 바뀐다 (Alfred 와 같음, 종류별 매핑을 그대로 따름) | 구현 |
| 파일 추가 액션 (파일 결과의 → 액션 목록): **다음으로 열기 ›** 는 그 파일을 열 수 있는 앱을 골라 열고, **파일 복사** 는 경로가 아니라 파일 자체를 클립보드에 넣는다. **정보 가져오기** 는 Finder 정보 창을, **메일로 보내기** 는 파일을 첨부한 새 메일을 연다 | 구현. 단축키는 없다. 정보 가져오기는 한 번에 10개까지이고 Finder 자동화 권한이 필요하다. 폴더, 그리고 메일 작성을 Gmail 웹으로 정한 경우에는 메일로 보낼 수 없다 |
| 선택 항목 액션 핫키 (기본 **⌥⌘\\**): Finder 에서 고른 파일이나 다른 앱에서 고른 글자의 액션 목록을 런처에 바로 띄운다. 파일이 여럿이면 파일 버퍼에 담는다. 런처가 열려 있을 때 누르면 닫는다 | 구현. 기본으로 켜져 있고 설정 창 > 일반 > 호출 단축키 에서 바꾸거나 끈다. Finder 선택은 처음 한 번 자동화 권한을 묻고, 글자 선택은 손쉬운 사용 권한이 필요하다 |
| F-07 연락처 검색 (이름·초성·전화번호) + **연락처 카드**: 결과에서 ↩ 하면 Alfred 의 연락처 보기처럼 런처 안에 이름·사진과 이메일 → 전화 → 주소 → 생일 → URL → 소셜 묶음이 뜬다. ↑↓ 로 항목 선택, 글자를 치면 라벨·값으로 항목 걸러내기(숫자·초성도), ↩ 항목별 기본 동작(이메일 새 메일, 전화 복사 — 설정에서 전화 걸기로, 주소 지도 앱, URL 열기, 생일 복사), ⌥↩·⌘C 복사, ⌘L 큰 글자, ⌘↩ 연락처 앱, → 액션 목록(전화 걸기·문자·번호 복사·연락처 앱), Esc·빈 ⌫ 로 결과 목록 복귀(검색어 유지). 결과 줄에서는 ⌘↩ 문자 `sms:`, ⌥↩ 번호 복사, `call 이름`/`sms 이름` 은 바로 전화·문자. 설정 › 검색 › 연락처에서 결과 줄 ↩(카드·전화·문자·iMessage·번호 복사), 카드의 전화(복사·전화·문자·iMessage)·이메일·주소 ↩, 주소를 열 지도(Apple·Google·네이버·카카오), 직함·성 먼저·호칭 표시, 연락처를 열 앱을 고른다. → 액션 목록에 이메일 보내기·iMessage·워크플로로 보내기(Contact Action 트리거) | 구현. 연락처 권한은 첫 검색 때 요청, 거부하면 연락처만 빠짐. 카드 상세는 열 때 읽는다 (검색 색인에는 이름·번호만) |
| F-08 Caffeinate (`caf` 무기한, `caf 1h`, `caf 30m`, `caf 1h30m`, `caf off`, IOKit assertion, 만료 타이머, 메뉴 막대 커피잔 아이콘, 켜짐·만료 알림) + **조건부 모드**: `caf until 앱 이름`(실행 중인 앱 목록에서 고르기, `caf until` 만 치면 전부)·`caf until pid 123` → 그 프로세스가 끝나면 스스로 꺼지고 알림. 메뉴·설정 상태는 "켜짐 · Xcode 종료까지" | 구현. 프로세스는 2초마다 확인 |
| F-10 배터리 (`battery`·`bat`: 잔량·충전 상태·남은 시간, 최대 용량·사이클·온도. ↩ 시스템 설정 배터리, ⌘L 큰 글자) | 구현. IOKit 전원 정보라 권한 없음. 설정 창 > 기능 > 연동 기능에서 키워드 변경·끄기 |
| Music 미니 플레이어 (`music ` 공백까지: 지금 곡·재생/일시정지·다음·이전·무작위 앨범·볼륨 최대·중간, `music 글자` 로 곡·앨범·아티스트·재생목록 검색 ↩ 재생. `music` 만 치면 Music 앱이 맨 위에 그대로 있고 안내 줄 하나) + 보통 검색에서 `play`·`pause`·`next`·`back`·`previous`·`random`·`volmax`·`volmid` 를 한 낱말로 치면 명령 줄(키워드가 아니라 `next js` 같은 검색은 그대로) + 전역 핫키 ⌃⌘↓ 재생·일시정지 ⌃⌘→ 다음 ⌃⌘← 이전(기본 꺼짐), 미니 플레이어 핫키(선택, 녹화 중에는 톡톡 핫키를 잠시 풀고 겹침 경고) | 구현. Music 앱 AppleScript(osascript) — 처음 한 번 자동화 권한(톡톡 → 음악). 거부·Music 없음이면 안내 줄. 라이브러리는 Music 이 떠 있을 때만 읽고 30분 캐시. 앨범·아티스트 재생은 "톡톡 재생 대기열" 재생목록을 쓴다 |
| 이메일·iMessage (`email 이름\|주소` 주소마다 한 줄 ↩ 새 메일 — 기본 메일 앱 또는 Gmail 웹, `im 이름\|번호` ↩ iMessage). 맞는 연락처가 없으면 안내 줄 | 구현. 이름 검색은 연락처 색인을 같이 쓰고, 주소·번호를 그대로 친 줄은 연락처를 끄거나 권한이 없어도 나온다 |
| 1Password (`1p 이름`: 항목 제목·웹 주소로 찾기, 웹사이트 항목 ↩ 브라우저 ⌘↩ 1Password, 그 밖 ↩ 1Password) | 구현. 1Password CLI(`op`)가 있고 로그인돼 있을 때만, 목록만 읽고 비밀 값은 읽지 않는다. 10분 캐시 |
| F-55 사용자 정의 명령 (설정에서 키워드 → zsh·bash·AppleScript, `{query}` 치환(큰따옴표 안)·`$1`, 출력은 큰 글자·알림·클립보드(자르지 않음)·없음) | 구현. 실행 규칙(PATH·제한 시간·후손 종료)은 워크플로 스크립트와 같고 셸 출력은 1MB 에서 끊는다. 예약어(open·find·in)는 키워드로 등록하지 않는다. 인자는 입력 기록에 남기지 않는다 |
| F-09 웹 검색 (`n`/`na`/`ns` 네이버, `d`/`ds` 다음, `g`·`google` 구글, `nt` 네이버 사전, `namu` 나무위키, `dmap` 카카오맵, Alfred 기본 키워드 `wiki`·`youtube`·`maps`·`translate`·`images`·`lucky`·`gmail`·`drive`·`twitter`·`amazon`·`imdb`·`ebay`·`bing`·`duck` 등) + 결과 없을 때 Fallback (네이버·구글·다음) + 주소를 치면 바로 열기(`naver.com/abc` ↩) + URL 기록 | 구현. 설정 창에서 키워드·URL·켜기, 검색별 공백·인코딩·아이콘·OpenSearch 자동 찾기, Fallback 목록(끌어서 순서), URL 기록(보관 1주~1년, fn⌫ 하나씩 지우기). `{query}` 가 없는 검색은 그 주소를 여는 사이트 바로가기. 키워드만 치면(`nt`) 명령 항목 아래에 보통 검색 결과도 같이 나온다. 네 글자 이상 낱말 키워드(`maps`, `google`, `drive`)는 앱 이름과 겹치므로 뒤에 공백이나 검색어를 쳐야 웹 검색 줄이 나온다 |
| F-13 클립보드 기록 (뷰어 핫키 ⌥⌘C 한 번 또는 `clip`/`cb`/`clipboard` 로 최신순 — 핫키·키워드는 설정에서 바꾸고, 열린 채 핫키를 다시 누르면 닫힘. `clip 검색어` 로 내용·파일 이름·앱 이름 거르기. 텍스트(RTF 서식 보존)·이미지(PNG, 미리보기 아이콘)·파일. ↩ 직전 앱에 붙여넣기, ⌘↩ 복사만, ⌥↩ 서식 없이 붙여넣기, ⌘L 큰 글자(앞 3,000자. 전체는 ⌘Y Quick Look), ⌘Y·⇧ 짧게·→ 미리보기로 클립 전체 내용, 여러 줄이면 부제에 줄 수, 액션 목록에 삭제·전체 삭제. 보관 중인 기록 전체를 스크롤, 빈 뷰어 맨 위 '모든 스니펫' 줄, 텍스트 클립 ⌘S 로 새 스니펫, 메인 검색창 `clear` 로 최근 5분·15분·전체 지우기, ⌘C⌘C(설정에서 켬)로 선택한 텍스트를 직전 클립 뒤에 이어 붙이기(Purr 소리), ↩ 자동 붙여넣기를 끄면 ↩ 복사·⌘↩ 붙여넣기) | 구현. 0.5초마다 변경 확인. 비밀번호 관리자 표식(`org.nspasteboard.ConcealedType` 등)과 제외 앱(암호, 키체인, 1Password, Bitwarden …)은 기록 안 함. 같은 내용을 다시 복사하면 새로 쌓지 않고 맨 위로 올린다. 설정 창 > 클립보드 에서 종류별 기록, 개수(기본 500)·종류별 기간(텍스트·이미지·파일 각각 24시간~1년, 기본 30일)·최대 텍스트 크기(기본 2MB), 제외 앱 편집. 붙여넣기에는 손쉬운 사용 권한 필요(없으면 복사만 하고 안내) |
| F-40 액션 엔진 (`FileAction` 공통 인터페이스 + 분류, 수정키별 액션 다중 등록, 항목별 기본 액션) | 구현. 기존 `ItemAction` 호환 |
| F-30 드래그 휠: 파일 드래그 중 **⇧ 탭 → 변환**, **⌘ 탭 → 도구**, **⌃ 탭 → 액션** 휠이 커서 자리에 뜬다. 칸 위에 놓으면 실행, 밖에 놓거나 Esc 면 닫힘. 짧게 눌렀다 뗄 때 뜨고 드롭하거나 취소할 때까지 유지. 7개 이상이면 2단 링, 18개 넘으면 "더 보기" 쪽 넘김. 같은 항목이 런처 결과의 → 액션 목록에도 나온다 | 구현. 전역 입력을 맡은 인스턴스에서만 뜬다. 드래그 감지 실험은 [docs/drag-detection.md](docs/drag-detection.md) |
| F-31 변환 (⇧): Tangerine 공개 지원 목록 전체 범위. 이미지 JPG/PNG/WebP/HEIC/TIFF/AVIF/BMP(+PDF, SVG·RAW 입력), 오디오 MP3/M4A/WAV/FLAC/OGG/Opus/AIFF/WMA, 영상 MP4/MOV/MKV/WebM/AVI/WMV/GIF(+오디오 추출), PDF→DOCX/PAGES/PPTX/XLSX/JPG/PNG/EPUB/TXT/MD, 문서 DOCX/PAGES/ODT/RTF/HTML/MD/TXT/EPUB/PDF(RTFD·텍스트 클리핑·웹 아카이브 입력), 슬라이드 PPT/PPTX/Keynote/ODP→PDF/JPG/PNG, 표 XLSX/ODS/Numbers/CSV/TSV(+PDF, XLS 입력), 자막 SRT/VTT(+TXT), 압축 ZIP/TAR/TAR.GZ(RAR·7z 입력). 변환기 15종(내장 6 + 외부 9)과 경로 계획기가 형식마다 가장 좋은 경로를 고르고, 실패하면 다른 변환기로 다시 시도한다. 아래 [변환 지원 표](#변환-지원-표) | 구현. 원본은 그대로 두고 같은 폴더에 새 파일, 이름이 겹치면 "이름 2.ext" |
| F-32 도구 (⌘): 이미지·PDF·영상·오디오·문서·압축 도구 (아래 [도구 목록](#도구-목록)). 값이 필요한 도구는 작은 유리 시트로 받는다 (↩ 실행, Esc 취소) | 구현 |
| F-33 액션 (⌃): 열기, Finder 에서 보기, 경로 복사, 터미널에서 열기, 휴지통, AirDrop, 폴더에 복사…, 폴더로 이동…, 다음으로 열기 ›, 파일 복사, 정보 가져오기, 메일로 보내기, **띄워 두기**(파일을 항상 위에 뜨는 미리보기 창으로) | 구현. 띄워 두기는 한 번에 8개까지이고, 넘으면 앞의 8개만 띄우고 알린다 |
| 결과 무한 스크롤: 랭킹 결과를 최대 100개(설정 "결과 최대 수")까지 발행하고 패널은 "표시 줄 수"(기본 9)까지만 커진다. ↓↑/Tab, PageDown/PageUp, Home/End(⌘↑/⌘↓, 단 ⌘↓ 는 폴더에서 탐색 시작·⌘↑ 는 탐색 중 상위 폴더) 로 보이는 범위를 넘으면 따라 스크롤, 휠·트랙패드 스크롤 가능. ⌘1~9 는 목록의 1~9번째 | 구현 |
| 유리 모양 설정: 유리 스타일(일반/맑음), 색조 색·강도, 배경 어둡기(고정 글자색의 반대색 층: 밝은 글자에는 검정, 어두운 글자에는 흰색), 글자 대비(자동/밝은 글자/어두운 글자), 글자 그림자(글자 반대색 윤곽), 설정 창 "모양" 섹션의 밝은 배경·어두운 배경 미리보기. 자동은 진한 색조 → 색조 밝기, 맑음 → 밝은 고정 글자, 일반 + 다크 모드 → 밝은 고정 글자, 일반 + 라이트 모드 → 적응형(유리가 뒤 배경 밝기에 맞춰 글자를 뒤집는다. 라이트 모드 일반 유리는 어두운 배경 위에서 충분히 밝아지지 않아 어두운 고정 글자가 묻히기 때문). 고정 글자는 vibrancy(배경과 섞이는 계층 스타일) 대신 고정색이고, 어느 쪽이든 제목은 불투명, 부제·배지·단축키는 그 0.7~0.8 불투명도. 맑음을 고르면 배경 어둡기를 35% 이상으로 올리고 글자 그림자를 켠다 (그대로 일반으로 돌아오면 원래 값 복원). "다크 모드에는 다른 테마"를 켜면 라이트·다크 두 벌을 따로 정해 시스템 모양에 따라 바뀐다. 결과 오른쪽 ⌘1… 숫자 숨기기, 메뉴 막대 아이콘 숨기기(숨긴 뒤에는 런처 `settings`·⌘,·톡톡 다시 열기로 설정 창) | 구현 |
| 톡톡 설정 검색: "설정", "환경설정", "preferences" 로 설정 창, "호출", "단축키", "검색 범위", "모양", "투명", "통계" 등으로 해당 섹션 항목이 나오고 ↩ 로 그 섹션까지 스크롤·강조된 설정 창이 열린다 (Alfred 의 "Alfred Preferences" 결과와 같은 경험) | 구현 |
| F-54 사용 통계: 패널 호출(더블 탭/메뉴/훅), 검색(입력 묶음 단위), 액션(앱·파일·연락처·웹 검색·명령)별 일별 횟수를 `stats.json` 에 기록. 메뉴 막대 > "사용 통계…" 또는 설정 창에서 요약·최근 28일 적층 막대 그래프(Swift Charts)·카테고리 합계 표·"통계 복사" | 구현 |
| F-11 시스템 명령 (이름으로 찾기: 잠자기, 디스플레이 끄기, 화면 잠금, 화면 보호기, 재시작·시스템 종료·로그아웃, 휴지통 열기(`trash`)·비우기(`emptytrash`), 모든 앱 종료, 다크 모드 전환, 음소거, 볼륨 올리기·내리기(`volup`·`voldown`) / `quit 앱` ↩ 종료 ⌘↩ 강제 종료 / `forcequit 앱` ↩ 강제 종료 / `hide 앱` ↩ 가리기 ⌥↩ 나머지 모두 가리기 / `eject` 디스크 추출 / `vol 50`) | 구현. 명령마다 끄기·키워드 바꾸기·확인 창 여부를 설정에서 고른다 (기본 확인: 재시작·종료·로그아웃·휴지통 비우기·모든 앱 종료). 추출 범위(꺼낼 수 있는 볼륨/이동식만//Volumes 전부)와 제외 패턴(`*`, `[Bb]ackup`). 화면 잠금은 ⌃⌘Q 합성(손쉬운 사용), 다크 모드·휴지통 비우기는 처음 한 번 자동화 권한을 묻는다. 이 둘은 실행을 시작할 때 런처가 닫히고, 그 뒤의 실패는 알림으로 알린다 |
| F-12 계산기 (수식이면 맨 위에 결과, `=` 키워드로 항상 계산, 사칙연산·괄호·`^`·`%`·`!`·sqrt/sin/cos/log·asinh/acosh/atanh·rint/near·dtor/rtod 등, 삼각함수 각도는 기본이 도이고(`sin 45` = 0.7071, 설정에서 라디안) π 를 곱한 각도(`sin(pi/2)`, `2pi`)는 라디안, `45°`·`45도`·`45 deg`·`1.5 rad` 처럼 단위를 붙이면 그 단위, 단위에 따라 값이 달라지는 식은 결과 줄에 "도 기준 · 라디안 단위로는 …" 을 보임, `sin 2pi`·`sin pi/2` 는 손으로 쓰는 표기대로, `$ £ € ₩` 통화 기호와 수 뒤 "원" 은 무시, 식 끝에 `=` 를 치면 결과로 바뀌어 이어 계산, 천 단위 구분, ↩ 복사 ⌥↩ 구분 포함 ⌘↩ 수식과 함께) | 구현. 파서는 ToktokCore 직접 구현(NSExpression 미사용). 전화번호·날짜 모양 입력은 무시. 수식·키워드 명령 질의에서는 파일 검색을 건너뛰어 결과가 바로 끝난다 (`SearchPolicy`) |
| 큰 글자 (⌘L 또는 → 액션 목록 "크게 보기": 선택한 결과, 결과가 없으면 입력한 글자). 설정 > 모양 > 큰 글자에서 글꼴·글자색·배경(유리·단색)·배경색·정렬·페이드 인·배경 방식(글자 감싸기/화면 채우기), 워크플로 Large Type 출력도 같은 설정 | 구현. 아무 키·클릭으로 닫힘 |
| 사전 (`define 단어` 뜻 미리보기·뜻 번호별 줄, ↩ 사전 앱 `dict://`, ⌥↩ 뜻 복사 / `spell 단어` 철자 제안: 틀린 철자면 첫 제안이 맨 위, ↩ 복사 또는 설정에 따라 붙여넣기) | 구현. 사전 앱에서 켠 사전(한국어·영어)을 그 순서로 쓴다 (설정에 설치 사전 목록) |
| 브라우저 북마크 (Safari, Chrome 모든 프로필. 기본 검색에서 제목·주소, `bm` 키워드로 북마크만, ↩ 그 브라우저에서 열기, ⌥↩ 주소 복사) | 구현. 5분마다 다시 읽음. Safari 는 전체 디스크 접근 권한이 있어야 읽힌다 (`bm` 과 설정 창에 안내) |
| 스니펫 (설정 창에서 키워드·이름·내용 편집, 평문 또는 서식 있는 텍스트(RTF), 모음(아이콘·공통 접두/접미, 톡톡 JSON `.toktoksnippets` 로 내보내기·가져오기), 동적 자리 표시자 `{date}`·`{date:long}`·`{date:yyyy.MM.dd}`·`{date +1D}`·`{time -10m:short}`·`{isodate}`·`{clipboard:1}`·`{cursor}`·`{random:…}`·`{snippet:키워드}`·`.uppercase` 등 수식어, `snip` 또는 스니펫 키워드·스니펫 뷰어 핫키로 찾아 ↩ 붙여넣기 ⌥↩ 복사) + **전역 자동 확장**: 아무 앱에서나 접두 문자+키워드(기본 `;addr` 꼴)를 치면 그 자리에 내용이 들어간다 (아래 "스니펫 자동 확장 쓰는 법") | 구현. 붙여넣기는 ⌘V 합성(손쉬운 사용), 1초 뒤 원래 클립보드 복원(설정. 자동 확장은 글자·링크만 되돌린다). 자동 확장은 설정 창 > 스니펫 에서 켜야 하고, 비밀번호 입력(보안 입력)과 제외 앱에서는 동작하지 않는다. 스니펫마다 '자동 확장 허용'(여러 개 골라 한꺼번에), 문장 중간 확장(자동/항상/낱말 시작), 확장 소리(시스템 소리, 기본 끔), 느린 앱용 키 지연·클립보드 복원 시점 |
| 터미널 명령 (`>명령` → 터미널 또는 iTerm 새 창, 또는 사용자 AppleScript `on alfred_script(q)` 로 Warp·Ghostty 등) | 구현. 처음 한 번 자동화 권한을 묻는다. 실행을 시작할 때 런처가 닫히고, 그 뒤의 실패는 알림으로 알린다 |
| 기능 설정 (설정 창 "기능": 위 기능 각각 켜기/끄기와 키워드, 각도 단위, 터미널 앱 / "스니펫": 목록 편집) | 구현. 키워드는 쉼표로 여러 개, 기호 키워드(`>`, `=`)는 붙여 쓴다 |
| 도움말 (`?` 주제 목록, `?keywords` 등록된 키워드 전부, `?hotkeys` 단축키·워크플로 핫키, `?계산기` 처럼 기능 이름) | 구현. 키워드 줄 ↩ 는 그 키워드를 검색창에 넣고, 단축키·기능 줄 ↩ 는 그 설정을 연다 |
| Alfred 워크플로 호환 (설치된 워크플로를 같은 키워드로 실행, Hotkey 트리거를 전역 단축키로 등록. 아래 절 참고) | 구현. 설정 창에서 워크플로를 켜야 동작. 핫키 충돌(같은 조합 둘 이상, macOS·앱 단축키)은 설정 창에 표시되고 개별로 끌 수 있다 |
| 메뉴 막대 아이콘, 설정 창(섹션 ID 로 이동 가능), 로그인 시 실행, 시작 안내(권한 네 가지 상태·바로 가기, 호출 키), 앱 아이콘, `/Applications` 설치 스크립트 | 구현. 아래 "설치" 와 "Alfred 에서 톡톡으로" |

## Alfred 워크플로 호환

Alfred 에 설치한 워크플로(`info.plist`)를 그대로 읽어 같은 키워드로 실행한다. 톡톡은 워크플로 폴더의 파일을 읽기만 하고, Alfred 의 코드·리소스는 쓰지 않는다.

- **찾는 곳**: `~/Library/Application Support/Alfred/prefs.json` 의 `current` → `~/Documents/Alfred.alfredpreferences` → `~/Library/Application Support/Alfred/Alfred.alfredpreferences` 순으로 `workflows/` 폴더를 찾는다 (설정 창에서 직접 지정 가능). `.alfredworkflow` 파일은 설정 창 "설치…"로 `~/Library/Application Support/Toktok/Workflows/` 에 푼다.
- **보안**: 새로 발견된 워크플로는 꺼져 있다. 설정 창 > 워크플로 에서 체크해야 그 키워드가 검색창에 등록된다. Alfred 폴더의 파일은 읽기만 한다.
- **실행 환경**: 스크립트는 워크플로 폴더를 cwd 로, Alfred 와 같은 환경 변수(`alfred_workflow_bundleid`, `alfred_workflow_cache`, `alfred_workflow_data`, `alfred_workflow_name`, `alfred_workflow_uid`, `alfred_workflow_keyword`, `alfred_preferences`, `alfred_version` = 5.6.2 …)와 워크플로 변수·사용자 설정 변수를 넣어 `Process` 로 돈다. 캐시/데이터 폴더는 톡톡 자체 경로(`~/Library/Caches/Toktok/Workflow Data/<번들ID>`, `~/Library/Application Support/Toktok/Workflow Data/<번들ID>`)를 쓰고, Alfred 의 같은 폴더가 있으면 처음 한 번 복사한다. PATH 는 `/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin`. 제한 시간(기본 10초)을 넘기면 프로세스를 죽인다. 스크립트 필터는 Queue Mode 를 따른다: "Wait for previous"(Naver·Daum 등 대부분)는 입력이 바뀌어도 실행 중인 스크립트를 두고 끝난 뒤 최신 입력으로 한 번 더 돌리며 그 사이 앞 결과를 보여 주고, "Terminate previous" 는 죽인다. 첫 결과 전에는 `runningsubtext` 안내 줄(또는 직전 결과)을 먼저 보인다.
- **결과**: 스크립트 필터 출력은 JSON 과 구식 XML 모두 읽는다. `mods`(cmd/alt/ctrl/shift/fn 과 `cmd+alt` 같은 조합, 정확히 그 조합일 때만) 는 그 수정키+↩ 로 arg·부제를 바꿔 실행하고, `autocomplete` 는 **Tab** 으로 검색창에 채운다 (무효 항목은 ↩ 도 자동완성). `quicklookurl` 은 ⇧ 탭·⌘Y 로 미리본다 (웹 주소는 런처 아래 웹 미리보기 패널, 파일은 Quick Look). `type:file` 항목과 File Filter 결과는 파일로 다뤄 → 목록에 파일 액션이 나온다 (↩·수정키↩ 는 워크플로 연결이 먼저). `uid` 있는 항목은 자주 고른 것이 위로(`skipknowledge` 면 그대로), `rerun` 이 있으면 같은 질의가 보이는 동안 다시 돌리며 세션 `variables` 를 넘기고, `cache.seconds`/`loosereload` 를 따른다. 키워드만 치면 Alfred 처럼 안내 줄(title/subtext)을 보여주고 ↩/Tab 이 "키워드 " 를 채운다. 키워드 칸의 `a||b` 는 키워드 여럿이다.
- **키워드 일부 입력**: 키워드 일부(두 글자 이상, 예: `remi`, `batt`)만 쳐도, 키워드를 정확히 친 `na` 아래에도 그 글자로 시작하는 다른 키워드가 안내 줄로 나온다 (질의당 8개, 자주 고른 것 먼저, 같은 접두의 앱 아래). 안내 줄에서 ↩/Tab 은 "키워드 " 를 채운다 (인자 선택 Keyword 와 인자 없음 필터 포함). 인자 없는 Keyword 만 ↩ 로 바로 실행. withspace 꺼진 키워드는 공백 없이. 공백이 든 키워드와 예약어(`open`·`find`·`in`) 키워드는 안내 줄에 나오지 않는다 (withspace 꺼진 예약어 키워드는 나온다). 안내 줄이 뜨면 결과 없음 Fallback(웹 검색)은 나오지 않는다 (⌃↩ 웹 검색은 그대로).
- **아이콘**: 결과·안내 줄의 기본 아이콘은 입력 객체의 그림(워크플로 폴더의 `<객체 uid>.png`, Alfred 편집기에서 객체에 붙인 것), 없으면 워크플로 아이콘이다. 스크립트 필터 항목이 `icon` 을 주면 그것을 쓴다.
- **키워드 충돌**: 톡톡 내장 키워드(`caf`/`caff`, `n`/`na`/`ns`/`d`/`ds`/`nt`/`dmap`, `call`/`sms`)와 같은 키워드의 워크플로를 켜면 둘 다 결과를 낸다 (내장 항목이 먼저). 하나만 쓰려면 설정 창에서 웹 검색 키워드를 지우거나 워크플로를 끈다.

| Alfred 객체 | 지원 | 비고 |
|---|---|---|
| 입력 Keyword | ✅ | 인자 필수/선택/없음, 제목·부제의 `{query}` |
| 입력 Script Filter | ✅ | bash·zsh·python3·ruby·perl·php·osascript(AS/JS)·external script, `{query}` 치환(이스케이프 비트 적용)·argv("빈 인자를 nil 로" 반영), Queue Mode·queue delay, `runningsubtext`, "Alfred filters results"(60초 캐시 후 톡톡이 거름), `rerun`·`uid` 학습·`cache` |
| 입력 List Filter | ✅ | 고정 목록, `match`, `fixedorder`, "List Filter Images" 아이콘 |
| 입력 File Filter | ✅ | `mdfind` 로 필드(`{query}` 필드끼리 OR, 고정값 필드는 AND 조건 `[가정]`)·범위·종류·날짜 범위 검색, 정렬(학습·생성일·수정일)·결과 수 10–200. 주소록(`com.apple.addressbook.person`)은 연락처 데이터베이스를 이름으로 찾아 `…/AddressBook/Metadata/<id>.abcdp` 를 arg 로 넘긴다 (`call`/`sms`/`im` 워크플로) |
| 트리거 Hotkey | ✅ | 켠 워크플로의 핫키를 Carbon 전역 핫키로 등록해 연결된 체인을 실행. 인자: 없음 / 선택 텍스트(손쉬운 사용 API, 안 되면 ⌘C 합성 뒤 클립보드 복원) / 클립보드 / 찾기 보드 / 고정 텍스트. Related Apps(지정 앱이 앞에 있을 때만/없을 때만) 반영. Finder 가 앞이면 "선택" 은 고른 파일 경로. "Show Alfred" 핫키는 런처를 접두어+인자로(이어진 입력 객체면 그 객체로) 연다. 설정 창에서 조합을 정하거나 바꿀 수 있다. fn 조합과 ⌘·⌥·⌃ 없이 일반 키만 쓰는 조합은 등록하지 않는다 |
| 트리거 External Trigger | ✅ | `toktok://runtrigger/<번들ID>/<트리거ID>/?argument=…` 와 Call External Trigger 로 부른다. "URL 로 부를 수 있음"을 켠 트리거만 URL 로 돈다. `alfred://` 스킴은 Alfred 의 URL 을 가로채지 않게 등록하지 않는다 |
| 액션 Open URL | ✅ | `{query}`/`{var:x}` 퍼센트 인코딩, 브라우저 지정 |
| 액션 Run Script | ✅ | 출력이 다음 객체의 `{query}`. `{"alfredworkflow":{"arg","config","variables"}}` 형식(config 는 다음 객체 설정을 그 실행에 한해 덮어씀, arg 를 빼면 빈 query). 기본 순차 실행(concurrently 면 동시), 배열 인자는 argv 여러 개 |
| 액션 Run NSAppleScript | ✅ | `on alfred_script(q)` 핸들러를 osascript 로 호출. Automation 권한은 첫 실행 때 시스템이 묻는다 |
| 액션 Open File / Launch Apps·Files / Reveal in Finder | ✅ | |
| 액션 Browse in Alfred | ✅ | 런처에 그 폴더 경로를 채운다 |
| 액션 Terminal Command / Browse in Terminal / Default Web Search / System Command | ✅ | 설정한 터미널 앱, Google·YouTube 검색 코드(그 밖은 Google `[가정]`), 톡톡 내장 시스템 명령(위험한 명령은 확인 창) |
| 액션 뒤에 이어진 입력 객체 | ✅ | 런처에서 그 객체를 이어서 연다 (키워드가 없으면 `⤷` 표식 키워드). 앞 객체까지의 변수가 이어진다. 연결의 "Don't close" 는 실행 뒤 런처를 닫지 않는다 |
| 출력 Post Notification | ✅ | 알림 권한이 없으면 큰 글자 판을 3초 토스트로 대신 띄움 |
| 출력 Copy to Clipboard | ✅ | autopaste(⌘V 합성, 손쉬운 사용 권한 필요, `{cursor}` 자리로 캐럿 이동), transient(클립보드 기록에 남기지 않음), 동적 자리 표시자 전체(`{clipboard:N}`·`{date:형식}`·날짜 산술·`{random:…}`·`{snippet:키워드}`·`{const:alfred_*}`·변환자 `.uppercase` 등) |
| 출력 Write File / Play Sound / Speak / Dispatch Key Combo / Call External Trigger | ✅ | Write File 은 건너뜀·덮어쓰기·덧붙이기·앞에 붙이기를 설정대로 (빈 글은 쓰지 않음) |
| 출력 Large Type | ✅ | 유리 판. 아무 키·클릭으로 닫힘. 결과 항목의 `text.largetype`(없으면 arg)은 톡톡 공용 "크게 보기"(⌘L)가 보여준다 — 액션 목록에 큰 글자 항목이 하나만 나온다 |
| 유틸리티 Arg and Vars / Conditional / Filter / Delay / Junction | ✅ | Conditional·Filter 의 `matchmode` 숫자 배치는 `[가정]` (설치된 워크플로에 없어 실측 못함) |
| 유틸리티 Transform / Replace / Split Arg / Join Args / Random / Expression / JSON Configuration / File·Dialog Conditional / Hide·Show Alfred / Debug | ✅ | Expression 은 톡톡 계산기. 숫자 배치는 공개 워크플로 info.plist 표본으로 확인했고, 표본에 없던 일부 값은 `[가정]` |
| 트리거 Contact Action | ✅ | 연락처 결과의 → 액션 목록 "워크플로로 보내기" 에서 실행한다. 인자는 번호, 없으면 메일 주소, 이름 순. 객체 타입 이름은 `[가정]` |
| 그 밖의 객체 (Snippet·Universal Action·File Action·Fallback Search 트리거 등) | ✖ | `.unsupported` 로 읽고 설정 창에 "미지원 n" 표시, 실행 시 그 가지만 건너뜀 |

**설치된 워크플로 8개 확인 결과** (`swift tools/toktokctl.swift probe`): `caff`(XML, bash), `na 날씨`/`ds 맛집`/`nt 사과`/`nmap 강남역`(python3 + 네트워크, JSON), `battery`(XML), `http 404`(List Filter), `remind 내일 회의`·`daummapp 서울,부산`(Keyword) 모두 같은 키워드로 결과가 나온다.
Battery 워크플로의 `python -c`(python 2 문법)는 `python` 이 PATH 에 없어 `command not found` 가 나고 셀 그래프·배터리 나이가 비며, 요즘 macOS 의 `ioreg` 출력과도 맞지 않아 온도·수명 값이 깨진다 (Alfred 에서도 같다). "Call or SMS contact" 의 File Filter 는 연락처 데이터베이스로 찾는다 (연락처 권한 필요).

제약: `withspace=false` 키워드에 인자를 붙여 치면(`gfoo`) 그 키워드로 돈다. 수정키를 누르는 동안 `mods.icon` 으로 아이콘을 바꿔 보이는 것은 아직 없다. 워크플로 폴더는 감시해서 Alfred 쪽에서 워크플로를 설치·수정하면 1초 안에 다시 읽는다. 설정 창 워크플로 상세의 "디버그 로그" 를 켜면 객체별 입력·출력·stdout/stderr·변수를 "로그 보기…" 창에서 본다 (켜 둔 동안 `alfred_debug=1`). 다른 앱·셸에서 워크플로를 부르려면 `open 'toktok://runtrigger/<번들ID>/<트리거ID>/?argument=…'` 를 쓴다 (AppleScript `tell application … to run trigger` 는 없다). 핫키 `argument` 값의 해석(0 없음, 1 선택 텍스트, 3 고정 텍스트)은 공개 워크플로들의 info.plist 로 확인했고, 2 클립보드·4 찾기 보드와 `relatedAppsMode` 2 는 `[가정]` 이다.

### 워크플로 핫키 쓰는 법
1. 설정 창 > Alfred 워크플로 에서 워크플로를 켠다. 목록의 "핫키 n/m" 은 등록된 핫키 수 / 전체 핫키 수다. 지정한 앱이 앞에 올 때만 등록되는 핫키도 등록된 것으로 센다.
2. 워크플로를 고르면 핫키마다 조합(⌥⌘K 등)·인자 종류·상태가 보인다. 조합 칸을 눌러 새 조합을 녹화하면 톡톡 설정에만 저장된다 (info.plist 는 그대로, "기본값" 으로 Alfred 조합에 되돌림, Alfred 에서 키를 정하지 않은 핫키도 여기서 정한다). 체크를 끄면 그 핫키만 등록하지 않는다. "워크플로 핫키를 전역 단축키로 등록" 스위치로 전부 끌 수 있다. 관련 앱을 정한 핫키는 앞 앱이 조건에 맞을 때만 등록되므로, 설정 창을 보는 동안 상태가 회색 "지정한 앱이 앞에 있을 때만 등록" 이어도 정상이다. fn 조합과 ⌘·⌥·⌃ 없이 일반 키만 쓰는 조합(F1–F20·Help 는 예외)은 등록하지 않고 주황색으로 이유를 보인다.
3. 충돌 표시: 같은 조합의 핫키가 둘 이상이면 이름순으로 먼저 켠 워크플로 것만 동작하고 나머지는 "⚠︎ ‘X’ 와 같은 조합" 으로 나온다. 관련 앱으로 나눠 함께 눌릴 일이 없는 같은 조합은 충돌이 아니며 "앱별로 나뉨" 으로 보인다. ⌘Space(Spotlight), ⌃↑(Mission Control), ⌘Q 같은 macOS·앱 단축키와 겹치면 "⚠︎ … 단축키와 겹침" 으로 알려 준다 (등록은 하되 시스템이 먼저 가로채거나 그 앱의 단축키를 뺏는다). 톡톡 안에서 이미 등록된 조합이라 OS 가 거절하면 "등록 실패" 로 나온다. 다른 앱이 같은 조합을 쓰는지는 알 수 없어 표시하지 않는다.
4. 핫키를 누르면 Alfred 처럼 연결된 객체 체인이 돈다. "선택 텍스트" 인자는 손쉬운 사용 권한이 있어야 하고, 포커스 요소의 선택 텍스트를 읽지 못하는 앱에서는 ⌘C 를 합성해 받은 뒤 클립보드를 되돌린다 (선택이 비어 있다고 확인되면 ⌘C 를 보내지 않는다). Alfred 가 같은 핫키를 등록하고 있으면 둘 중 하나만 받으므로 Alfred 쪽을 끄거나 톡톡에서 그 핫키를 끈다.

## 설정 창

Alfred 처럼 왼쪽 사이드바(아이콘 + 이름, Liquid Glass)에서 페이지를 고르고 오른쪽에서 그 페이지만 본다. 긴 페이지는 그 안에서 스크롤한다.
창은 크기 조절이 되고(최소 720×520, 크기·위치 기억), 사이드바 폭은 180 으로 고정, 툴바는 없다.

| 페이지 | 내용 |
|---|---|
| 일반 | 호출 단축키(호출 방식·호출 핫키, 수정키, 간격·유예, 선택 항목 액션 핫키), 로그인 시 실행, 손쉬운 사용 권한 |
| 검색 | 검색 범위(앱 폴더, 홈 폴더, 추가 경로), 기본 결과 종류, 연락처, 웹 검색 키워드(켜기·세부 설정), Fallback 목록, URL 기록, 브라우저 북마크 |
| 기능 | 계산기·시스템 명령·큰 글자·사전·스니펫·터미널 켜기와 키워드, Caffeinate, 연동 기능(배터리·Music·이메일·iMessage·1Password·사용자 정의 명령) |
| 스니펫 / 클립보드 / 워크플로 / 드래그 휠 | 각 기능의 설정 (드래그 휠: 휠별 수정키, 탭 홀드 한도, JPEG 품질, PDF → 이미지 해상도, 변환 도구 설치 상태와 경로) |
| 모양 | 유리 스타일·색조·어둡기와 미리보기(다크 모드 테마 따로), 표시 줄 수, 결과 최대 수, ⌘ 숫자 표시, 창 너비, 메뉴 막대 아이콘, 큰 글자 |
| 사용 통계 | 통계 창과 같은 화면 (요약, 최근 28일 그래프, 종류별 합계, 복사·초기화) |
| 고급 | 검색 학습 데이터 초기화, 입력 기록(저장·5분 안에 다시 열면 마지막 입력 보이기·지우기), 로그 파일·데이터 폴더 열기, 개발 훅 상태 |

- **설정 검색**: 사이드바 맨 위 칸(⌘F)에 치면 페이지·섹션 이름, 검색어(한영 오타·초성 포함), 설명 글로 찾아 맨 위 결과를 바로 연다. ↓↑ 로 다른 결과, ↩ 로 다시 열기, Esc 로 지우기. 런처의 설정 검색(`설정`, `호출`, `모양` …)과 같은 항목을 쓴다.
- 런처에서 "톡톡 설정 › 연락처" 처럼 섹션 항목을 열면 그 섹션이 있는 페이지가 열리고 섹션까지 스크롤해 제목을 잠깐 강조한다.
- 메뉴 막대 > **설정…** 은 마지막으로 보던 페이지를 연다 (UserDefaults `settings.lastPage`).
- 섹션(`SettingsSection`)을 새로 만들면 `SettingsSection.page`(`Toktok/App/SettingsPage.swift`)에 들어갈 페이지를 적는다. 빠뜨리면 컴파일 오류가 난다.

## 빌드와 실행

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodegen generate
xcodebuild -project Toktok.xcodeproj -scheme Toktok -configuration Debug -derivedDataPath build -allowProvisioningUpdates build
open build/Build/Products/Debug/Toktok.app
```

순수 로직 테스트: `cd Packages/ToktokCore && swift test`

앱 테스트: `xcodebuild -project Toktok.xcodeproj -scheme ToktokTests -configuration Debug -derivedDataPath build test`. Toktok.app 을 host 로 띄우지만 데이터·캐시·로그는 임시 폴더(`ToktokTestHost-<pid>/`)에 쓰고, 전역 입력·클립보드 감시·개발 훅은 켜지 않는다.

### 설치 (매일 쓰는 톡톡)

```bash
zsh tools/install.sh                    # Release 빌드 → 실행 중인 톡톡 종료 → /Applications/Toktok.app 교체 → 실행
zsh tools/install.sh --bump             # 빌드 번호(CURRENT_PROJECT_VERSION) +1 후 설치
zsh tools/install.sh --version 0.5.0    # 표시 버전(MARKETING_VERSION) 지정. --no-launch, --dest <폴더> 도 있다
```

- Release 와 Debug 는 서명(Apple Development, `Local.xcconfig` 의 팀)과 번들 ID(`com.jaewoolee.toktok`)가 같다. 스크립트가 서명을 확인하고, 다르면 설치하지 않는다.
- 실행 중인 톡톡은 위치와 관계없이(개발용 Debug 빌드 포함) ⌘Q 와 같은 정상 종료로 끈다. 학습 기록·통계를 저장하고 끝난다. 응답이 없으면 SIGTERM (새 빌드는 이것도 정상 종료로 처리).
- 설정(UserDefaults `com.jaewoolee.toktok`), 학습·통계·클립보드 기록(`~/Library/Application Support/Toktok`), 워크플로 데이터는 앱 밖에 있어 그대로 이어진다.
- 개발용 분산 알림 훅(`toktokctl` 의 show/query/probe/snapshot/window/key/wheel, 파일 검색 진단 훅)은 **Debug 빌드에만** 들어 있다. 설치본에 `toktokctl` 을 보내도 반응하지 않는다.
- 톡톡이 둘 이상 떠 있으면 **먼저 뜬 쪽만** 전역 입력(더블 탭, 호출 핫키, 드래그 휠, 스니펫 자동 확장, 워크플로·클립보드·Music 핫키)과 클립보드 기록 감시를 맡는다. 나중에 뜬 쪽은 메뉴 막대로 열 수 있고 `clip` 검색도 되며, 먼저 뜬 쪽이 끝나면 이어받는다. 개발 빌드에서 이 기능들을 확인할 때는 설치본을 잠시 끄고, 끝나면 `open /Applications/Toktok.app`.
- `--bump`/`--version` 은 `project.yml` 을 고친다. 커밋은 직접 한다.

### 처음 실행할 때

설치본을 처음 실행하면 **시작 안내** 창이 한 번 저절로 열린다 (나중에는 메뉴 막대 톡톡 > **시작 안내…**, 또는 설정 창 > 일반 > 시스템). 권한 네 가지의 상태가 초록색/주황색으로 보이고, 각 줄의 버튼이 아직 묻지 않은 권한은 요청 창을 띄우고 나머지는 시스템 설정의 해당 패널을 연다. 시스템 설정에서 바꾸고 돌아오면 상태가 바로 바뀐다. 꺼진 필수 권한이 있으면 메뉴 항목이 "시작 안내… (꺼진 권한 n개)" 로 보인다.

| 권한 | 쓰는 곳 | 없으면 |
|---|---|---|
| 손쉬운 사용 | 수정키 더블 탭, 붙여넣기(⌘V 합성), 드래그 휠 | 메뉴 막대 > 톡톡 열기 로만 연다. 앱은 실행 때마다 요청 창을 띄운다 |
| 파일 및 폴더 (데스크탑·문서·다운로드) | 파일 검색 (Spotlight 는 앱이 읽을 수 있는 곳만 돌려준다) | 그 폴더의 파일이 검색에서 빠진다. 첫 파일 검색 때 요청 |
| 연락처 | 연락처 검색, 전화·문자 | 연락처만 빠진다. 처음 이름을 검색할 때(2글자 이상) 요청 |
| 전체 디스크 접근 (선택) | Safari 북마크 | Chrome 북마크만 나온다. 요청 창이 없으므로 시스템 설정에서 직접 켠다 (목록에 없으면 + 로 `/Applications/Toktok.app` 추가) |
| 알림 (선택, 시작 안내에는 없음) | 잠자기 방지 켜짐·만료 알림, 워크플로 Post Notification·오류 알림 | 잠자기 방지 알림은 보내지 않고, 워크플로 알림은 큰 글자 판 3초로 대신한다. 첫 `caf` 또는 첫 워크플로 알림 때 요청. 잠자기 방지 알림만 끄려면 설정 창 > 기능 > Caffeinate 의 토글 |

**설치 위치가 바뀌어도 권한은 그대로다 (실측 2026-10-22).** 개발용 Debug 빌드(`build/Build/Products/Debug/Toktok.app`, 손쉬운 사용·폴더·연락처 허용 상태)를 쓰다가 `zsh tools/install.sh` 로 `/Applications/Toktok.app` 에 설치하자, 새 위치의 Release 앱이 요청 창 없이 손쉬운 사용·파일 및 폴더·연락처 모두 "허용됨" 으로 시작했다 (전체 디스크 접근은 원래 꺼져 있었고 그대로). 다시 설치해도 같다. 다른 워크트리 경로의 Debug 빌드도 같은 결과였다. 시스템이 앱을 경로가 아니라 번들 ID 와 서명 인증서로 식별하기 때문이다. 확인 방법: 설치 스크립트가 마지막에 권한 상태를 보여 주고, 앱은 시작할 때마다 `~/Library/Logs/Toktok/toktok.log` 에 `launch: … path=… ax=granted folders=granted contacts=granted fda=…` 한 줄을 남긴다.

권한이 풀린 것처럼 보이면 (인증서를 바꿨거나 ad-hoc 서명으로 빌드한 경우):
1. 메뉴 막대 톡톡 > **시작 안내…** 에서 주황색 줄의 "시스템 설정 열기" 를 누른다.
2. 손쉬운 사용 목록에 톡톡이 있는데 켜도 동작하지 않으면 그 줄을 − 로 지우고, 톡톡을 다시 실행해 새로 뜨는 줄을 켠다 (켜고 나면 몇 초 안에 더블 탭이 동작한다, 재실행 불필요).
3. 파일 및 폴더 는 목록에서 톡톡을 펼쳐 데스크탑·문서·다운로드를 켠다. 연락처도 같은 화면의 연락처 패널에서 켠다.
4. 그래도 안 되면 `tccutil reset All com.jaewoolee.toktok` 로 톡톡의 권한 기록을 지우고 톡톡을 다시 실행해 처음부터 허용한다.

그 밖에:
- Alfred 가 ⌘ 더블 탭을 쓰고 있으므로 톡톡의 기본 트리거는 **⌥ 더블 탭**이다. 시작 안내 창이나 설정 창 > 호출 단축키 에서 바꾼다. Alfred 를 대신하려면 아래 "Alfred 에서 톡톡으로" 를 따른다.
- 서명은 Xcode 에 로그인한 Apple ID 의 Apple Development 인증서를 쓴다 (`Local.xcconfig` 의 `DEVELOPMENT_TEAM`, 위 "요구 사항"). 다른 Mac 에서 빌드하려면 그 Mac 의 Xcode 에 Apple ID 로 로그인하고 자기 팀 ID 를 적는다. (`tools/make-dev-cert.sh` 는 Apple ID 없이 자체 서명 인증서로 같은 효과를 내는 대안이다.)
- 앱 아이콘은 `swift tools/make-app-icon.swift` 가 Core Graphics 로 그려 `Toktok/Resources/Assets.xcassets/AppIcon.appiconset` 에 쓴다 (두 번 두드린 자리를 뜻하는 원 두 개와 물결 고리).

## Alfred 에서 톡톡으로

Alfred 는 지우지 않고 호출 키와 자동 실행만 내려놓는다. 언제든 되돌릴 수 있다.

1. **설치**: `zsh tools/install.sh`. 시작 안내 창에서 손쉬운 사용·파일 및 폴더·연락처가 초록색인지 본다 (전체 디스크 접근은 Safari 북마크를 쓸 때만).
2. **톡톡 호출 키를 ⌘ 더블 탭으로**: 시작 안내 창 > 호출 > ⌘, 또는 설정 창 > 호출 단축키 > 수정키 ⌘. 눌림 간격·뗌 유예 기본값(0.26 s / 0.30 s)은 Alfred 의 동작에 맞춘 값이라 손맛이 비슷하다. ⌘ 는 도구 휠 키이기도 해서, 파일을 끄는 중에는 ⌘ 더블 탭으로 런처가 열리지 않는다. 휠 키는 설정 창 > 드래그 휠 에서 바꾼다.
3. **Alfred 의 호출 키 비우기**: Alfred Preferences(메뉴 막대 Alfred 아이콘의 메뉴, 또는 Alfred 창이 떠 있을 때 ⌘,) > General > **Alfred Hotkey** 칸을 눌러 쓰지 않는 조합(예: ⌃⌥⌘Space)을 누른다. 그대로 두면 ⌘ 더블 탭에 Alfred 와 톡톡이 같이 열린다 (톡톡 시작 안내 창이 Alfred 가 실행 중이고 둘 다 ⌘ 이면 경고한다).
4. **Alfred 를 로그인 항목에서 빼기**: Alfred Preferences > General > Startup 의 **Launch Alfred at login** 체크 해제, 또는 시스템 설정 > 일반 > 로그인 항목 및 확장 프로그램 > "로그인 시 열기" 에서 Alfred 5 를 고르고 −. 지금 떠 있는 Alfred 는 메뉴 막대 Alfred 아이콘의 메뉴에서 종료한다.
5. **톡톡을 로그인 시 실행**: 메뉴 막대 톡톡 > **로그인 시 실행** (또는 시작 안내 창). 반드시 `/Applications` 의 설치본에서 켠다 — 켠 앱의 위치가 로그인 항목으로 등록된다.
6. **권한 상태 확인 위치**: 메뉴 막대 톡톡 > 시작 안내…, 설정 창 > 일반 > 시스템. 시스템 쪽은 시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용 / 파일 및 폴더 / 연락처 / 전체 디스크 접근.
7. **워크플로 켜기**: 설정 창 > Alfred 워크플로 (시작 안내 창의 "설정에서 켜기"). Alfred 폴더의 워크플로를 그대로 읽지만 새로 찾은 워크플로는 꺼져 있으므로 쓸 것을 체크한다. 내장 키워드와 겹치는 워크플로는 위 "Alfred 워크플로 호환" 의 키워드 충돌 참고.
8. **클립보드 기록 켜기**: 설정 창 > 클립보드 > "클립보드 기록" (시작 안내 창에도 있다. 기본 켜짐). `clip`/`cb`/`clipboard` 키워드나 뷰어 핫키(기본 ⌥⌘C)로 연다 (키워드·핫키는 설정 창 > 클립보드 에서 바꿀 수 있다). Alfred 의 클립보드 기록을 쓰고 있었다면 Alfred Preferences > Features > Clipboard 에서 기록 종류 체크를 풀어 두 앱이 같이 기록하지 않게 한다 (Alfred 의 기존 기록은 톡톡으로 넘어오지 않는다). 같은 곳에서 Alfred 의 클립보드 뷰어 핫키를 끄거나, 설정 창 > 클립보드 > 뷰어 핫키 에서 톡톡 쪽을 다른 조합으로 바꾼다 (같은 조합이 두 앱에 다 켜져 있으면 한쪽이 가로채거나 둘 다 뜬다).
9. **스니펫**: 톡톡도 전역 자동 확장을 지원한다. 설정 창 > 스니펫 에서 스니펫을 만들고 "아무 앱에서나 키워드로 자동 확장" 을 켠다 (기본 접두 문자 `;`, 아래 "스니펫 자동 확장 쓰는 법"). Alfred 의 스니펫 모음은 자동으로 넘어오지 않으므로 쓰던 것을 옮겨 적고, 같은 키워드를 두 앱에 켜 두면 둘 다 반응하므로 Alfred 쪽 자동 확장은 끈다.
10. **연락처 보기**: Alfred 에서 연락처에 ↩ 하던 습관 그대로다 — 톡톡도 ↩ 로 카드(이메일·전화·주소·생일)가 뜨고 항목에 ↩·⌘C·⌘L, 글자를 쳐서 항목을 고른다. 전화번호 ↩ 는 기본이 복사이고, 설정 창 > 검색 > 연락처 > "카드에서 전화번호에 ↩" 에서 전화 걸기(FaceTime·iPhone)로 바꾼다.

**문제가 생기면**
- 로그: `~/Library/Logs/Toktok/toktok.log` (시작 안내 창 > "로그 보기"). 시작할 때 버전·위치·권한 상태, 패널 표시/숨김, 검색별 응답 시간, 워크플로 로드가 남는다. 1MB 가 넘으면 `toktok.1.log` 로 밀려난다. 설치본(Release)은 입력한 검색어 원문 대신 길이와 글자 종류만 남긴다 (Debug 빌드는 원문).
- 더블 탭이 안 먹으면: 시작 안내의 손쉬운 사용 상태 → 위 "권한이 풀린 것처럼 보이면" 순서. Alfred 와 같이 열리면 3번.

**되돌리기 (Alfred 로)**
1. 메뉴 막대 톡톡 > 로그인 시 실행 끄기 → 톡톡 종료.
2. Alfred 실행 → Preferences > General 에서 Alfred Hotkey 를 다시 ⌘ 더블 탭으로, Launch Alfred at login 다시 체크.
3. 톡톡을 완전히 지우려면 `/Applications/Toktok.app` 을 휴지통으로. 데이터까지 지우려면 `~/Library/Application Support/Toktok`, `~/Library/Caches/Toktok`, `~/Library/Logs/Toktok`, `defaults delete com.jaewoolee.toktok`, 권한 기록은 `tccutil reset All com.jaewoolee.toktok`.
4. 톡톡의 이전 버전으로 돌아가려면 그 커밋을 체크아웃하고 `zsh tools/install.sh`.

### 드래그 휠 쓰는 법
1. Finder(또는 데스크탑, 다른 앱)에서 파일을 집어 끄는 **도중에** ⇧ 를 한 번 톡 눌렀다 뗀다 → 떼는 순간 커서 자리에 변환 휠. ⌘ 는 도구, ⌃ 은 액션 휠. 0.3초(설정 창 > 드래그 휠 > 탭 홀드 한도) 넘게 누르고 있거나 그 사이 다른 키를 치면 뜨지 않는다.
2. 끌던 파일을 원하는 칸 위에 놓는다. 휠이 닫히고 작은 진행 창이 뜬다. 끝나면 "완료 · 파일 이름" 을 잠깐 보여 준다 (클릭하면 Finder 에서 보여 준다). 실패하면 이유를 보여 준다. 진행 중에 이 창을 클릭하면 취소하고, 그때까지 만든 결과가 있으면 "취소됨 · N개는 이미 처리됨" 으로 알린다. 같은 도구를 겹쳐 실행해도 각 실행은 자기가 받은 값으로 끝난다.
3. 그만두려면 휠 밖에 놓거나(원래 Finder 동작대로 드롭/취소), Esc 를 누르거나, 같은 키를 다시 탭한다. 다른 키를 탭하면 그 분류로 바뀐다.
4. 항목은 끌고 있는 파일들의 종류로 정해진다 (전부 이미지면 이미지 변환, PDF 둘 이상이면 합치기 …). 대상 형식이 6개를 넘으면 "이미지로 변환 ›" 처럼 묶음 칸이 생긴다: 그 칸에 잠깐(0.45초) 머무르면 하위 형식들로 바뀌고 첫 칸 "뒤로" 에 머무르면 돌아간다. 묶음 칸이나 "더 보기" 에 놓으면 휠이 클릭 메뉴로 남는다. 이때는 키보드로도 고른다: ←↑·⇧Tab 이전 칸, →↓·Tab 다음 칸, ↩·Space 실행, Esc 닫기. 다른 곳을 클릭하거나 런처·설정 창이 키 입력을 가져가면 닫힌다.
5. 흐린 항목은 필요한 도구가 없어 지금 못 하는 것이고, 칸에 "ffmpeg 필요 · brew install ffmpeg" 처럼 설치 안내가 보인다. 설정 창 > 드래그 휠 아래 **변환 도구** 표에서 도구마다 설치 상태·찾은 위치를 보고, 경로를 지정하거나 설치 명령을 복사한다. 한꺼번에 설치하려면 터미널에서 `zsh tools/install-converters.sh` (톡톡이 대신 실행하지 않는다).
6. 키보드만으로는 런처에서 파일을 찾아 → 를 누르면 같은 변환·도구·액션이 목록에 나온다. 묶음(›)은 ↩ 나 → 로 들어가고 ← 나 Esc 로 나온다.
7. **띄워 두기**(⌃ 휠)는 파일을 다른 창 위에 떠 있는 미리보기 창으로 보여 준다. 모든 Space 에 보이고, 제목 막대에서 불투명도(30~100%)를 바꾸거나 아이콘을 끌어 파일을 복사한다. Esc 나 ⌘W 로 닫는다.
8. 파일을 끄는 중에는 휠 키와 같은 키의 런처 더블 탭이 열리지 않는다. 톡톡이 둘 이상 떠 있으면 먼저 뜬 쪽에서만 휠이 뜬다. Tangerine 을 함께 켜 두면 같은 키에 휠이 두 개 뜰 수 있고, 설정 창이 키가 겹친다고 알려 준다.

## 변환 지원 표

내장 = 설치 없이 된다 (macOS 프레임워크와 톡톡 내장 변환기). 괄호 안은 그 변환을 맡는 백엔드. `*` 는 품질 제한이 있는 변환 (메뉴 제목 옆에도 표시된다).

| 입력 | 내장으로 되는 출력 | 설치하면 되는 출력 (필요한 도구) |
|---|---|---|
| JPG·PNG·HEIC·TIFF·AVIF·BMP·GIF, WebP·RAW·SVG(읽기만) | JPG PNG HEIC TIFF AVIF BMP, PDF (ImageIO, SVG 는 NSImage 로 래스터화·PDF 는 벡터) | WebP (cwebp, 없으면 ImageMagick) · GIF → MP4/WebM/MOV (ffmpeg) |
| PDF | JPG PNG (쪽마다, PDFKit. 기본 300 DPI) · TXT MD HTML RTF\* DOCX\* (텍스트만, PDFKit→textutil) · PPTX\* (쪽을 그림으로) · XLSX\* (텍스트 줄을 칸으로) · EPUB\* | DOCX·PPTX 레이아웃 근사 (LibreOffice, 있으면 먼저) · PAGES (Pages) |
| DOCX·DOC·ODT·RTF·RTFD·TXT·HTML·웹 아카이브 | 서로 (textutil) · Markdown (→HTML→MD 내장) · EPUB (내장 EPUB 작성기) · PDF (A4. HTML 은 WebKit, 나머지는 내장 렌더러) | PAGES (Pages) · pandoc 이 있으면 MD/EPUB/DOCX 를 pandoc 으로, LibreOffice 가 있으면 DOCX·DOC·ODT·RTF → PDF 를 LibreOffice 로 |
| Markdown | HTML (내장) · DOCX ODT RTF (HTML 을 거쳐 textutil) · TXT · EPUB · PDF | PAGES (Pages) · DOCX/ODT/EPUB 고품질 (pandoc) |
| EPUB | HTML MD (내장 EPUB 읽기) · DOCX ODT RTF TXT · PDF | PAGES (Pages) · pandoc |
| 텍스트 클리핑 | TXT RTF HTML (내장) · DOCX ODT MD EPUB PDF | PAGES (Pages) |
| Pages | — | DOCX RTF TXT EPUB PDF (+ODT HTML MD) (Pages) · PDF/DOCX (LibreOffice 가져오기 근사) |
| HWP·HWPX | — | PDF, HWP↔HWPX, DOCX·ODT·RTF·TXT·HTML·Markdown·EPUB\* (제목·문단·표·그림만, HTML 을 거친다) (rhwp) · PAGES (rhwp + Pages) |
| PPTX·PPT | PDF\*, JPG·PNG 쪽마다\* (macOS 빠른 보기 + WebKit, 배치 근사) | PDF·JPG·PNG 를 더 정확히, PPTX·ODP·PPT 서로 (LibreOffice, 있으면 먼저) · Keynote (Keynote) |
| ODP | — | PDF, PPTX·PPT, JPG·PNG 쪽마다 (LibreOffice) · Keynote (Keynote) |
| Keynote | — | PDF PPTX JPG PNG (Keynote) · ODP (LibreOffice) |
| XLSX | CSV TSV (시트마다\*), HTML, PDF (내장 XLSX 읽기·표 렌더링) | ODS, PDF 를 서식까지 (LibreOffice) · Numbers (Numbers) |
| CSV·TSV | XLSX (내장 XLSX 작성기), CSV↔TSV, HTML, PDF (값을 적힌 그대로) | ODS (LibreOffice) · Numbers (Numbers) |
| XLS | PDF\* (macOS 빠른 보기 + WebKit, 시트마다) | XLSX ODS CSV TSV HTML, PDF 를 더 정확히 (LibreOffice) · Numbers (Numbers) |
| ODS | — | XLSX CSV TSV PDF HTML (LibreOffice) · Numbers (Numbers) |
| Numbers | — | XLSX CSV TSV PDF HTML (Numbers) · ODS (LibreOffice) |
| SRT·VTT | SRT↔VTT, TXT\* (대사만) (내장) | — |
| MP4·MOV·M4V | MP4 MOV (AVFoundation, 패스스루 → 재인코딩) · M4A WAV FLAC AIFF (AVFoundation·afconvert) | MKV WebM AVI WMV GIF, MP3 OGG Opus WMA (ffmpeg) |
| MKV·WebM·AVI·WMV | — | 모든 영상·오디오 형식, GIF (ffmpeg) |
| MP3·M4A·WAV·FLAC·AIFF·AAC | M4A WAV FLAC AIFF (AVFoundation·afconvert) | MP3 OGG Opus WMA (ffmpeg) |
| OGG·Opus·WMA | — | 모든 오디오 형식 (ffmpeg) |
| ZIP·TAR·TAR.GZ·RAR·7z | ZIP TAR TAR.GZ (ditto·zip·bsdtar — macOS 의 tar 가 RAR5·7z 도 읽는다) | bsdtar 가 못 푸는 RAR·7z (unar) |

| 백엔드 | 맡는 일 | 설치 |
|---|---|---|
| ImageIO | 래스터 이미지 읽기·쓰기, 이미지 → PDF, SVG 래스터화(NSImage) | 내장 |
| PDFKit | PDF → 이미지·텍스트·Markdown·HTML·RTF·PPTX·XLSX | 내장 |
| AVFoundation·afconvert | MOV/MP4/M4V, M4A, WAV/AIFF/FLAC | 내장 |
| textutil | TXT/RTF/RTFD/HTML/DOC/DOCX/ODT/웹 아카이브 | 내장 |
| 톡톡 내장 | CSV/TSV, SRT/VTT, Markdown↔HTML, EPUB 읽기·쓰기, XLSX 읽기·쓰기, PPTX 쓰기, 문서 → PDF, 텍스트 클리핑 (ZIP 은 자체 구현) | 내장 |
| ditto·tar | ZIP/TAR/TAR.GZ 묶기, ZIP/TAR/GZ/RAR/7z 풀기 | 내장 |
| ffmpeg | 영상·오디오 전 형식, GIF, 영상·오디오 도구 | `brew install ffmpeg` |
| cwebp | WebP 저장 | `brew install webp` |
| ImageMagick | WebP·AVIF 저장 대체 | `brew install imagemagick` |
| pandoc | Markdown·HTML·DOCX·ODT·EPUB·RTF 고품질 변환 | `brew install pandoc` |
| LibreOffice | 오피스 문서·슬라이드·표 → PDF·서로, PDF → DOCX·PPTX (headless `soffice --convert-to`) | `brew install --cask libreoffice` |
| Pages·Numbers·Keynote | iWork 문서 읽기·쓰기 (AppleScript 내보내기, 처음 쓸 때 자동화 권한 창) | App Store |
| unar | RAR·7z 풀기 대체 | `brew install unar` |
| rhwp | 한글 문서(HWP·HWPX) → PDF·다른 문서, HWP↔HWPX | 직접 받기 ([아래](#한글-문서-hwphwpx)) |

실측 (2026-10-22, 이 Mac): ffmpeg 9.0.2 · cwebp · pandoc 3.12.1 · ImageMagick 7.1.2 · unar 1.10.7 · LibreOffice 26.8.1 를 깐 상태에서 앱 테스트가 건너뜀 없이 모두 통과하고, Finder 에서 띄운 앱(PATH 없음)에서도 휠로 PDF → PPTX(LibreOffice), CSV → ODS(LibreOffice), Markdown → DOCX·EPUB(pandoc) 변환을 확인했다. LibreOffice 는 변환마다 따로 만든 프로필로 떠서 한 번에 1~2초 걸린다. 이 Mac 의 글꼴 목록을 넘겨 한글이 보이게 하고, 맑은 고딕·함초롬바탕처럼 없는 글꼴은 Apple SD Gothic Neo·나눔명조 같은 비슷한 글꼴로 바꾼다. Pages·Numbers·Keynote 경로는 앱이 없어 실측하지 못했다.

### 한글 문서 (HWP·HWPX)

한글 문서는 오픈소스 [rhwp](https://github.com/edwardkim/rhwp)(MIT)가 읽는다. 톡톡에는 들어 있지 않고 Homebrew 에도 없어서 직접 받아 둔다.

1. [rhwp 릴리즈](https://github.com/edwardkim/rhwp/releases)에서 `rhwp-…-macos-aarch64.tar.gz` 를 받아 푼다 (v0.9.3 으로 확인).
2. 안에 든 `rhwp` 파일을 `/usr/local/bin` 이나 `/opt/homebrew/bin` 에 둔다. 다른 곳에 두면 설정 창 > 드래그 휠 > **변환 도구** 에 경로를 적는다.
3. 브라우저로 받은 파일은 macOS 가 막을 수 있다. 출처를 확인했다면 `xattr -d com.apple.quarantine /usr/local/bin/rhwp` 로 푼다.

PDF 는 쪽 모양대로 그린다. 문서의 글꼴이 이 Mac 에 없으면 비슷한 글꼴로 바꾸므로 줄이 바뀌는 자리가 한글과 다를 수 있다. DOCX·Markdown 같은 다른 형식에는 제목·문단·목록·표·그림·각주만 옮기고 글꼴·색·쪽 모양은 옮기지 않는다. "제1조", "가." 같은 자동 번호는 쪽에 그려지는 모습에서 읽어 글자로 넣는다. 옮기지 못한 그림·차트·번호·그림 설명이 있거나, 한글에서는 보이지 않는 숨은 설명이 본문에 들어간 것 같으면 결과에 알린다. HWP↔HWPX 는 결과를 다시 읽어 원본과 견주고, 다른 데가 있으면 알린다. 비밀번호가 걸린 문서와 배포용 HWPX 는 열지 못하고, 일부를 읽지 못한 문서는 바꾸지 않고 알린다. PDF·DOCX 를 한글 문서로 바꾸지는 못한다. rhwp 는 고른 문서만 읽고 인터넷에 나가지 못하게 가둬서 돌린다.

PDF → JPG·PNG 해상도는 설정 창 > 드래그 휠 에서 72·144·300·600 DPI 가운데 고른다. 도면처럼 아주 큰 쪽은 그 쪽만 해상도를 낮추고 결과 안내에 알린다.

Pages·Numbers·Keynote 변환은 원본 대신 임시 사본을 열고 그 사본만 닫으므로, 열어 둔 문서는 닫지 않는다. 앱은 톡톡이 띄웠을 때만, 마지막 변환이 끝나고 2.5초 뒤 남은 문서가 없으면 종료한다. 취소하거나 시간이 초과돼도 사본을 닫고 임시 폴더를 지운다.

경로 고르기는 Core 의 `ConversionPlanner` 가 한다: 직접 변환이 없으면 다른 형식을 거쳐 최대 3단계 (예: Markdown → HTML → DOCX), 비용이 같으면 내장 먼저, 설치 안내는 새로 설치할 도구가 가장 적은 경로 기준.

## 도구 목록

| 대상 | 도구 (⌘ 휠, 묶음은 ›) |
|---|---|
| 이미지 | 압축 › (JPEG 품질 설정값 / 품질 지정…) · 크기 줄이기 › (긴 변 3840/1920/1280/800 / 크기 지정…) · 자르기 › (1:1 4:3 3:2 16:9 9:16 4:5 / 비율 지정…) · 회전 › (왼쪽·오른쪽 90°, 180°, 좌우·상하 뒤집기) · 배경 제거 (Vision) · 메타데이터 지우기 · QR 코드 읽기 (내용을 클립보드에 복사) |
| PDF·이미지 | PDF로 합치기 (여러 PDF·이미지를 하나로) · 나누기 › (쪽마다 / 범위로…) · PDF 압축 · 쪽 추출… · 쪽 지우기… · 회전 › · 메타데이터 지우기 |
| 영상 | 자르기… · 나누기… · GIF 만들기… · 소리 없애기 · 프레임 추출… · 크기 줄이기 › (1080p/720p/480p) · 이어붙이기 (여러 개) · 속도 › (0.5×·1.5×·2× / 속도 지정…) · 메타데이터 지우기 |
| 오디오 | 자르기… · 음량 맞추기 · 이어붙이기 (여러 개) · 페이드 인·아웃… · 채널 바꾸기 › (모노로 / 스테레오로) · 메타데이터 지우기 |
| 문서·슬라이드·표 | PDF로 만들기 |
| 자막 | 자막 시간 옮기기… |
| 무엇이든 | 압축 › (ZIP / TAR.GZ) · 압축 풀기 (ZIP·TAR·TAR.GZ·GZ·RAR·7z) |

영상·오디오 도구는 MOV/MP4/M4V·MP3/M4A/WAV/AIFF/FLAC 이면 AVFoundation 으로, 그 밖의 형식이나 GIF·음량 맞추기·페이드·속도·채널 바꾸기·메타데이터 지우기는 ffmpeg 로 한다.

### 스니펫 자동 확장 쓰는 법
1. 설정 창 > 스니펫 에서 스니펫을 만들고(키워드 `addr`, 내용 주소 …) "아무 앱에서나 키워드로 자동 확장"을 켠다. 손쉬운 사용 권한이 있어야 한다 (더블 탭 감시와 같은 권한).
2. 메모·메일·브라우저 등 아무 입력란에서 접두 문자 + 키워드를 이어서 친다: 기본 접두 문자는 `;` 이라 `;addr`. 마지막 글자를 치는 순간 친 글자(`;addr` 5자)가 지워지고 스니펫 내용이 들어간다. 더 긴 키워드의 앞부분인 키워드(`;sig` 와 `;sig2` 의 `;sig`)는 다음 글자를 보고 정하며, 0.35초 동안 더 치지 않으면 짧은 쪽을 확장한다. `{date}` 같은 자리 표시자는 그 순간 값으로 바뀐다.
3. 접두 문자는 설정에서 바꿀 수 있다 (`!`, `//` 등 여러 글자도 됨). 비우면 키워드만으로 확장하되 낱말 시작(앞이 공백·문장 부호·입력 시작)에서만 터진다 ("myaddr" 안의 "addr" 로는 안 터짐). 키워드는 대소문자를 구별한다. 자동 확장에는 공백 없는 영문·숫자·기호 키워드만 쓴다. 한글 키워드에는 설정 창이 경고를 보이고, 런처 검색에는 그대로 쓸 수 있다.
4. 안전장치: 비밀번호 필드처럼 보안 입력이 켜진 동안에는 아무것도 기록하지 않는다 (macOS 가 이때는 키를 주지도 않는다). 한글처럼 영문을 직접 치지 않는 입력 소스에서도 기록하지 않으므로 확장되지 않는다. "자동 확장하지 않을 앱" 목록(기본: 비밀번호 관리자)이 앞에 있으면 동작하지 않는다. 화살표·↩·Tab·Esc·⌘/⌃ 조합·클릭·앱 전환은 입력 흐름을 끊고, ⌫ 는 마지막 글자를 되돌린다. 최근 입력은 메모리의 짧은 버퍼에만 있고 로그에 남지 않는다.
5. 동작 원리: 전역 keyDown 모니터 → ToktokCore `SnippetExpansionEngine` 이 "접두+키워드" 완성을 판정 → 내용을 클립보드에 넣기 → ⌫ 합성 → ⌘V 합성 → 1초 뒤 원래 클립보드 복원(설정). 되돌리는 것은 글자와 링크뿐이고 서식·그림은 되돌리지 않는다. 합성한 키에는 표식을 붙여 모니터가 자기 키를 다시 세지 않는다. 키워드는 영문 입력 상태에서 친다.

## 개발용 도구

패널은 권한 없이도 분산 알림으로 열 수 있다 (`AppDelegate.installDeveloperHooks`). 이 훅은 **Debug 빌드에서만** 등록된다 (`Toktok/App/DeveloperHooks.swift`). 분산 알림은 같은 세션의 아무 프로세스나 보낼 수 있어서, 릴리스 빌드는 훅을 하나도 등록하지 않고 Debug 에서도 `TOKTOK_DEV_HOOKS=0` 으로 실행하면 끈다. 파일을 쓰는 훅(snapshot, probe, probe --diag, window, wheel.snapshot)은 출력 경로가 임시 폴더(`/tmp`, `$TMPDIR`, `/private/var/folders`) 안일 때만 쓰고, 밖이면 쓰지 않고 로그만 남긴다.

```bash
swift tools/toktokctl.swift show            # 패널 열기
swift tools/toktokctl.swift query "saf"     # 열고 검색어 입력
swift tools/toktokctl.swift snapshot /tmp/p.png   # 패널 PNG + 결과 목록(/tmp/p.png.txt)
swift tools/toktokctl.swift key pagedown    # 키 입력 없이 런처 명령 넣기: pagedown|pageup|home|end|right|left|cmd|opt|ctrl|none (down|up 은 아래처럼 키 이벤트로)
swift tools/toktokctl.swift hide
swift tools/toktokctl.swift probe "caf 1h" /tmp/r.txt   # 창 없이 검색만 실행해 결과(종류, 점수, 제목, 경로, 부제)를 파일로
swift tools/toktokctl.swift probe --diag "계획서" /tmp/d.txt --why "/abs/path/보고서.hwp"
                                            # 파일 검색 단계별 진단: Spotlight 결과 → 경로 규칙 → 훑기 한도 → 보강 → 사전 순위에서
                                            # 몇 개가 어떤 이유로 빠졌는지, 조건을 바꾸면 무엇이 더 나오는지, --why 파일은 어디서 빠졌는지
swift tools/toktokctl.swift key cmd+y down shift-tap esc   # 열린 패널에 키 입력 (손쉬운 사용 권한 없이 검증용)
swift tools/toktokctl.swift window settings.clipboard@dark /tmp/s.png   # 설정 창 스냅샷: settings[.<섹션 또는 페이지>][@dark|@light], stats
swift tools/spotlight-bench.swift 보고서 final   # Spotlight 이름 질의 방식별 응답 시간·결과 수
swift tools/make-samples.swift /tmp/samples  # 변환 테스트용 샘플 파일(PNG, JPG, HEIC, SVG, PDF, MOV, WAV, TXT, MD, RTF, DOCX, HTML, CSV, TSV, SRT, VTT, ZIP, TAR.GZ, 텍스트 클리핑) 생성
swift tools/toktokctl.swift wheel convert /tmp/samples/a.png   # 드래그 없이 그 파일의 휠을 커서 자리에 클릭 메뉴로 띄우기 (convert|tool|action, 파일 여러 개 가능)
swift tools/toktokctl.swift wheel.snapshot /tmp/w.png   # 휠 PNG + 칸 목록(옆의 .txt). wheel.activate <칸 번호> 로 실행, wheel.hide 로 닫기
TOKTOK_PID=<Debug 톡톡의 pid> zsh tools/smoke.sh   # 검색 probe 와 휠 변환을 끝까지 돌려 보는 확인. 결과물은 임시 폴더에만 쓰고 지운다 (--no-wheel 이면 휠은 건너뜀)
zsh tools/install-converters.sh --dry-run   # 변환용 외부 도구(ffmpeg webp pandoc imagemagick unar libreoffice) 설치 명령 확인 (실행은 사용자가)
```

톡톡이 여러 개 떠 있을 때(여러 워크트리에서 빌드한 경우) `TOKTOK_PID=<pid> swift tools/toktokctl.swift …` 로 하나만 지정할 수 있다. 지정하지 않으면 모든 인스턴스가 반응한다.

문제 추적 로그: `~/Library/Logs/Toktok/toktok.log` (패널 표시/숨김, 검색별 프로바이더 응답 시간, key 창 변화).
학습 데이터: `~/Library/Application Support/Toktok/usage.json`. 사용 통계: 같은 폴더의 `stats.json`.
클립보드 기록: `~/Library/Application Support/Toktok/clipboard/` (`history.sqlite` + `images/*.png`, 폴더 권한 0700). 텍스트 클립의 Quick Look·→ 미리보기용 임시 파일은 `$TMPDIR/toktok-quicklook/<pid>/` 에 쓰고 런처를 숨길 때·종료 때 지운다. 개발 중에는 `Toktok.app/Contents/MacOS/Toktok -clipboard.directory /임시/폴더` 처럼 실행 인자로 다른 폴더를 쓰게 할 수 있다. 앱 테스트의 host 로 뜬 톡톡은 이 폴더들 대신 임시 폴더를 쓰고 클립보드를 감시하지 않는다.

## 폴더

```
project.yml, Toktok.xcconfig   XcodeGen 정의와 공통 xcconfig (Local.xcconfig 은 서명 팀 ID, git 제외. 예시 Local.xcconfig.example)
Toktok/            앱 (App, Input, Launcher, Search, Providers, Actions, Resources, System(시스템 제어·클립보드·스니펫·Music), Workflows(Alfred 워크플로), Wheel(드래그 휠), Convert(변환·도구·액션 엔진))
  Toktok/Convert/    Backends/(변환기 15종), Formats/(ZIP·XLSX·PPTX·EPUB·문서→PDF·PDF 텍스트·HTML→MD), Tools/(도구·입력 시트)
Packages/ToktokCore  순수 로직 + 테스트 (TapStateMachine, FuzzyMatcher, Ranker, Hangul, QueryParser, UsageLedger,
                     Duration, CaffeinateCommand, PhoneNumber, PersonName, WebSearchEngine, UsageStatisticsLedger, ClipboardHistory,
                     Calculator, Snippet, Bookmark, TerminalScript, DefinitionText,
                     Workflow/: Alfred 워크플로 모델·info.plist 파서·스크립트 필터 출력 파서·템플릿 치환,
                     FileFormat, FileNaming, ConversionRules, ConversionGraph(변환기·경로 계획기·메뉴 정리),
                     TabularText(CSV/TSV), Subtitles(SRT/VTT), ToolParameters(시간·쪽 범위·비율·구간), PageRasterPlan(PDF 쪽 해상도),
                     WheelLayout, SingleTapDetector(휠의 한 번 탭), SnippetExpansion(자동 확장 판정))
ToktokTests/       앱 어댑터 계층 테스트 (Toktok.app 을 host 로 실행)
docs/              설계·실험 기록 (drag-detection.md, file-search-diagnosis.md)
tools/             개발·설치 스크립트 (install.sh, install-converters.sh, toktokctl.swift, smoke.sh 등)
```

이 README, `docs/`, 코드 주석에 나오는 "SPEC", "DECISIONS", "F-01", "D-05", "Q-06", "RE-01" 같은 표기는 이 저장소에 없는 명세를 가리키고, "리뷰 G 24", "tests-11" 같은 번호는 작업 기록의 번호다. 설명만 읽으면 된다. `[가정]` 은 확인하지 못해 톡톡이 정한 부분이라는 표시다.

## 알려진 제약 (v0.4.0)
- Spotlight 파일 검색은 영문 질의 0.1~0.3초, 한글 질의 약 0.4초, `open ` 모드 약 1초 걸린다 (Spotlight 자체 속도). 앱 결과는 즉시 뜨고, 파일 결과는 첫 수집이 끝나기 전에도 GatheringProgress 단계의 것부터 120ms 간격으로 점진적으로 들어온 뒤 최종 결과로 바뀐다 (로그의 `spotlight partial`, `publish … partial=true`). 계산기 수식과 키워드 명령에서는 파일 검색 자체를 건너뛴다.
- 기본 모드는 파일 이름과 Finder 태그·Spotlight 주석을 본다 (표시 이름 비교는 10배 느리다). 현지화된 폴더 이름처럼 표시 이름만 다른 항목은 `open ` 모드에서 찾는다.
- Quick Look 미리보기 창을 클릭하면 런처가 포커스를 잃어 함께 닫힌다.
- 패널이 열린 동안 다른 곳을 클릭하면 닫힌다 (Alfred 와 같음).
- 1글자 질의는 파일 검색을 건너뛴다 (`open ` 또는 앞에 공백을 붙이면 검색). 연락처는 2글자(또는 숫자 3자리)부터 찾는다.
- `tel:`/`sms:` 는 FaceTime·메시지 앱으로 넘긴다. iPhone 연속성 설정이 꺼져 있으면 전화가 걸리지 않는다.
- Caffeinate 는 앱이 종료되면 함께 풀린다. 조건부 모드는 프로세스를 2초마다 확인하므로 끝난 뒤 최대 2초 늦게 풀린다.
- 클립보드 뷰어(`clip`)는 보관 개수(기본 500)까지 스크롤된다. 패널 높이는 표시 줄 수까지만 커지고 나머지는 목록 안에서 스크롤한다.
- 클립보드 "복사한 앱"은 변경을 알아챈 순간(최대 0.5초 뒤)의 맨 앞 앱이다. ⌘V 합성은 QWERTY 기준 V 키 코드를 쓴다 (Dvorak 등 다른 배열에서는 다른 키가 될 수 있다).
- Safari 북마크는 톡톡에 전체 디스크 접근 권한을 줘야 읽힌다. 권한이 없으면 Chrome 북마크만 나온다.
- 다크 모드 전환(System Events), 휴지통 비우기(Finder), 터미널 명령(터미널/iTerm), 재시작·종료·로그아웃(loginwindow)은 Apple Event 를 쓰므로 처음 쓸 때 자동화 권한 창이 뜬다. 휴지통 비우기는 2분이 지나면 실패로 알리지만 Finder 는 계속 비울 수 있다.
- 스니펫 자동 확장은 영문 입력 상태에서 친 공백 없는 영문·숫자·기호 키워드에만 동작한다. 한글 입력 상태에서는 확장되지 않고, 한글 키워드는 런처 검색에만 쓴다. 톡톡 자신의 창(런처·설정)에서는 확장하지 않는다. 다른 텍스트 확장 앱(Alfred 스니펫 자동 확장, TextExpander)과 같은 키워드를 켜 두면 둘 다 반응한다.
- 워크플로 핫키는 Carbon `RegisterEventHotKey` 를 쓴다. fn 조합은 등록할 수 없고, Alfred 나 다른 앱이 이미 등록한 조합은 어느 한쪽만 받는다. "Show Alfred" 액션 핫키는 톡톡 런처를 연다.
- 사전은 사전 앱에서 켠 사전 중 처음 찾은 정의만 보여준다 (공개 API 한계). 다른 사전의 뜻은 ↩ 로 사전 앱에서 본다.
- 드래그 휠은 파일 URL 을 싣는 드래그만 알아본다. 파일 약속만 쓰는 드래그(사진 앱, 일부 메일 첨부)에는 뜨지 않는다.
- 톡톡이 둘 이상 떠 있으면 나중에 뜬 쪽은 더블 탭·핫키·드래그 휠에 반응하지 않고 클립보드를 기록하지 않는다 (먼저 뜬 쪽이 끝나면 이어받는다).
- 변환 도중 취소해도 이미 시작한 파일 복사·이동이나 이미지 저장 하나는 끝까지 돈다. PDF → PPTX 내장 변환은 쪽 그림을 모두 메모리에 올리므로 쪽이 많으면 메모리를 많이 쓴다.
- Markdown·HTML 등을 pandoc 으로 바꿀 때는 원본과 같은 폴더(하위 폴더 포함)의 그림·소리·영상만 결과에 넣는다. 다른 폴더나 숨김 폴더의 파일과 100MB 를 넘는 파일은 빼고 안내한다. 넣으려면 원본 옆으로 옮긴다.
- 인터넷에서 받아 격리 표시가 있는 압축 파일을 풀면 나온 파일에도 격리 표시를 붙인다. 이때 TAR·7z·RAR 에 담긴 Finder 태그 같은 메타데이터는 되살리지 않는다.
- PDF 메타데이터 지우기를 해도 PDF 를 만든 프로그램 표시와 만든·고친 날짜는 macOS 가 저장하면서 새로 넣는다.
- 변환 품질 제한: PDF → DOCX/TXT/MD/HTML/EPUB 은 내장으로는 글자만 옮긴다 (그림·표 배치 없음, LibreOffice 가 있으면 레이아웃을 근사). PDF → PPTX 는 내장으로는 쪽을 그림으로 넣고 쪽 글자를 발표자 노트에 둔다 (LibreOffice 는 편집 가능한 글자). PDF → XLSX 는 글자 줄을 넓은 공백 기준으로 칸에 나눈다. XLSX → CSV 는 서식·수식 없이 값만, 시트가 여럿이면 시트마다 파일. HTML(Markdown·EPUB·CSV 도 HTML 을 거친다) → PDF 는 WebKit 이 Safari 처럼 A4 에 그린다. 스크립트는 돌리지 않고, 넓은 표는 용지를 눕히거나 줄여 넣으며, 불러오지 못한 그림은 결과에 알린다. 화면 아래에 붙어 다니는 상자는 글을 가리지 않게 문서 끝에 놓는다 (글이 한 쪽을 넘지 않으면 그 쪽 아래). 다른 파일을 여는 틀은 화면에 보이는 만큼만 그리고, 속성에 글을 적어 둔 틀(`srcdoc`)은 비어 있다. PPTX·PPT·XLS → PDF 는 LibreOffice 가 없으면 macOS 빠른 보기가 만든 모습을 그린다: 머리글, 그라데이션, 돌린 글자는 빠질 수 있고 빠른 보기가 읽지 못하는 파일은 바꾸지 못한다. 나머지 문서 → PDF 내장 렌더러는 A4, NSAttributedString 이 읽는 서식까지 (머리글·각주는 없음). DOCX·ODT·RTF 의 그림은 크기·자르기·뒤집기·90° 회전대로 넣되, 떠 있는 그림은 그 자리의 글 사이에 놓는다. 표의 행은 쪽 끝에 걸리면 통째로 다음 쪽으로 가고, 한 쪽보다 긴 행과 여러 행에 걸친 칸은 줄 사이에서 나뉜다. 문서 밖을 가리키는 그림, 차트, WMF·EMF, 무늬로 깐 그림, 그림으로 채운 ODT 도형과 구버전 `.doc` 의 그림은 넣지 못하고 결과에 알린다 (`.doc` 은 PNG·JPEG 만 알아본다).
- 문서끼리 textutil 로 바꿀 때도 DOCX·ODT·RTF·RTFD·웹 아카이브의 그림을 제자리에 넣는다. PNG·JPEG 은 파일 그대로 옮기고, 자르거나 돌린 그림과 다른 형식은 보이는 모양대로 PNG(사진은 JPEG)로 굳힌다. HTML 은 그림까지 한 파일에 담는다. 표 칸이나 쪽보다 넓은 그림은 줄인다. 다음 그림은 넣지 못하고 결과에 알린다: 위에 적은 것들, HTML 을 다른 문서로 바꿀 때, Markdown 이나 (pandoc 없이) EPUB 으로 바꿀 때, RTFD·웹 아카이브를 PAGES 로 바꿀 때(pandoc 이 없으면 ODT 도).
- 내장으로 안 되는 것: MP3·OGG·Opus·WMA 쓰기(macOS 에 인코더 없음), MKV·WebM·AVI·WMV 읽기, WebP 쓰기(ImageIO 는 읽기만), Keynote/ODP·ODS/Numbers·Pages 읽기와 PPT/PPTX·XLS 를 PDF·그림 말고 다른 문서로 바꾸기(공개 API 없음) — 각각 ffmpeg, cwebp, LibreOffice 또는 iWork 앱이 있으면 된다. iWork 앱은 AppleScript 로 쓰므로 처음 쓸 때 자동화 권한 창이 뜨고, 톡톡이 띄운 앱만 변환 뒤 다시 끈다.
- iWork 변환의 한계 (실제 앱으로 확인하지 못했다): 톡톡이 띄운 앱에서 문서를 아직 열지 않고 있으면(템플릿을 고르는 중 등) 2.5초 뒤 앱이 종료된다. 원래 떠 있던 앱이 답하지 않는 상태에서 변환이 취소되면 임시 사본 창이 남을 수 있다.
- 한글 문서(HWP·HWPX)는 rhwp 가 있어야 바꾼다. rhwp 가 만든 문서로만 확인했고, 한글로 저장한 문서로는 아직 확인하지 못했다.

## 라이선스

[MIT](LICENSE). 소스만 공개하고 빌드한 앱은 배포하지 않는다. 참고한 오픈소스의 고지는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
