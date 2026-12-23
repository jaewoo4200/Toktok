import Foundation
import ToktokCore

/// 설정 창 사이드바의 페이지 (Alfred 식 탭). 사이드바에 아이콘 + 이름으로 한 줄씩 보이고, 고르면 오른쪽에 그 페이지의 섹션들이 나온다.
/// 섹션(`SettingsSection`) → 페이지는 `SettingsSection.page` 가 정한다. case 순서는 사이드바 순서와 같다.
enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case general
    case search
    case features
    case snippets
    case clipboard
    case workflows
    case dragWheel
    case appearance
    case statistics
    case advanced

    var id: String { rawValue }

    /// 사이드바 이름이자 설정 검색 결과 제목
    var title: String {
        switch self {
        case .general: return "일반"
        case .search: return "검색"
        case .features: return "기능"
        case .snippets: return "스니펫"
        case .clipboard: return "클립보드"
        case .workflows: return "워크플로"
        case .dragWheel: return "드래그 휠"
        case .appearance: return "모양"
        case .statistics: return "사용 통계"
        case .advanced: return "고급"
        }
    }

    /// 사이드바 아이콘 (SF Symbol)
    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .search: return "magnifyingglass"
        case .features: return "square.grid.2x2.fill"
        case .snippets: return "text.quote"
        case .clipboard: return "doc.on.clipboard.fill"
        case .workflows: return "flowchart.fill"
        case .dragWheel: return "circle.grid.cross.fill"
        case .appearance: return "paintpalette.fill"
        case .statistics: return "chart.bar.fill"
        case .advanced: return "wrench.and.screwdriver.fill"
        }
    }

    /// 설정 검색 결과의 부제 (그 페이지에서 바꿀 수 있는 것)
    var summary: String {
        switch self {
        case .general: return "호출 단축키, 로그인 시 실행, 권한 상태"
        case .search: return "검색 범위, 기본 결과 종류, 연락처, 웹 검색 키워드, 브라우저 북마크(Safari·Chrome)"
        case .features: return "계산기·시스템 명령·큰 글자·사전·스니펫·터미널 켜기와 키워드, Caffeinate"
        case .snippets: return "스니펫 추가·삭제·순서 바꾸기, 키워드·이름·내용(서식 있는 텍스트, 자리 표시자) 편집, 모음(접두·접미 글자, 내보내기·가져오기), 아무 앱에서 자동 확장(스니펫별 허용, 접두 문자, 제외 앱, 문장 중간, 소리, 느린 앱 지연)"
        case .clipboard: return "클립보드 기록 켜기, 뷰어 핫키·키워드, ↩ 자동 붙여넣기, ⌘C⌘C 이어 붙이기, 기록할 종류, 보관 개수·종류별 기간, 최대 텍스트 크기, 제외 앱, 지우기 키워드"
        case .workflows: return "Alfred 워크플로 폴더, 워크플로 켜기와 설정, 핫키, 스크립트 제한 시간"
        case .dragWheel: return "파일 드래그 휠 켜기, 휠별 수정키, 탭 홀드 한도, JPEG 품질, PDF → 이미지 해상도, 변환 도구(ffmpeg·pandoc·LibreOffice·ImageMagick·unar) 설치 상태와 경로"
        case .appearance: return "유리 스타일·색조·어둡기, 다크 모드 테마, 표시 줄 수, 결과 최대 수, 창 너비, 메뉴 막대 아이콘, 큰 글자 모양"
        case .statistics: return "호출·검색·액션 횟수와 일별 그래프"
        case .advanced: return "검색 학습 데이터 초기화, 로그 파일, 데이터 폴더, 개발 훅 상태"
        }
    }

    /// 검색어 (이름 외에 이 페이지를 찾을 말들). 섹션이 따로 있는 말(호출, 연락처 …)은 섹션 쪽에 둔다.
    /// 설정 창 사이드바 검색에서만 쓴다 (런처는 섹션 검색어만 본다). 그래서 화면에 보이는 이름이지만 런처에서 자주 치는 말
    /// (브라우저·앱 이름, 기능 키워드 기본값 quit·define …)은 섹션이 아니라 여기에 둔다.
    var keywords: [String] {
        switch self {
        case .general: return ["일반", "general"]
        // 북마크·브라우저 북마크는 섹션(.bookmarks) 쪽에 있다 (섹션 줄이 먼저 나오게). 브라우저 이름은 런처에서 자주 치므로 여기에만 둔다.
        // "크롬" 은 넣지 않는다: 한글 조합 중간 글자 "클" 이 자모로 맞아 클립보드보다 이 페이지가 먼저 나온다 (SettingsWindowTests)
        case .search: return ["검색", "search", "브라우저", "safari", "사파리", "chrome", FeatureSettings.Defaults.bookmarkKeyword]
        case .features: return ["기능", "features", "계산기", "calculator", "시스템 명령", "사전", "dictionary",
                                "터미널", "terminal", "iterm",
                                "앱 종료", "디스크 추출", "볼륨", "뜻 찾기", "철자 확인", "삼각함수",
                                FeatureSettings.Defaults.quitKeyword, FeatureSettings.Defaults.ejectKeyword,
                                FeatureSettings.Defaults.volumeKeyword, FeatureSettings.Defaults.defineKeyword,
                                FeatureSettings.Defaults.spellKeyword]
        case .snippets: return ["스니펫", "snippet", "snippets", "snip", "자동 확장", "접두 문자", "text expansion", "expansion", "expand", "prefix"]
        case .clipboard: return ["클립보드", "clipboard", "clip", "복사 기록"]
        case .workflows: return ["워크플로", "workflow", "workflows", "alfred", "알프레드", "핫키", "워크플로 핫키", "hotkeys"]
        case .dragWheel: return ["드래그 휠", "드래그", "휠", "wheel", "drag", "변환", "convert", "변환 도구", "도구", "converter",
                                 "ffmpeg", "pandoc", "libreoffice", "soffice", "imagemagick", "magick", "unar", "cwebp", "webp",
                                 "jpeg", "homebrew", "brew", "해상도", "dpi", "PDF 해상도"]
        // "미리보기" 는 사이드바 전용: 런처 검색어에 넣으면 미리보기.app 을 찾을 때 설정 줄이 끼어든다
        // "다크 모드"·"라이트 모드" 는 사이드바 전용: 런처 검색어에 넣으면 시스템 명령 "다크 모드 전환" 을 칠 때 설정 줄이 끼어든다
        case .appearance: return ["모양", "appearance", "미리보기", "썸네일", "다크 모드", "라이트 모드", "dark mode", "light mode", "메뉴 막대", "menu bar"]
        case .statistics: return ["사용 통계", "통계", "usage", "statistics"]
        case .advanced: return ["고급", "advanced"]
        }
    }

    /// 이 페이지에 있는 섹션 (SettingsSection 순서)
    var sections: [SettingsSection] {
        SettingsSection.allCases.filter { $0.page == self }
    }

    /// 페이지 전체를 대표하는 섹션 (이름이 같은 섹션, 예: 모양 › 모양). 설정 검색에서 페이지와 섹션이 같이 맞으면 섹션 쪽만 보인다.
    var primarySection: SettingsSection? {
        sections.first { $0.title == title || $0.title.hasSuffix(" " + title) }
    }
}

