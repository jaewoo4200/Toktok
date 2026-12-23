import Foundation
import ToktokCore

/// F-09 주소 바로 열기. 기본 모드 입력이 웹 주소 모양(`URLDetector`: `naver.com/abc`, `google.co.uk`, `https://…`)이면
/// "주소 열기" 줄 하나를 맨 위에 고정한다 (PinnedSearchProvider). ↩ 기본 브라우저에서 열고 URL 기록에 남김, ⌥↩ URL 복사.
///
/// 계약: id "url:typed", kind .webSearch, kindPriority 100, payload["url"] + 기본 액션 `OpenTypedURLAction`.
/// 주소 모양이 아니면 빈 배열 (보통 검색 결과가 그대로 보인다). 결과가 생기므로 그 글자로 Fallback 웹 검색은 뜨지 않는다.
@MainActor
final class URLProvider: PinnedSearchProvider {
    let id = "url"

    func warmUp() async {}

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard query.mode == .default, let url = URLDetector.url(from: query.text) else { return [] }
        return [Self.item(for: url, typed: query.text)]
    }

    /// 제목·부제에는 사용자 이름·비밀번호를 뗀 주소를 보인다 (여는 주소는 그대로).
    static func item(for url: URL, typed: String) -> SearchItem {
        let shown = URLHistory.withoutUserInfo(url.absoluteString)
        let hasUserInfo = shown != url.absoluteString
        return SearchItem(
            id: "url:typed",
            title: hasUserInfo ? URLHistory.stripped(shown) : typed,
            subtitle: "↩ 기본 브라우저에서 열기 · ⌥↩ URL 복사 · \(shown)",
            kind: .webSearch,
            matchKeys: [hasUserInfo ? URLHistory.stripped(shown) : typed],
            icon: .systemSymbol("link"),
            payload: [
                WebSearchPayload.url: url.absoluteString,
                ActionRegistry.defaultActionPayloadKey: OpenTypedURLAction.actionID,
            ],
            kindPriority: 100
        )
    }
}

/// F-09 URL 기록. 기본 모드에서 검색어(앞의 `https://`·`www.` 무시)로 시작하는 기록을 낸다 (보통 결과와 함께 랭킹, 최근 순으로 넘긴다).
/// ↩ 다시 열기(기록 갱신), ⌥↩ URL 복사, fn⌫·액션 목록 "기록에서 삭제", 액션 목록 "URL 기록 모두 지우기".
///
/// 계약: id "urlHistory:" + 주소, kind .webSearch, kindPriority 45 (파일 40 위, 폴더 60 아래), 2글자 이상.
/// 지금 친 글이 곧 주소인 기록(위의 "주소 열기" 줄과 같은 주소)은 빼서 두 줄이 겹치지 않게 한다.
@MainActor
final class URLHistoryProvider: SearchProvider {
    let id = "urlHistory"
    private let store: URLHistoryStore

    init(store: URLHistoryStore = .shared) {
        self.store = store
    }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 2 }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard query.mode == .default, !query.text.contains(where: \.isWhitespace) else { return [] }
        let typed = URLDetector.url(from: query.text).map { URLHistory.withoutUserInfo($0.absoluteString) }
        return store.matches(query.text, limit: min(limit, Self.maxItems))
            .filter { $0.url != typed }
            .map(Self.item)
    }

    /// 한 번에 내는 기록 수
    static let maxItems = 10

    static func item(_ entry: URLHistoryEntry) -> SearchItem {
        let host = URL(string: entry.url)?.host.map { [URLHistory.stripped($0)] } ?? []
        return SearchItem(
            id: URLHistoryStore.itemID(for: entry.url),
            title: entry.display,
            subtitle: "최근 연 주소 · \(entry.count)번 · ↩ 열기 · fn⌫ 기록에서 삭제",
            kind: .webSearch,
            matchKeys: [entry.display] + host,
            icon: .systemSymbol("clock.arrow.circlepath"),
            payload: [
                WebSearchPayload.url: entry.url,
                URLHistoryPayload.url: entry.url,
                ActionRegistry.defaultActionPayloadKey: OpenTypedURLAction.actionID,
            ],
            kindPriority: 45
        )
    }
}
