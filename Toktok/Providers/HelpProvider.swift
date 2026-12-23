import AppKit
import ToktokCore

/// 키워드를 가진 기능 하나 (도움말 `?keywords` 의 묶음)
struct HelpKeywordOwner: Equatable {
    var name: String
    var providerID: String
    var keywords: Set<String>
}

/// 단축키 안내 한 줄 (도움말 `?hotkeys`)
struct HelpHotkey: Equatable {
    /// 키 표기 (예: "⌥ 더블 탭", "⌘↩")
    var keys: String
    var title: String
    /// ↩ 로 열 설정 섹션
    var section: SettingsSection
}

/// 도움말 (Alfred 의 Clever Question Mark 대응). `?` 로 시작하는 입력에 톡톡의 키워드·단축키·기능 안내를 결과로 낸다.
///
/// - `?`: 주제 목록 (`?keywords`, `?hotkeys`, `?기능이름`). ↩ 그 주제를 검색창에 넣는다.
/// - `?keywords` (`?키워드`): 지금 등록된 키워드 전부를 기능별로 (웹 검색·기능·워크플로 키워드 포함). ↩ 그 키워드를 검색창에 넣는다.
/// - `?hotkeys` (`?단축키`, `?핫키`): 런처 호출·클립보드 뷰어 핫키, 런처 안의 키, 워크플로 핫키(등록된 것). ↩ 그 설정 섹션을 연다.
/// - `?그 밖의 글자`: 이름이 맞는 기능 안내(↩ 설정 섹션) + 그 글자로 시작하는 키워드.
///
/// 키워드 목록과 핫키는 주입한다 (앱: AppDelegate 의 프로바이더들과 설정, 워크플로 핫키 계획은 읽기만). 항목은 kind .command, kindPriority 85.
@MainActor
final class HelpProvider: KeywordSearchProvider {
    let id = "help"
    static let keyword = "?"

    private let keywordOwners: @MainActor () -> [HelpKeywordOwner]
    private let hotkeys: @MainActor () -> [HelpHotkey]

    init(
        keywordOwners: @escaping @MainActor () -> [HelpKeywordOwner] = HelpProvider.liveKeywordOwners,
        hotkeys: @escaping @MainActor () -> [HelpHotkey] = HelpProvider.liveHotkeys
    ) {
        self.keywordOwners = keywordOwners
        self.hotkeys = hotkeys
    }

