import Foundation
import ToktokCore

/// F-13 클립보드 기록 키워드 (기본 `clip`, `cb`, `clipboard`. 설정 `ClipboardSettings.keywords` 로 바꾼다).
///
/// 계약:
/// - 키워드는 질의마다 설정에서 읽는다 (SearchCoordinator 가 `allKeywords` 를 질의마다 다시 모으므로 바꾸면 바로 반영된다).
/// - `clip`: 기록을 최신순으로. `clip 검색어`: 내용·파일 이름·복사한 앱 이름에 검색어 토큰이 모두 든 항목을 최신순으로 (`ClipboardSearch`).
/// - 기록이 비어 있으면 안내 항목 하나 (↩ 로 설정 열기). 검색어에 맞는 항목이 없으면 빈 배열.
/// - SearchItem.id = "clip:" + 항목 ID. kind .clipboard, payload[ClipboardPayload.entryID], 기본 액션은 붙여넣기.
/// - 아이콘: 이미지는 미리보기, 파일은 첫 파일의 아이콘, 텍스트는 복사한 앱 아이콘 (없으면 종류별 심볼).
/// - ⌘L 큰 글자: 요약(`textPreview`)이 전체 텍스트면 payload[LargeTypePayload.text] 에 바로 싣는다. 더 길면 싣지 않고
///   `LargeTypeAction` 이 실행할 때 저장소에서 전체를 읽는다 (검색마다 전체 텍스트를 읽지 않게).
@MainActor
final class ClipboardProvider: SearchProvider, KeywordSearchProvider {
    let id = "clipboard"
    var keywords: Set<String> { Set(history.settings.keywords) }
    private let history: ClipboardHistory
    /// 빈 뷰어 맨 위 '모든 스니펫' 줄의 ↩ 가 검색창에 채울 글자 (예 "snip "). nil 이면 줄을 넣지 않는다 (스니펫 기능 꺼짐, 테스트 기본).
    private let snippetListQuery: @MainActor () -> String?

    /// `snippetListQuery`: 앱은 `ClipboardProvider.snippetListQuery(features:)` 를 넘긴다. 기본은 줄 없음.
    init(history: ClipboardHistory = .shared, snippetListQuery: @escaping @MainActor () -> String? = { nil }) {
        self.history = history
        self.snippetListQuery = snippetListQuery
    }

