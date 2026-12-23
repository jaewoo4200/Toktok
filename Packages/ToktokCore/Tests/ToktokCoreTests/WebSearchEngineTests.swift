import Foundation
import Testing
@testable import ToktokCore

@Suite("WebSearchEngine")
struct WebSearchEngineTests {
    private let naver = WebSearchEngine(id: "naver", keywords: ["n", "na"], title: "네이버", urlTemplate: "https://search.naver.com/search.naver?query={query}", isFallback: true)

    @Test func substitutesAndEncodesQuery() {
        #expect(naver.url(for: "날씨")?.absoluteString == "https://search.naver.com/search.naver?query=%EB%82%A0%EC%94%A8")
        #expect(naver.url(for: "swift testing")?.absoluteString == "https://search.naver.com/search.naver?query=swift%20testing")
        #expect(naver.url(for: "a&b=c/d?e")?.absoluteString == "https://search.naver.com/search.naver?query=a%26b%3Dc%2Fd%3Fe")
        #expect(naver.url(for: "safe-._~")?.absoluteString == "https://search.naver.com/search.naver?query=safe-._~")
    }

    @Test func emptyQueryOpensHome() {
        #expect(naver.url(for: "")?.absoluteString == "https://search.naver.com/")
        #expect(naver.url(for: "   ")?.absoluteString == "https://search.naver.com/")
        #expect(naver.homeURL?.absoluteString == "https://search.naver.com/")
        #expect(naver.host == "search.naver.com")
    }

    @Test func supportsPercentSAndRepeatedPlaceholders() {
        #expect(WebSearchEngine.substitute(template: "https://x.test/?q=%s", query: "a b") == "https://x.test/?q=a%20b")
        #expect(WebSearchEngine.substitute(template: "https://x.test/{query}/{query}", query: "a") == "https://x.test/a/a")
    }

    @Test func templateWithoutPlaceholderIsASiteShortcut() {
        let xkcd = WebSearchEngine(id: "xkcd", keywords: ["xkcd"], title: "xkcd", urlTemplate: "https://xkcd.com/random/comic")
        #expect(!xkcd.hasPlaceholder)
        #expect(WebSearchEngine.substitute(template: "https://x.test/go/", query: "한글") == "https://x.test/go/")
        // 검색어가 있든 없든 경로까지 그대로 연다
        #expect(xkcd.url(for: "")?.absoluteString == "https://xkcd.com/random/comic")
        #expect(xkcd.url(for: "아무 말")?.absoluteString == "https://xkcd.com/random/comic")
        #expect(xkcd.homeURL?.absoluteString == "https://xkcd.com/random/comic")
        #expect(naver.hasPlaceholder)
    }

    @Test func spaceReplacementAndRelaxedEncoding() {
        var engine = WebSearchEngine(id: "x", keywords: ["x"], title: "x", urlTemplate: "https://x.test/search?q={query}", spaceReplacement: "+")
        #expect(engine.url(for: "swift testing")?.absoluteString == "https://x.test/search?q=swift+testing")
        // 검색어 안의 + 는 여전히 인코딩된다 (공백 자리만 + 로)
        #expect(engine.url(for: "c++ a")?.absoluteString == "https://x.test/search?q=c%2B%2B+a")
        engine.spaceReplacement = "-"
        #expect(engine.url(for: "a b c")?.absoluteString == "https://x.test/search?q=a-b-c")

        let github = WebSearchEngine(id: "gh", keywords: ["gh"], title: "GitHub", urlTemplate: "https://github.com/{query}", encodesQuery: false)
        #expect(github.url(for: "apple/swift")?.absoluteString == "https://github.com/apple/swift")
        #expect(github.url(for: "a b")?.absoluteString == "https://github.com/a%20b")
        #expect(github.url(for: "100%")?.absoluteString == "https://github.com/100%25")
        // 기본(UTF-8 인코딩)은 / 도 인코딩한다
        #expect(WebSearchEngine.substitute(template: "https://github.com/{query}", query: "apple/swift") == "https://github.com/apple%2Fswift")
    }

    @Test func oldJSONWithoutNewFieldsDecodesWithDefaults() throws {
        let json = #"[{"id":"x","keywords":["k"],"title":"예","urlTemplate":"https://example.test/?q={query}","symbol":"globe","isFallback":true}]"#
        let engines = try JSONDecoder().decode([WebSearchEngine].self, from: Data(json.utf8))
        #expect(engines.count == 1)
        #expect(engines[0].isEnabled)
        #expect(engines[0].encodesQuery)
        #expect(engines[0].spaceReplacement == nil)
        #expect(engines[0].iconPath == nil)
        #expect(engines[0].isFallback)
    }

    @Test func normalizedKeywords() {
        let engine = WebSearchEngine(id: "x", keywords: [" N ", "na", "", "na", "two words", "G"], title: "x", urlTemplate: "https://x.test/{query}")
        #expect(engine.normalizedKeywords == ["n", "na", "g"])
    }

