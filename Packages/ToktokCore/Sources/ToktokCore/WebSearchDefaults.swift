import Foundation

/// 기본 웹 검색 엔진 목록과, 이전 버전 설정에 새 기본 엔진을 합치는 규칙.
///
/// 기본 목록 = 사용자의 Alfred 워크플로 키워드(n, g, d, nt, namu, dmap) + Alfred 의 기본 웹 검색에 대응하는 키워드
/// (google, wiki, youtube, maps, translate, images, lucky, gmail, drive, twitter, amazon, imdb, ebay, bing, duck, yahoo, linkedin,
/// facebook, wolfram, pinterest). 키워드 목록의 근거는 Alfred 공개 도움말(features/web-search, cheatsheet)이고, 주소는 각 사이트의
/// 공개 검색 주소다. 기본 엔진도 사용자가 끄거나(`isEnabled`) 지울 수 있다.
extension WebSearchEngine {
    public static let defaults: [WebSearchEngine] = [
        WebSearchEngine(id: "naver", keywords: ["n", "na", "ns"], title: "네이버", urlTemplate: "https://search.naver.com/search.naver?query={query}", symbol: "globe", isFallback: true),
        WebSearchEngine(id: "google", keywords: ["g", "google"], title: "구글", urlTemplate: "https://www.google.com/search?q={query}", symbol: "globe", isFallback: true),
        WebSearchEngine(id: "daum", keywords: ["d", "ds"], title: "다음", urlTemplate: "https://search.daum.net/search?q={query}", symbol: "globe", isFallback: true),
        WebSearchEngine(id: "naverDict", keywords: ["nt"], title: "네이버 사전", urlTemplate: "https://dict.naver.com/search.dict?query={query}", symbol: "character.book.closed"),
        WebSearchEngine(id: "namu", keywords: ["namu"], title: "나무위키", urlTemplate: "https://namu.wiki/go/{query}", symbol: "books.vertical"),
        WebSearchEngine(id: "kakaoMap", keywords: ["dmap"], title: "카카오맵(다음 지도)", urlTemplate: "https://map.kakao.com/link/search/{query}", symbol: "map"),
        WebSearchEngine(id: "wikipedia", keywords: ["wiki"], title: "위키백과", urlTemplate: "https://ko.wikipedia.org/w/index.php?search={query}", symbol: "books.vertical"),
        WebSearchEngine(id: "youtube", keywords: ["youtube"], title: "YouTube", urlTemplate: "https://www.youtube.com/results?search_query={query}", symbol: "play.rectangle"),
        WebSearchEngine(id: "googleMaps", keywords: ["maps"], title: "구글 지도", urlTemplate: "https://maps.google.com/maps?q={query}", symbol: "map"),
        WebSearchEngine(id: "googleTranslate", keywords: ["translate"], title: "구글 번역", urlTemplate: "https://translate.google.com/?sl=auto&text={query}&op=translate", symbol: "character.bubble"),
        WebSearchEngine(id: "googleImages", keywords: ["images"], title: "구글 이미지", urlTemplate: "https://www.google.com/search?tbm=isch&q={query}", symbol: "photo"),
        WebSearchEngine(id: "googleLucky", keywords: ["lucky"], title: "구글 I'm Feeling Lucky", urlTemplate: "https://www.google.com/search?btnI=1&q={query}", symbol: "dice"),
        WebSearchEngine(id: "gmail", keywords: ["gmail"], title: "Gmail", urlTemplate: "https://mail.google.com/mail/u/0/#search/{query}", symbol: "envelope"),
        WebSearchEngine(id: "googleDrive", keywords: ["drive"], title: "구글 드라이브", urlTemplate: "https://drive.google.com/drive/search?q={query}", symbol: "externaldrive"),
        WebSearchEngine(id: "twitter", keywords: ["twitter"], title: "X (Twitter)", urlTemplate: "https://x.com/search?q={query}", symbol: "bubble.left"),
        WebSearchEngine(id: "amazon", keywords: ["amazon"], title: "Amazon", urlTemplate: "https://www.amazon.com/s?k={query}", symbol: "cart"),
        WebSearchEngine(id: "imdb", keywords: ["imdb"], title: "IMDb", urlTemplate: "https://www.imdb.com/find/?q={query}", symbol: "film"),
        WebSearchEngine(id: "ebay", keywords: ["ebay"], title: "eBay", urlTemplate: "https://www.ebay.com/sch/i.html?_nkw={query}", symbol: "bag"),
        WebSearchEngine(id: "bing", keywords: ["bing"], title: "Bing", urlTemplate: "https://www.bing.com/search?q={query}", symbol: "globe"),
        WebSearchEngine(id: "duckduckgo", keywords: ["duck"], title: "DuckDuckGo", urlTemplate: "https://duckduckgo.com/?q={query}", symbol: "globe"),
        WebSearchEngine(id: "yahoo", keywords: ["yahoo"], title: "Yahoo", urlTemplate: "https://search.yahoo.com/search?p={query}", symbol: "globe"),
        WebSearchEngine(id: "linkedin", keywords: ["linkedin"], title: "LinkedIn", urlTemplate: "https://www.linkedin.com/search/results/all/?keywords={query}", symbol: "person.2"),
        WebSearchEngine(id: "facebook", keywords: ["facebook"], title: "Facebook", urlTemplate: "https://www.facebook.com/search/top/?q={query}", symbol: "person.2"),
        WebSearchEngine(id: "wolfram", keywords: ["wolfram"], title: "Wolfram|Alpha", urlTemplate: "https://www.wolframalpha.com/input?i={query}", symbol: "function"),
        WebSearchEngine(id: "pinterest", keywords: ["pinterest"], title: "Pinterest", urlTemplate: "https://www.pinterest.com/search/pins/?q={query}", symbol: "pin"),
    ]

