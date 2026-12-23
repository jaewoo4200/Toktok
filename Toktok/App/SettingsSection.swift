import Foundation

/// 설정 창의 섹션. 설정 검색(SettingsProvider)의 결과 항목이자 설정 창에서 스크롤·강조할 대상 ID.
/// 새 섹션을 설정 창에 추가하면 여기에도 case 를 추가하고 (검색어·요약 포함), 들어갈 페이지를 `page` (SettingsPage.swift) 에 적는다.
enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case trigger
    case searchScope
    case defaultKinds
    case contacts
    case caffeinate
    case clipboard
    case webSearch
    case bookmarks
    case features
    case integrations
    case snippets
    case workflows
    case dragWheel
    case appearance
    case largeType
    case statistics
    case system
    case advanced

    var id: String { rawValue }

    /// 설정 창 섹션 제목이자 검색 결과 제목의 뒷부분
    var title: String {
        switch self {
        case .trigger: return "호출 단축키"
        case .searchScope: return "검색 범위"
        case .defaultKinds: return "기본 결과 종류"
        case .contacts: return "연락처"
        case .caffeinate: return "Caffeinate"
        case .clipboard: return "클립보드"
        case .webSearch: return "웹 검색 키워드"
        case .bookmarks: return "브라우저 북마크"
        case .features: return "기능"
        case .integrations: return "연동 기능"
        case .snippets: return "스니펫"
        case .workflows: return "Alfred 워크플로"
        case .dragWheel: return "드래그 휠"
        case .appearance: return "모양"
        case .largeType: return "큰 글자"
        case .statistics: return "사용 통계"
        case .system: return "시스템"
        case .advanced: return "고급"
        }
    }

    /// 검색 결과의 부제 (그 섹션에서 바꿀 수 있는 것)
    var summary: String {
        switch self {
        case .trigger: return "호출 방식(더블 탭·키 조합·둘 다), 호출 핫키(기본 ⌥Space), 더블 탭 수정키(⌘⌥⌃⇧), 눌림 간격, 뗌 유예, 선택 항목 액션 핫키(기본 ⌥⌘\\)"
        case .searchScope: return "앱 검색 폴더, 홈 폴더 포함, 추가 파일 검색 경로, 파일 탐색(/·~) 정렬·폴더 먼저·숨김 파일"
        case .defaultKinds: return "기본 검색에 보일 파일 종류 (폴더·이미지·텍스트·문서)"
        case .contacts: return "연락처 검색 켜기, 카드의 전화번호 ↩ 동작, 연락처 권한"
        case .caffeinate: return "잠자기 방지: 디스플레이 옵션, 켜짐·만료 알림, 현재 상태"
        case .clipboard: return "클립보드 기록 켜기, 뷰어 핫키·키워드, ↩ 자동 붙여넣기, ⌘C⌘C 이어 붙이기, 기록할 종류, 보관 개수, 종류별 보관 기간, 최대 텍스트 크기, 제외 앱, 지우기 키워드(clear), 전체 삭제"
        case .webSearch: return "키워드별 검색 URL·켜기·공백·인코딩·아이콘·자동 찾기, 사이트 바로가기, Fallback 목록과 순서, URL 기록"
        case .bookmarks: return "Safari·Chrome 북마크 검색 켜기, 북마크만 찾기 키워드, Safari 전체 디스크 접근 권한"
        case .features: return "계산기·시스템 명령·큰 글자·사전·스니펫·터미널 켜기와 키워드"
        case .integrations: return "배터리·Music(재생 제어 키워드·핫키)·이메일·iMessage·1Password 켜기와 키워드, 사용자 정의 명령(키워드 → 스크립트)"
        case .snippets: return "스니펫 추가·삭제·순서 바꾸기, 키워드·이름·내용(서식 있는 텍스트, 자리 표시자) 편집, 모음(접두·접미 글자, 내보내기·가져오기), 아무 앱에서 자동 확장(스니펫별 허용, 접두 문자, 제외 앱, 문장 중간, 소리, 느린 앱 지연)"
        case .workflows: return "Alfred 워크플로 폴더, 워크플로 켜기·설치와 설정, 핫키, 스크립트 제한 시간"
        case .dragWheel: return "파일 드래그 휠 켜기, 휠별 수정키, 탭 홀드 한도, JPEG 품질, PDF → 이미지 해상도, 변환 도구(ffmpeg·pandoc·LibreOffice·ImageMagick·unar) 설치 상태와 경로"
        case .appearance: return "다크 모드에 다른 테마, 유리 스타일·색조·어둡기, 글자 대비·그림자, 표시 줄 수, 결과 최대 수, ⌘1~⌘9 표시, 창 너비, 메뉴 막대 아이콘"
        case .largeType: return "큰 글자(⌘L) 글꼴·글자색·배경(유리·단색)·배경색·정렬·페이드 인·배경 방식(글자 감싸기·화면 채우기), 미리보기"
        case .statistics: return "호출·검색·액션 횟수와 일별 그래프"
        case .system: return "로그인 시 실행, 권한 상태 (손쉬운 사용·파일 및 폴더·연락처·전체 디스크 접근), 시작 안내"
        case .advanced: return "검색 학습 데이터 초기화, 입력 기록(저장·5분 복원), 로그 파일, 데이터 폴더, 개발 훅 상태"
        }
    }

    /// 검색어 (제목 외에 이 섹션을 찾을 말들). 소문자/한글.
    /// 런처의 설정 검색(SettingsProvider)도 이 목록을 쓴다. 런처에서 자주 치는 말(앱 이름 Safari·Chrome·LibreOffice, 명령 키워드 quit·define …)은
    /// 여기 넣지 않는다: 그 말을 칠 때마다 "톡톡 설정 › …" 줄이 끼어든다. 그런 말은 사이드바 전용인 `SettingsPage.keywords` 에 둔다.
    var keywords: [String] {
        switch self {
        case .trigger: return ["호출", "단축키", "더블 탭", "트리거", "수정키", "hotkey", "trigger", "shortcut", "double tap",
                               "선택 항목 액션 핫키", "universal actions", "유니버설"]
        case .searchScope: return ["검색 범위", "검색 폴더", "범위", "scope", "search scope", "folders", "앱 폴더"]
        case .defaultKinds: return ["결과 종류", "파일 종류", "기본 결과", "default results", "file types", "kinds"]
        case .contacts: return ["연락처", "contacts", "전화", "주소록", "연락처 카드", "카드"]
        case .caffeinate: return ["caffeinate", "잠자기 방지", "잠자기", "카페인", "sleep", "caf"]
        case .clipboard: return ["클립보드", "clipboard", "clip", "복사 기록", "붙여넣기", "자동 붙여넣기", "이어 붙이기", "보관 기간", "최대 텍스트 크기"]
        case .webSearch: return ["웹 검색", "키워드", "web search", "검색 엔진", "fallback", "네이버", "구글", "커스텀 검색", "사이트 바로가기", "opensearch"]
        // 브라우저 이름(safari·chrome)은 넣지 않는다: 런처에서 앱을 찾을 때 설정 줄이 끼어든다. 사이드바 전용 SettingsPage.keywords 에 있다.
        case .bookmarks: return ["북마크", "bookmarks", "브라우저 북마크"]
        // "큰 글자 켜기": 켜기/끄기는 이 섹션에 있다. "큰 글자" 그대로는 큰 글자 섹션(모양)에만 둔다 — 정확히 맞는 그쪽이 먼저 나오게.
        // 한글 조합 중간 글자("클")도 이 말로 기능 섹션에 맞는다. 그때 기능 페이지 줄은 대표 섹션이 맞아 빠지므로 클립보드가 먼저 나온다.
        case .features: return ["기능", "계산기", "calculator", "시스템 명령", "사전", "dictionary",
                                "터미널", "terminal", "큰 글자 켜기"]
        // 기능 키워드 자체(battery·music·email·im·1p)와 앱 이름(음악·배터리 설정 패널)은 넣지 않는다: 그 말을 칠 때마다 설정 줄이 끼어든다. 요약에만 둔다.
        // "미니 플레이어" 도 넣지 않는다: 자모 퍼지로 "미리"(미리보기.app)에 맞는다 (SettingsProviderTests).
        case .integrations: return ["연동", "연동 기능", "integrations", "사용자 명령", "사용자 정의 명령", "custom commands", "재생 제어"]
        case .snippets: return ["스니펫", "snippet", "snippets", "snip", "자동 확장", "접두 문자", "text expansion", "expansion", "expand", "prefix"]
        // "hotkey" 는 호출 단축키 쪽 검색어다 (정확히 맞는 쪽이 먼저). 워크플로는 "hotkeys" 로 그다음에 나온다.
        // 드래그 휠의 홀드 한도 검색어는 "탭" 으로 시작하지 않게 둔다: "탭 …" 이 있으면 "탭" 만 쳐도 호출(더블 탭)보다 먼저 나온다.
        case .workflows: return ["워크플로", "workflow", "workflows", "alfred", "알프레드", "핫키", "워크플로 핫키", "hotkeys"]
        case .dragWheel: return ["드래그 휠", "드래그", "휠", "wheel", "drag", "변환", "convert", "변환 도구", "도구", "converter",
                                 "홀드", "홀드 한도", "ffmpeg", "pandoc", "imagemagick", "magick", "unar", "cwebp"]
        // "미리보기" 는 넣지 않는다: 미리보기.app 을 찾을 때(퍼지로 "미리" 도) 설정 줄이 끼어든다. 사이드바 전용 SettingsPage.keywords 에 있다.
        case .appearance: return ["모양", "유리", "투명", "투명도", "색조", "테마", "appearance", "theme", "glass", "opacity", "tint", "창 너비", "표시 줄 수", "결과 수", "글자", "글자색", "대비", "그림자", "contrast", "text", "shadow", "썸네일",
                                   "메뉴 막대 아이콘", "menu bar icon", "결과 단축키"]
        // "큰 글자"·"large type" 은 이 섹션에만 둔다 (기능 섹션에도 있으면 이름이 앞서는 기능 쪽이 먼저 나온다). 켜기/끄기는 기능 섹션의 요약 글로 찾는다.
        case .largeType: return ["큰 글자", "large type", "largetype", "글꼴", "페이드", "fade", "글자 감싸기", "화면 채우기"]
        case .statistics: return ["사용 통계", "통계", "usage", "stats", "statistics", "사용 기록"]
        case .system: return ["시스템", "로그인", "로그인 시 실행", "권한", "손쉬운 사용", "accessibility", "login", "system",
                              "전체 디스크 접근", "full disk access", "파일 및 폴더", "시작 안내", "permissions"]
        // "history"/"query" 같은 영어 말은 넣지 않는다: "quit" 이 퍼지로 맞아 시스템 명령 질의에 설정 줄이 끼어든다 (SettingsProviderTests)
        case .advanced: return ["고급", "advanced", "학습 데이터", "학습 초기화", "learning", "reset", "로그", "log", "데이터 폴더", "개발 훅", "debug",
                                "입력 기록", "기록"]
        }
    }

    /// 검색 결과 항목 ID
    var itemID: String { "settings:" + rawValue }
}