extension SettingsSection {
    /// 이 섹션이 들어 있는 설정 창 페이지. 새 섹션을 추가하면 여기에 페이지를 적는다 (빠뜨리면 컴파일 오류).
    var page: SettingsPage {
        switch self {
        case .trigger, .system: return .general
        case .searchScope, .defaultKinds, .contacts, .webSearch, .bookmarks: return .search
        case .caffeinate, .features, .integrations: return .features
        case .snippets: return .snippets
        case .clipboard: return .clipboard
        case .workflows: return .workflows
        case .dragWheel: return .dragWheel
        case .appearance, .largeType: return .appearance
        case .statistics: return .statistics
        case .advanced: return .advanced
        }
    }
}

/// 설정 창 사이드바 검색의 결과 한 줄: 페이지 하나, 또는 페이지 안의 섹션 하나.
struct SettingsSearchResult: Identifiable, Hashable, Sendable {
    let page: SettingsPage
    /// nil 이면 페이지 맨 위를 연다
    let section: SettingsSection?

    var id: String { section.map { "section:" + $0.rawValue } ?? "page:" + page.rawValue }
    var title: String { section?.title ?? page.title }
    var subtitle: String { section.map { "\(page.title) · \($0.summary)" } ?? page.summary }
}

/// 설정 창 사이드바 검색. 런처의 설정 검색(SettingsProvider)과 같은 섹션 항목·매칭(한영 오타, 초성)을 쓰고,
/// 섹션이 따로 없는 페이지(스니펫, 클립보드 …)는 페이지 이름·검색어로 찾는다. 이름으로 안 맞으면 요약 글에 든 말(예: "ffmpeg")로도 찾는다.
@MainActor
enum SettingsSearch {
    static func results(for text: String) -> [SettingsSearchResult] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let entries = Self.entries
        var results = SettingsProvider.matches(text, in: entries.map(\.item)).compactMap { item in
            entries.first { $0.item.id == item.id }?.result
        }
        // 이름·검색어로 맞은 것 뒤에, 요약 글에 그 말이 든 것 (두 글자 이상)
        if text.count >= 2 {
            for entry in entries where !results.contains(entry.result) && entry.result.subtitle.localizedCaseInsensitiveContains(text) {
                results.append(entry.result)
            }
        }
        // 페이지를 대표하는 섹션이 맞았으면 같은 곳을 가리키는 페이지 줄은 뺀다
        let matchedSections = Set(results.compactMap(\.section))
        return results.filter { result in
            guard result.section == nil, let primary = result.page.primarySection else { return true }
            return !matchedSections.contains(primary)
        }
    }

    private struct Entry {
        let item: SearchItem
        let result: SettingsSearchResult
    }

    /// 섹션 항목은 SettingsProvider 의 것을 그대로 쓴다 (설정 창 전체 항목 "settings:" 는 뺀다)
    private static let entries: [Entry] = {
        let sections = SettingsProvider.makeItems().compactMap { item -> Entry? in
            guard let raw = item.payload[SettingsProvider.payloadKey], let section = SettingsSection(rawValue: raw) else { return nil }
            return Entry(item: item, result: SettingsSearchResult(page: section.page, section: section))
        }
        let pages = SettingsPage.allCases.map { page in
            Entry(
                item: SearchItem(
                    id: "settingsPage:" + page.rawValue,
                    title: page.title,
                    subtitle: page.summary,
                    kind: .command,
                    matchKeys: SettingsProvider.matchKeys([page.title] + page.keywords)
                ),
                result: SettingsSearchResult(page: page, section: nil)
            )
        }
        return pages + sections
    }()
}