    /// 기본 Fallback 목록 (기본 엔진 표 순서)
    public static var defaultFallbackIDs: [String] {
        defaults.filter(\.isFallback).map(\.id)
    }

    /// 이 변경 전(기본 엔진 6개) 버전의 기본 목록. 저장된 엔진이 이것과 똑같으면 사용자가 손대지 않은 것이라 새 정의로 바꾼다.
    static let legacyDefaults: [WebSearchEngine] = [
        WebSearchEngine(id: "naver", keywords: ["n", "na", "ns"], title: "네이버", urlTemplate: "https://search.naver.com/search.naver?query={query}", symbol: "globe", isFallback: true),
        WebSearchEngine(id: "google", keywords: ["g"], title: "구글", urlTemplate: "https://www.google.com/search?q={query}", symbol: "globe", isFallback: true),
        WebSearchEngine(id: "daum", keywords: ["d", "ds"], title: "다음", urlTemplate: "https://search.daum.net/search?q={query}", symbol: "globe", isFallback: true),
        WebSearchEngine(id: "naverDict", keywords: ["nt"], title: "네이버 사전", urlTemplate: "https://dict.naver.com/search.dict?query={query}", symbol: "character.book.closed"),
        WebSearchEngine(id: "namu", keywords: ["namu"], title: "나무위키", urlTemplate: "https://namu.wiki/go/{query}", symbol: "books.vertical"),
        WebSearchEngine(id: "kakaoMap", keywords: ["dmap"], title: "카카오맵(다음 지도)", urlTemplate: "https://map.kakao.com/link/search/{query}", symbol: "map"),
    ]

    /// 저장된 엔진 목록에 이번 버전의 기본값을 합친다. 순수 함수.
    ///
    /// - `knownDefaultIDs`: 지난번에 합칠 때 이미 본 기본 엔진 id. nil 이면 이전 버전(`legacyDefaults`)을 본 것으로 친다.
    ///   이미 본 기본 엔진은 사용자가 지웠어도 되살리지 않는다.
    /// - 저장된 엔진이 이전 기본 정의와 똑같으면(손대지 않음) 새 기본 정의로 바꾼다 (예: 구글에 `google` 키워드가 붙는다).
    ///   새로 붙는 키워드를 다른 저장된 엔진이 이미 쓰고 있으면 그 키워드는 붙이지 않는다.
    /// - 이전 버전에서 올라온 경우(`knownDefaultIDs == nil`), 자리 표시자 없는 템플릿은 그때 규칙(검색어를 끝에 붙임)대로
    ///   끝에 `{query}` 를 붙인다 (이제 자리 표시자가 없으면 사이트 바로가기라 검색어가 사라지기 때문).
    /// - 처음 보는 기본 엔진은 끝에 덧붙인다. 그 키워드를 이미 다른 엔진이 쓰고 있으면 그 키워드는 빼고, 남는 키워드가 없으면 꺼 둔다.
    public static func merged(stored: [WebSearchEngine], knownDefaultIDs: Set<String>?) -> [WebSearchEngine] {
        let known = knownDefaultIDs ?? Set(legacyDefaults.map(\.id))
        let legacyByID = Dictionary(uniqueKeysWithValues: legacyDefaults.map { ($0.id, $0) })
        let currentByID = Dictionary(uniqueKeysWithValues: defaults.map { ($0.id, $0) })
        var result = stored.enumerated().map { index, engine -> WebSearchEngine in
            if legacyByID[engine.id] == engine, var current = currentByID[engine.id] {
                let usedByOthers = Set(stored.enumerated().filter { $0.offset != index }.flatMap(\.element.normalizedKeywords))
                current.keywords = current.normalizedKeywords.filter { !usedByOthers.contains($0) || engine.normalizedKeywords.contains($0) }
                return current
            }
            guard knownDefaultIDs == nil, !engine.hasPlaceholder else { return engine }
            var upgraded = engine
            upgraded.urlTemplate += "{query}"
            return upgraded
        }
        var storedIDs = Set(result.map(\.id))
        var usedKeywords = Set(result.flatMap(\.normalizedKeywords))
        for engine in defaults where !known.contains(engine.id) && !storedIDs.contains(engine.id) {
            var added = engine
            added.keywords = engine.normalizedKeywords.filter { !usedKeywords.contains($0) }
            if added.keywords.isEmpty { added.isEnabled = false }
            usedKeywords.formUnion(added.keywords)
            storedIDs.insert(added.id)
            result.append(added)
        }
        return result
    }
}