    var keywords: Set<String> { [Self.keyword] }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    static let keywordTopics: Set<String> = ["keywords", "keyword", "키워드"]
    static let hotkeyTopics: Set<String> = ["hotkeys", "hotkey", "단축키", "핫키", "shortcuts"]

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard query.keyword == Self.keyword else { return [] }
        let text = query.text.lowercased()
        if text.isEmpty { return Self.topicItems() }
        if Self.keywordTopics.contains(text) { return keywordItems(matching: "") }
        if Self.hotkeyTopics.contains(text) { return hotkeys().map(Self.hotkeyItem) }
        return Array((featureItems(matching: query.text) + keywordItems(matching: text)).prefix(max(limit, 1)))
    }

    // MARK: - 주제

    static func topicItems() -> [SearchItem] {
        [
            fillItem(id: "help:topic:keywords", title: "?keywords", subtitle: "등록된 키워드 모두 보기 (웹 검색·기능·워크플로)", fill: "?keywords", symbol: "textformat.abc"),
            fillItem(id: "help:topic:hotkeys", title: "?hotkeys", subtitle: "단축키 보기 (런처 호출, 런처 안의 키, 워크플로 핫키)", fill: "?hotkeys", symbol: "keyboard"),
            fillItem(id: "help:topic:feature", title: "?기능 이름", subtitle: "예: ?계산기, ?클립보드, ?웹 검색 — 그 기능의 안내와 키워드", fill: "?", symbol: "questionmark.circle"),
        ]
    }

    // MARK: - 키워드

    /// 키워드 줄들 (기능 순, 기능 안에서는 키워드 이름순). `prefix` 가 비어 있지 않으면 그 글자로 시작하는 키워드만.
    private func keywordItems(matching prefix: String) -> [SearchItem] {
        var items: [SearchItem] = []
        var seen = Set<String>()
        for owner in keywordOwners() where owner.providerID != id {
            for keyword in owner.keywords.sorted() where prefix.isEmpty || keyword.hasPrefix(prefix) {
                guard seen.insert("\(owner.providerID)|\(keyword)").inserted else { continue }
                let fill = QueryParser.isSymbolKeyword(keyword) ? keyword : keyword + " "
                items.append(Self.fillItem(
                    id: "help:keyword:\(owner.providerID):\(keyword)",
                    title: keyword,
                    subtitle: "\(owner.name) · ↩ 검색창에 넣기",
                    fill: fill,
                    symbol: "character.cursor.ibeam"
                ))
            }
        }
        return items
    }

    // MARK: - 단축키

    static func hotkeyItem(_ hotkey: HelpHotkey) -> SearchItem {
        SearchItem(
            id: "help:hotkey:\(hotkey.keys)|\(hotkey.title)",
            title: "\(hotkey.keys)  \(hotkey.title)",
            subtitle: "↩ 설정 › \(hotkey.section.title)",
            kind: .command,
            icon: .systemSymbol("keyboard"),
            payload: [SettingsProvider.payloadKey: hotkey.section.rawValue, ActionRegistry.defaultActionPayloadKey: "openSettings"],
            kindPriority: 85
        )
    }

    // MARK: - 기능

    /// 기능 안내 한 가지
    struct Feature {
        var name: String
        var aliases: [String]
        var summary: String
        var section: SettingsSection
        /// 이 기능의 키워드를 가진 프로바이더 id (부제에 지금 키워드를 보인다)
        var providerIDs: [String]
    }

    /// 톡톡 기능 안내 (설명은 톡톡의 동작을 우리 말로 적은 것)
    static let features: [Feature] = [
        Feature(name: "계산기", aliases: ["calculator", "calc", "계산"], summary: "수식을 치면 맨 위에 결과. 끝에 = 로 이어 계산, = 키워드는 늘 계산. 삼각함수는 기본이 도(sin 45), 45°·45도·1.5 rad 처럼 단위를 붙이거나 설정에서 바꿈", section: .features, providerIDs: ["calculator"]),
        Feature(name: "웹 검색", aliases: ["web search", "web", "검색 엔진", "fallback", "url"], summary: "키워드 + 검색어, 주소를 치면 바로 열기, 결과가 없으면 Fallback", section: .webSearch, providerIDs: ["web"]),
        Feature(name: "시스템 명령", aliases: ["system", "quit", "eject", "hide", "휴지통"], summary: "잠자기·잠금·재시작·휴지통 열기, quit·forcequit·hide·eject·vol", section: .features, providerIDs: ["system"]),
        Feature(name: "사전", aliases: ["dictionary", "define", "spell", "철자"], summary: "define 뜻 찾기, spell 철자 확인 (↩ 고친 철자 복사)", section: .features, providerIDs: ["dictionary"]),
        Feature(name: "클립보드", aliases: ["clipboard", "clip", "복사 기록"], summary: "복사한 글·그림 기록을 찾아 붙여넣기", section: .clipboard, providerIDs: ["clipboard"]),
        Feature(name: "스니펫", aliases: ["snippet", "snip", "자동 확장"], summary: "자주 쓰는 글을 키워드로 붙여넣기, 아무 앱에서 자동 확장", section: .snippets, providerIDs: ["snippets"]),
        Feature(name: "터미널", aliases: ["terminal", "shell", "명령"], summary: "> 뒤의 명령을 터미널·iTerm·사용자 스크립트로 실행", section: .features, providerIDs: ["terminal"]),
        Feature(name: "북마크", aliases: ["bookmarks", "bm", "safari", "chrome"], summary: "Safari·Chrome 북마크를 제목·주소로 찾기", section: .bookmarks, providerIDs: ["bookmarks"]),
        Feature(name: "Caffeinate", aliases: ["caffeinate", "caf", "잠자기 방지"], summary: "정한 시간 동안 잠자기 막기", section: .caffeinate, providerIDs: ["caffeinate"]),
        Feature(name: "연락처", aliases: ["contacts", "call", "sms", "전화"], summary: "이름·초성·번호로 찾고 카드·전화·문자", section: .contacts, providerIDs: ["contacts"]),
        Feature(name: "워크플로", aliases: ["workflows", "workflow", "alfred"], summary: "Alfred 워크플로 키워드·핫키 실행", section: .workflows, providerIDs: ["workflows"]),
        Feature(name: "파일 검색", aliases: ["files", "open", "find", "in", "tags", "태그"], summary: "앞에 공백·open 은 모든 파일, find 는 ↩ 가 Finder 에서 보기, ' 는 부분 일치, in 은 내용, tags 는 태그, * 는 와일드카드", section: .searchScope, providerIDs: []),
        Feature(name: "파일 탐색", aliases: ["browse", "folder", "폴더 탐색", "previous", "파일 버퍼", "buffer"], summary: "/ 나 ~ 로 시작하면 폴더 내용. ↩·⌘↓ 들어가기, ⌫·⌘↑ 상위, . 숨김 파일, previous·⌥⌘/ 마지막 폴더, ⌥↑↓←→⌫ 파일 버퍼", section: .searchScope, providerIDs: []),
        Feature(name: "큰 글자", aliases: ["large type"], summary: "⌘L: 선택한 결과나 친 글자를 화면 가운데 크게", section: .features, providerIDs: []),
        Feature(name: "드래그 휠", aliases: ["drag wheel", "wheel", "변환"], summary: "파일을 끄는 중 수정키 탭으로 변환·도구 휠", section: .dragWheel, providerIDs: []),
    ]

    private func featureItems(matching text: String) -> [SearchItem] {
        let variants = QueryVariants.expand(text).all
        let owners = Dictionary(keywordOwners().map { ($0.providerID, $0) }, uniquingKeysWith: { first, _ in first })
        var scored: [(item: SearchItem, score: Double)] = []
        for (index, feature) in Self.features.enumerated() {
            let keys = SystemCommandProvider.matchKeys(for: [feature.name] + feature.aliases)
            var best: Double?
            for variant in variants {
                if let match = FuzzyMatcher.bestMatch(variant, keys: keys), match.kind >= .wordStart, match.score > (best ?? -1) { best = match.score }
            }
            guard let best else { continue }
            let current = feature.providerIDs.compactMap { owners[$0] }.flatMap(\.keywords).sorted()
            let keywordText = current.isEmpty ? "" : " · 키워드 " + current.prefix(6).joined(separator: ", ")
            let item = SearchItem(
                id: "help:feature:\(index)",
                title: feature.name,
                subtitle: feature.summary + keywordText + " · ↩ 설정",
                kind: .command,
                icon: .systemSymbol("questionmark.circle"),
                payload: [SettingsProvider.payloadKey: feature.section.rawValue, ActionRegistry.defaultActionPayloadKey: "openSettings"],
                kindPriority: 85
            )
            scored.append((item, best))
        }
        return scored.sorted { $0.score > $1.score }.map(\.item)
    }

    // MARK: -

    /// ↩ 로 검색창에 `fill` 을 넣는 줄 (실행하지 않는 무효 항목 + 자동완성 문자열)
    static func fillItem(id: String, title: String, subtitle: String, fill: String, symbol: String) -> SearchItem {
        SearchItem(
            id: id,
            title: title,
            subtitle: subtitle,
            kind: .command,
            icon: .systemSymbol(symbol),
            payload: [LauncherViewModel.invalidPayloadKey: "1", LauncherViewModel.autocompletePayloadKey: fill],
            kindPriority: 85
        )
    }

    // MARK: - 앱 연결

    /// 앱의 키워드 프로바이더들 (AppDelegate). 테스트 호스트처럼 앱 위임자가 없으면 빈 목록.
    static func liveKeywordOwners() -> [HelpKeywordOwner] {
        guard let delegate = NSApp.delegate as? AppDelegate else { return [] }
        return delegate.providers.compactMap { provider in
            guard let keywordProvider = provider as? KeywordSearchProvider else { return nil }
            return HelpKeywordOwner(name: AppDelegate.keywordFeatureName(provider.id), providerID: provider.id, keywords: keywordProvider.keywords)
        }
    }

    /// 런처 호출·클립보드 뷰어 핫키, 런처 안의 키, 워크플로 핫키 (워크플로 핫키 계획은 읽기만)
    static func liveHotkeys() -> [HelpHotkey] {
        hotkeyRows(
            trigger: SettingsStore.shared.triggerModifier,
            clipboardViewer: ClipboardHistory.shared.settings.viewerHotkey,
            universalActions: UniversalActionsSettings.shared.hotkey,
            workflowEntries: WorkflowHotkeyController.shared.plan.entries
        )
    }

    /// `liveHotkeys` 의 줄 만들기 (설정값을 받는다. 테스트는 값을 직접 넣는다). 꺼진 핫키(nil)는 줄이 없다.
    static func hotkeyRows(
        trigger: ModifierKey,
        clipboardViewer: HotkeyCombo?,
        universalActions: HotkeyCombo?,
        workflowEntries: [HotkeyPlanEntry]
    ) -> [HelpHotkey] {
        var rows = [HelpHotkey(keys: "\(trigger.symbol) 더블 탭", title: "런처 열기·닫기", section: .trigger)]
        if let viewer = clipboardViewer {
            rows.append(HelpHotkey(keys: viewer.displayString(), title: "클립보드 기록 열기", section: .clipboard))
        }
        if let universal = universalActions {
            rows.append(HelpHotkey(keys: universal.displayString(), title: "Finder 에서 고른 파일·고른 글자의 액션 목록", section: .trigger))
        }
        rows += launcherKeys
        for entry in workflowEntries where entry.isArmed {
            let workflowTrigger = entry.candidate.trigger
            let combo = HotkeyCombo(keyCode: workflowTrigger.keyCode, modifiers: workflowTrigger.modifiers)
            rows.append(HelpHotkey(keys: combo.displayString(keyString: workflowTrigger.keyString), title: "워크플로 ‘\(entry.candidate.workflowName)’", section: .workflows))
        }
        return rows
    }

    /// 런처 안에서 쓰는 키 (톡톡의 키 배치)
    static let launcherKeys: [HelpHotkey] = [
        HelpHotkey(keys: "↩", title: "선택한 결과 실행", section: .trigger),
        HelpHotkey(keys: "⌘↩", title: "Finder 에서 보기 · 연락처는 문자 · quit 은 강제 종료", section: .trigger),
        HelpHotkey(keys: "⌥↩", title: "경로·값·URL 복사", section: .trigger),
        HelpHotkey(keys: "⌃↩", title: "친 글자를 첫 번째 Fallback 으로 웹 검색", section: .webSearch),
        HelpHotkey(keys: "→ · ⌃ 탭", title: "액션 목록", section: .trigger),
        HelpHotkey(keys: "⌘L", title: "크게 보기", section: .features),
        HelpHotkey(keys: "⌘C", title: "선택한 결과 복사 (글자를 고르지 않았을 때)", section: .trigger),
        HelpHotkey(keys: "Tab", title: "결과 이름으로 검색창 채우기", section: .trigger),
        HelpHotkey(keys: "↑", title: "빈 검색창에서 지난 입력", section: .advanced),
        HelpHotkey(keys: "fn⌫", title: "클립보드·URL 기록 항목 지우기", section: .clipboard),
        HelpHotkey(keys: "⌘↓", title: "선택한 폴더 안으로 탐색 (폴더가 아니면 맨 아래 줄)", section: .searchScope),
        HelpHotkey(keys: "⌘↑", title: "탐색 중 상위 폴더 (탐색 중이 아니면 맨 위 줄)", section: .searchScope),
        HelpHotkey(keys: "⌥⌘/", title: "마지막으로 탐색한 폴더", section: .searchScope),
        HelpHotkey(keys: "⌥↑ · ⌥↓", title: "파일 버퍼에 넣기/빼기 · 넣고 다음 줄", section: .searchScope),
        HelpHotkey(keys: "⌥← · ⌥⌫", title: "파일 버퍼의 마지막 항목 빼기 · 비우기", section: .searchScope),
        HelpHotkey(keys: "⌥→", title: "파일 버퍼 전체에 액션 목록", section: .searchScope),
        HelpHotkey(keys: "⌘⇧I", title: "탐색 중 Quick Look 미리보기 켜고 끄기", section: .searchScope),
        HelpHotkey(keys: "⌘,", title: "톡톡 설정", section: .trigger),
        HelpHotkey(keys: "⌘⎋", title: "바로 닫기", section: .trigger),
    ]
}