/// 설정 창 사이드바 검색 칸의 이동 판단. 사이드바는 입력할 때마다 맨 위 결과를 연다.
/// 맞는 결과가 없어지면 직전 접두어가 연 엉뚱한 페이지에 머물지 않고, 검색을 시작하기 전에 보던 페이지로 돌아간다
/// (예: 워크플로 페이지에서 "클립" → 클립보드, "클립x" → 결과 없음 → 워크플로). 검색어를 지우면(Esc, ×) 지금 페이지에 그대로 있는다.
struct SettingsSidebarSearchState {
    enum Route: Equatable {
        /// 맨 위 결과를 연다 (사이드바에서도 그 줄을 고른다)
        case open(SettingsSearchResult)
        /// 맞는 결과가 없다: 검색을 시작하기 전 페이지로 돌아간다
        case restore(SettingsPage)
        /// 아무 데도 가지 않는다 (검색어를 지웠다)
        case stay
    }

    /// 검색을 시작하기 전에 보던 페이지. 검색어가 비면 지운다.
    private(set) var pageBeforeSearch: SettingsPage?

    /// 검색어가 바뀌었을 때 갈 곳. `currentPage` 는 지금 열린 페이지 (첫 글자를 칠 때 그 페이지를 기억한다).
    @MainActor
    mutating func queryChanged(to query: String, currentPage: SettingsPage) -> Route {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            pageBeforeSearch = nil
            return .stay
        }
        if pageBeforeSearch == nil { pageBeforeSearch = currentPage }
        if let first = SettingsSearch.results(for: text).first { return .open(first) }
        return pageBeforeSearch.map(Route.restore) ?? .stay
    }

    /// 검색어를 밖에서 비웠다 (창을 다시 열 때 등)
    mutating func reset() {
        pageBeforeSearch = nil
    }
}