    /// 스니펫 기능이 켜져 있으면 스니펫 키워드 칸의 첫 키워드 + 공백 (Alfred: 클립보드 뷰어 위쪽의 'All Snippets' 로 스니펫 목록에 들어간다)
    static func snippetListQuery(features: FeatureSettings) -> @MainActor () -> String? {
        { [weak features] in
            guard let features, features.snippetsEnabled else { return nil }
            return SnippetViewerKeywords.ordered(features.snippetKeyword).first.map { $0 + " " }
        }
    }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    /// 뷰어는 보관 중인 기록 전체를 스크롤해 볼 수 있게 보관 개수만큼 보인다 (런처 목록은 지연 그리기라 수천 줄도 보이는 줄만 만든다)
    func keywordModeResultLimit(defaultLimit: Int) -> Int {
        max(defaultLimit, history.settings.maxEntries) + 1   // + 맨 위 '모든 스니펫' 줄
    }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard let keyword = query.keyword, keywords.contains(keyword) else { return [] }
        // 검색어 없이 연 뷰어 맨 위: 스니펫 목록으로 들어가는 줄
        let header = query.text.isEmpty ? snippetListQuery().map(Self.snippetListItem) : nil
        // 헤더는 결과 수 한도에 넣지 않는다 (`keywordModeResultLimit` 가 한 줄을 더 준다): 꽉 찬 기록도 전부 보인다
        let entries = history.search(query.text, limit: header == nil ? limit : max(limit - 1, 0))
        guard !entries.isEmpty else {
            return [header].compactMap { $0 } + (history.entries.isEmpty ? [emptyItem()] : [])
        }
        let now = Date()
        let home = NSHomeDirectory()
        // 출처 앱 경로는 몇 개뿐이라 한 검색 안에서 한 번씩만 확인한다
        var appExistence: [String: Bool] = [:]
        let appExists: (String) -> Bool = { path in
            if let known = appExistence[path] { return known }
            let exists = FileManager.default.fileExists(atPath: path)
            appExistence[path] = exists
            return exists
        }
        return [header].compactMap { $0 } + entries.map { Self.item(for: $0, now: now, homeDirectory: home, appExists: appExists) }
    }

    /// '모든 스니펫' 줄: 무효 항목 + 자동완성 문자열이라 ↩·Tab 이 검색창을 스니펫 키워드로 바꾼다 (LauncherViewModel 의 무효 항목 경로).
    /// kind 가 `.clipboard` 가 아니어서 클립 액션(붙여넣기·삭제·fn⌫)이 붙지 않는다.
    static func snippetListItem(query: String) -> SearchItem {
        SearchItem(
            id: "clip:allSnippets",
            title: "모든 스니펫",
            subtitle: "↩ 스니펫 목록 열기 (\(query.trimmingCharacters(in: .whitespaces)))",
            kind: .other,
            icon: .systemSymbol("text.quote"),
            // 안내 줄 표식: 처음 선택과 ⌘N 번호는 이 줄을 건너뛴다 (뷰어를 열고 ↩ = 가장 최근 클립)
            payload: [
                LauncherViewModel.invalidPayloadKey: "1",
                LauncherViewModel.autocompletePayloadKey: query,
                LauncherViewModel.listHeaderPayloadKey: "1",
            ],
            kindPriority: 100
        )
    }

    static func item(for entry: ClipboardEntry, now: Date, homeDirectory: String?,
                     appExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> SearchItem {
        let title = ClipboardFormatter.title(for: entry)
        var payload = [
            ClipboardPayload.entryID: entry.id,
            ClipboardPayload.kind: entry.kind.rawValue,
            ActionRegistry.defaultActionPayloadKey: ClipboardPasteAction.actionID,
        ]
        if entry.kind == .text, entry.hasFullTextPreview {
            payload[LargeTypePayload.text] = entry.textPreview
        }
        return SearchItem(
            id: "clip:\(entry.id)",
            title: title,
            subtitle: ClipboardFormatter.subtitle(for: entry, now: now, homeDirectory: homeDirectory),
            kind: .clipboard,
            matchKeys: [title],
            icon: icon(for: entry, appExists: appExists),
            payload: payload,
            kindPriority: 100
        )
    }

    /// 아이콘 힌트. 파일 존재 확인은 줄마다 하지 않는다 (리뷰 D 23: 뷰어가 보관 개수만큼 만들므로):
    /// 파일 클립은 경로 그대로(아이콘은 보이는 줄을 그릴 때 IconProvider 가 늦게 만든다), 출처 앱은 같은 경로를 한 번만 확인한다(`appExists`).
    static func icon(for entry: ClipboardEntry, appExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> IconHint {
        switch entry.kind {
        case .image:
            if let thumbnail = entry.thumbnail { return .imageData(thumbnail) }
            return .systemSymbol("photo")
        case .files:
            if let first = entry.filePaths.first { return .fileAtPath(first) }
            return .systemSymbol("doc.on.doc")
        case .text:
            if let app = entry.sourcePath, appExists(app) { return .fileAtPath(app) }
            return .systemSymbol("text.alignleft")
        }
    }

    private func emptyItem() -> SearchItem {
        let subtitle = history.settings.isEnabled
            ? "텍스트·이미지·파일을 복사하면 여기에 쌓입니다 · ↩ 설정 열기"
            : "클립보드 기록이 꺼져 있습니다 · ↩ 설정 열기"
        return SearchItem(
            id: "clip:empty",
            title: "클립보드 기록이 비어 있습니다",
            subtitle: subtitle,
            kind: .clipboard,
            icon: .systemSymbol("clipboard"),
            payload: [ClipboardPayload.info: "empty"],
            kindPriority: 100
        )
    }
}