    @Test func defaultsCoverUserKeywordsWithoutCollisions() {
        var seen: [String: String] = [:]
        for engine in WebSearchEngine.defaults {
            #expect(engine.url(for: "테스트") != nil)
            for keyword in engine.normalizedKeywords {
                #expect(seen[keyword] == nil, "keyword \(keyword) is used by both \(seen[keyword] ?? "") and \(engine.id)")
                seen[keyword] = engine.id
            }
        }
        let alfredKeywords = ["google", "wiki", "youtube", "maps", "translate", "amazon", "imdb", "images", "lucky", "gmail", "drive",
                              "twitter", "ebay", "bing", "duck"]
        for keyword in ["n", "na", "ns", "d", "ds", "g", "nt", "namu", "dmap"] + alfredKeywords {
            #expect(seen[keyword] != nil, "missing keyword \(keyword)")
        }
        #expect(WebSearchEngine.defaults.filter(\.isFallback).map(\.id) == ["naver", "google", "daum"])
        #expect(WebSearchEngine.defaultFallbackIDs == ["naver", "google", "daum"])
        let allEnabled = WebSearchEngine.defaults.allSatisfy(\.isEnabled)
        #expect(allEnabled)
        #expect(Set(WebSearchEngine.defaults.map(\.id)).count == WebSearchEngine.defaults.count)
    }

    @Test func mergingAddsNewDefaultsToOldSettings() {
        // 이전 버전 기본값을 그대로 쓰던 사람: 구글에 google 키워드가 붙고 새 엔진이 뒤에 붙는다
        let merged = WebSearchEngine.merged(stored: WebSearchEngine.legacyDefaults, knownDefaultIDs: nil)
        #expect(merged == WebSearchEngine.defaults)
    }

    @Test func mergingKeepsUserEditsAndDeletions() {
        var stored = WebSearchEngine.legacyDefaults.filter { $0.id != "namu" }
        stored[1].keywords = ["gg"] // 구글 키워드를 고침
        let custom = WebSearchEngine(id: "custom-1", keywords: ["wiki"], title: "내 위키", urlTemplate: "https://wiki.test/{query}")
        stored.append(custom)
        let merged = WebSearchEngine.merged(stored: stored, knownDefaultIDs: nil)
        // 지운 나무위키는 되살리지 않고, 고친 구글은 그대로
        #expect(!merged.contains { $0.id == "namu" })
        #expect(merged.first { $0.id == "google" }?.keywords == ["gg"])
        #expect(merged.contains(custom))
        // 위키백과는 이미 쓰이는 wiki 키워드를 빼고 붙는데 남는 키워드가 없어 꺼진다
        let wikipedia = merged.first { $0.id == "wikipedia" }
        #expect(wikipedia?.keywords == [])
        #expect(wikipedia?.isEnabled == false)
        #expect(merged.first { $0.id == "youtube" }?.isEnabled == true)
    }

    @Test func mergingDoesNotResurrectKnownDefaults() {
        let stored = WebSearchEngine.defaults.filter { $0.id != "youtube" }
        let merged = WebSearchEngine.merged(stored: stored, knownDefaultIDs: Set(WebSearchEngine.defaults.map(\.id)))
        #expect(merged == stored)
    }

    @Test func disabledEngineStillBuildsURL() {
        var engine = naver
        engine.isEnabled = false
        #expect(engine.url(for: "a")?.absoluteString == "https://search.naver.com/search.naver?query=a")
    }

    @Test func roundTripsThroughJSON() throws {
        let data = try JSONEncoder().encode(WebSearchEngine.defaults)
        let decoded = try JSONDecoder().decode([WebSearchEngine].self, from: data)
        #expect(decoded == WebSearchEngine.defaults)
    }

    @Test func invalidTemplateGivesNilURL() {
        let bad = WebSearchEngine(id: "bad", keywords: ["b"], title: "bad", urlTemplate: "not a url {query}")
        #expect(bad.url(for: "x") == nil)
        #expect(bad.homeURL == nil)
    }

    @Test func upgradeKeepsAppendStyleCustomSearchesWorking() {
        let appendStyle = WebSearchEngine(id: "custom-old", keywords: ["ex"], title: "예전 검색", urlTemplate: "https://example.com/search?q=")
        let fromOldVersion = WebSearchEngine.merged(stored: WebSearchEngine.legacyDefaults + [appendStyle], knownDefaultIDs: nil)
        #expect(fromOldVersion.first { $0.id == "custom-old" }?.urlTemplate == "https://example.com/search?q={query}")
        // 이미 이번 버전 설정이면(사이트 바로가기로 만든 것) 손대지 않는다
        let shortcut = WebSearchEngine(id: "custom-x", keywords: ["xk"], title: "xkcd", urlTemplate: "https://xkcd.com/random/comic")
        let current = WebSearchEngine.merged(stored: WebSearchEngine.defaults + [shortcut], knownDefaultIDs: Set(WebSearchEngine.defaults.map(\.id)))
        #expect(current.last == shortcut)
    }

    @Test func upgradedGoogleDoesNotStealAUserKeyword() {
        let mine = WebSearchEngine(id: "custom-g", keywords: ["google"], title: "내 구글", urlTemplate: "https://www.google.co.kr/search?q={query}")
        let merged = WebSearchEngine.merged(stored: WebSearchEngine.legacyDefaults + [mine], knownDefaultIDs: nil)
        #expect(merged.first { $0.id == "google" }?.keywords == ["g"])
        #expect(merged.first { $0.id == "custom-g" }?.keywords == ["google"])
    }

}
