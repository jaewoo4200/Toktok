import AppKit
import ToktokCore

/// F-09 웹 검색. 설정의 `webSearchEngines` 키워드(`n`, `g`, `google`, `wiki`, `youtube` …)로 호출되고, 결과가 없을 때 Fallback 항목을 낸다.
///
/// 계약:
/// - 꺼진 엔진(`isEnabled == false`)은 키워드에도 Fallback 에도 없다.
/// - `.keyword(k)`: k 를 가진 엔진마다 항목 하나. 검색어가 비어 있으면 "○○ 열기"(홈). 순서는 설정 순.
///   단, 네 글자 이상 낱말 키워드(`maps`, `google`, `drive`, `translate` …)를 공백 없이 치기만 했을 때는 항목을 내지 않는다:
///   그 말은 앱 이름(지도, Google Chrome, Google Drive, 번역)이기도 해서, 키워드 항목이 늘 맨 위에 붙으면 ↩ 로 앱을 열 수 없다.
///   뒤에 공백이나 검색어를 치면(`maps `, `maps 서울`) 나온다. 짧은 키워드(`n`, `g`, `nt`)와 사이트 바로가기(`xkcd`)는 공백 없이도 나온다.
///   `{query}` 가 없는 엔진(사이트 바로가기)은 검색어와 무관하게 "○○ 열기" 로 템플릿 주소를 연다.
/// - Fallback: 설정의 Fallback 목록(`SettingsStore.fallbackEngines`, 순서는 사용자가 정한 대로)의 항목.
///   `.default` 모드에서 결과가 비었을 때만 SearchCoordinator 가 부른다.
/// - SearchItem.id = "web:" + 엔진 id (검색어와 무관하게 같은 id 라 사용 학습이 엔진 단위로 쌓인다). kind .webSearch, kindPriority 10, payload["url"].
/// - 아이콘: 엔진에 이미지 파일(`iconPath`)을 정했으면 그 그림(작은 파일만, 한 번 읽어 둔다), 아니면 SF Symbol.
@MainActor
final class WebSearchProvider: SearchProvider, KeywordSearchProvider, FallbackSearchProvider {
    let id = "web"
    private let settings: SettingsStore

    init(settings: SettingsStore) {
        self.settings = settings
    }

    var keywords: Set<String> {
        Set(settings.webSearchEngines.filter(\.isEnabled).flatMap(\.normalizedKeywords))
    }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    /// 공백 없이 키워드만 쳐도 "○○ 열기" 를 내는 키워드의 최대 길이
    static let bareKeywordMaxLength = 3

    /// 앱 이름과 겹치기 쉬운 '낱말 키워드'인지: 글자만으로 되고 `bareKeywordMaxLength` 보다 긴 키워드 (maps, google, drive …).
    /// 키워드만 친 경우는 여기서 거른다. 뒤에 인자가 붙은 경우(`google chrome`)에는 `sharesQueryWithPlainSearch` 로 보통 검색을 함께 돌린다.
    static func isWordKeyword(_ keyword: String) -> Bool {
        keyword.count > bareKeywordMaxLength && keyword.allSatisfy(\.isLetter)
    }

    /// 낱말 키워드(google, youtube, drive …) 뒤에 글자가 붙어도 원문 전체로 앱·파일 검색을 함께 돌린다:
    /// "google chrome" 에서 Chrome 앱이 웹 줄 위에 남는다 (SearchCoordinator). 짧은 키워드(g, n, nt)는 웹 줄만.
    func sharesQueryWithPlainSearch(keyword: String) -> Bool {
        Self.isWordKeyword(keyword)
    }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard let keyword = query.keyword else { return [] }
        let isBareWord = query.text.isEmpty && query.raw.last?.isWhitespace != true && Self.isWordKeyword(keyword)
        return settings.webSearchEngines
            .filter { $0.isEnabled && $0.normalizedKeywords.contains(keyword) && !(isBareWord && $0.hasPlaceholder) }
            .compactMap { Self.item(for: $0, text: query.text) }
    }

    func fallbackItems(for query: ParsedQuery) -> [SearchItem] {
        guard query.mode == .default, !query.text.isEmpty else { return [] }
        return settings.fallbackEngines.compactMap { Self.item(for: $0, text: query.text) }
    }

    static func item(for engine: WebSearchEngine, text: String) -> SearchItem? {
        guard let url = engine.url(for: text) else { return nil }
        let title = text.isEmpty || !engine.hasPlaceholder ? "\(engine.title) 열기" : "\(engine.title)에서 “\(text)” 검색"
        return SearchItem(
            id: "web:\(engine.id)",
            title: title,
            subtitle: engine.hasPlaceholder ? (engine.host ?? url.absoluteString) : url.absoluteString,
            kind: .webSearch,
            matchKeys: [title],
            icon: icon(for: engine),
            payload: [WebSearchPayload.url: url.absoluteString],
            kindPriority: 10
        )
    }

    /// 엔진 아이콘. 이미지 파일을 읽지 못하면(없음, 너무 큼) SF Symbol.
    static func icon(for engine: WebSearchEngine) -> IconHint {
        if let path = engine.iconPath, let data = WebSearchIconCache.data(at: path) {
            return .imageData(data)
        }
        return .systemSymbol(engine.symbol.isEmpty ? "globe" : engine.symbol)
    }
}

/// 엔진 아이콘 이미지 파일을 한 번만 읽어 둔다 (검색할 때마다 디스크를 읽지 않게). 파일이 바뀌면 경로를 다시 고르면 된다.
@MainActor
enum WebSearchIconCache {
    /// 아이콘으로 읽을 최대 파일 크기
    static let maxBytes = 1_000_000
    private static var cache: [String: Data] = [:]

    /// 읽은 그림만 기억한다 (없거나 너무 큰 파일은 다음에 다시 본다: 외장 디스크를 나중에 붙이는 경우)
    static func data(at path: String) -> Data? {
        if let cached = cache[path] { return cached }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maxBytes,
              let data = try? Data(contentsOf: url)
        else { return nil }
        cache[path] = data
        return data
    }

    static func forget(_ path: String) {
        cache[path] = nil
    }

    /// 아이콘으로 쓸 수 없는 이유 (쓸 수 있으면 nil): 1MB 를 넘거나 그림으로 읽히지 않는 파일
    static func problem(with url: URL) -> String? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return "파일을 읽을 수 없습니다" }
        guard size <= maxBytes else { return "1MB 이하 그림만 쓸 수 있습니다 (이 파일은 \(size / 1_000_000)MB)" }
        guard NSImage(contentsOf: url) != nil else { return "그림으로 읽을 수 없는 파일입니다" }
        return nil
    }
}
