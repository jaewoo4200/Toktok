import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 웹 검색 엔진 설정(기본값 합치기, 끄기, Fallback 순서)과 WebSearchProvider 의 사이트 바로가기.
/// 설정은 테스트 전용 UserDefaults 도메인만 쓴다.
@Suite("Web search features")
@MainActor
final class WebSearchFeatureTests {
    private let testDefaults: TestSupport.TestDefaults
    private let settings: SettingsStore

    init() {
        testDefaults = TestSupport.makeDefaults("web")
        settings = SettingsStore(defaults: testDefaults.defaults)
    }

    deinit {
        testDefaults.cleanup()
    }

    private func search(_ raw: String, _ provider: WebSearchProvider) async -> [SearchItem] {
        await provider.search(QueryParser.parse(raw, keywords: provider.keywords), limit: 20)
    }

    @Test func alfredDefaultKeywordsSearchTheirSites() async {
        let provider = WebSearchProvider(settings: settings)
        #expect(provider.keywords.isSuperset(of: ["google", "wiki", "youtube", "maps", "translate", "amazon", "imdb", "images", "lucky", "gmail",
                                                  "drive", "twitter", "ebay", "bing", "duck"]))
        let youtube = await search("youtube 고양이", provider)
        #expect(youtube.map(\.id) == ["web:youtube"])
        #expect(youtube.first?.payload[WebSearchPayload.url] == "https://www.youtube.com/results?search_query=%EA%B3%A0%EC%96%91%EC%9D%B4")
        #expect(await search("google swift", provider).first?.payload[WebSearchPayload.url] == "https://www.google.com/search?q=swift")
    }

    @Test func disabledEngineLosesKeywordAndFallback() async {
        let provider = WebSearchProvider(settings: settings)
        let index = settings.webSearchEngines.firstIndex { $0.id == "naver" }!
        settings.webSearchEngines[index].isEnabled = false
        #expect(!provider.keywords.contains("n"))
        #expect(await search("n 날씨", provider).isEmpty)
        let fallback = provider.fallbackItems(for: QueryParser.parse("날씨"))
        #expect(fallback.map(\.id) == ["web:google", "web:daum"])
    }

    @Test func fallbackOrderIsKeptSeparatelyFromTheEngineTable() {
        let provider = WebSearchProvider(settings: settings)
        #expect(provider.fallbackItems(for: QueryParser.parse("x")).map(\.id) == ["web:naver", "web:google", "web:daum"])
        settings.fallbackOrder = ["wikipedia", "google"]
        #expect(provider.fallbackItems(for: QueryParser.parse("x")).map(\.id) == ["web:wikipedia", "web:google"])
        // 저장했다가 다시 읽어도 같은 순서
        let reloaded = SettingsStore(defaults: testDefaults.defaults)
        #expect(reloaded.fallbackOrder == ["wikipedia", "google"])
        // 기본값 복원은 Fallback 순서도 처음으로
        settings.restoreDefaultWebSearchEngines()
        #expect(settings.fallbackOrder == nil)
        #expect(provider.fallbackItems(for: QueryParser.parse("x")).map(\.id) == ["web:naver", "web:google", "web:daum"])
    }

    @Test func customSearchWithoutPlaceholderIsASiteShortcut() async {
        let xkcd = WebSearchEngine(id: "custom-xkcd", keywords: ["xkcd"], title: "xkcd", urlTemplate: "https://xkcd.com/random/comic")
        settings.webSearchEngines.append(xkcd)
        let provider = WebSearchProvider(settings: settings)
        for raw in ["xkcd", "xkcd 아무 말"] {
            let items = await search(raw, provider)
            #expect(items.map(\.title) == ["xkcd 열기"], "\(raw)")
            #expect(items.first?.payload[WebSearchPayload.url] == "https://xkcd.com/random/comic")
        }
    }

    @Test func oldSettingsGainNewDefaultsOnce() throws {
        // 이전 버전이 저장한 기본 엔진 6개 (새 필드 없음)에서 나무위키를 지운 상태
        let legacy = Array(WebSearchEngine.defaults.prefix(6)).filter { $0.id != "namu" }.map { engine -> WebSearchEngine in
            var engine = engine
            if engine.id == "google" { engine.keywords = ["g"] }
            return engine
        }
        // 이전 버전 사용자는 '이미 본 기본 엔진' 기록이 없다 (이 스위트의 settings 가 쓴 도메인과 따로)
        let old = TestSupport.makeDefaults("web-legacy")
        defer { old.cleanup() }
        old.defaults.set(try JSONEncoder().encode(legacy), forKey: "web.engines")
        let upgraded = SettingsStore(defaults: old.defaults)
        let ids = upgraded.webSearchEngines.map(\.id)
        #expect(ids.contains("youtube"))
        #expect(!ids.contains("namu"))
        #expect(upgraded.webSearchEngines.first { $0.id == "google" }?.keywords == ["g", "google"])

        // 새 기본 엔진을 지운 뒤 다시 읽어도 되살아나지 않는다
        upgraded.webSearchEngines.removeAll { $0.id == "youtube" }
        let again = SettingsStore(defaults: old.defaults)
        #expect(!again.webSearchEngines.map(\.id).contains("youtube"))
    }

    @Test func imageIconIsReadOnceAndFallsBackToSymbol() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = directory.appending(path: "icon.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: png)
        var engine = WebSearchEngine(id: "custom-icon", keywords: ["ic"], title: "아이콘", urlTemplate: "https://x.test/{query}", symbol: "star", iconPath: png.path)
        #expect(WebSearchProvider.icon(for: engine) == .imageData(Data([0x89, 0x50, 0x4E, 0x47])))
        engine.iconPath = directory.appending(path: "missing.png").path
        #expect(WebSearchProvider.icon(for: engine) == .systemSymbol("star"))
    }

    @Test func openSearchLookupFollowsTheLinkWithoutNetwork() async throws {
        let html = #"<html><head><link rel="search" type="application/opensearchdescription+xml" href="/os.xml"></head></html>"#
        let xml = #"<OpenSearchDescription><ShortName>예시</ShortName><Url type="text/html" template="https://example.org/s?q={searchTerms}"/></OpenSearchDescription>"#
        var fetched: [String] = []
        let result = try await OpenSearchLookup.lookUp(site: "example.org") { url in
            fetched.append(url.absoluteString)
            return Data((url.path == "/os.xml" ? xml : html).utf8)
        }
        #expect(result == .init(title: "예시", template: "https://example.org/s?q={query}"))
        #expect(fetched == ["https://example.org", "https://example.org/os.xml"])
        await #expect(throws: OpenSearchLookup.Failure.self) {
            try await OpenSearchLookup.lookUp(site: "example.org") { _ in Data("<p>없음</p>".utf8) }
        }
        await #expect(throws: OpenSearchLookup.Failure.self) {
            try await OpenSearchLookup.lookUp(site: "not a site") { _ in Data() }
        }
    }

    /// 낱말 키워드를 **혼자** 친 경우만 고정한다. 인자가 붙은 경우(`google chrome`)에 원문 전체로 보통 검색을 함께 돌려
    /// 앱 결과를 살리는 것은 SearchCoordinator 몫이다 (병합 뒤 코디네이터에서 한 번에 고친다 — 여기서는 프로바이더 동작만 본다).
    @Test func bareWordKeywordLeavesTheAppNameToPlainSearch() async {
        let provider = WebSearchProvider(settings: settings)
        // "maps"·"google" 만 치면 지도·Chrome 앱 검색을 막지 않는다. 공백이나 검색어를 치면 나온다.
        #expect(await search("maps", provider).isEmpty)
        #expect(await search("google", provider).isEmpty)
        #expect(await search("maps ", provider).map(\.id) == ["web:googleMaps"])
        #expect(await search("maps 서울", provider).map(\.id) == ["web:googleMaps"])
        // 짧은 키워드는 그대로 공백 없이도 "열기"
        #expect(await search("n", provider).map(\.title) == ["네이버 열기"])
        #expect(await search("nt", provider).map(\.id) == ["web:naverDict"])
    }


    @Test func wordKeywordsAreLettersLongerThanThree() {
        for keyword in ["maps", "google", "drive", "namu", "translate"] {
            #expect(WebSearchProvider.isWordKeyword(keyword), "\(keyword)")
        }
        for keyword in ["n", "nt", "dmp", "yt2k", "c++x", ">"] {
            #expect(!WebSearchProvider.isWordKeyword(keyword), "\(keyword)")
        }
    }

    @Test func overlappingKeywordsAreReported() {
        let others: [(name: String, keywords: Set<String>)] = [("워크플로", ["google", "remind"]), ("터미널", [">"])]
        var engines = settings.webSearchEngines
        let conflicts = WebSearchKeywordOverlap.conflicts(engines: engines, others: others)
        #expect(conflicts == [.init(engineTitle: "구글", keyword: "google", owners: ["워크플로"])])
        #expect(WebSearchKeywordOverlap.summary(conflicts).contains("‘google’(구글) ↔ 워크플로"))
        // 끈 엔진은 겹쳐도 알리지 않는다
        engines[engines.firstIndex { $0.id == "google" }!].isEnabled = false
        #expect(WebSearchKeywordOverlap.conflicts(engines: engines, others: others).isEmpty)
    }

    @Test func restoreAsksWhenOnlyTheFallbackOrderChanged() {
        let defaults = WebSearchEngine.defaults
        #expect(!WebSearchRestore.loss(current: defaults, fallbackOrder: nil).needsConfirmation)
        #expect(!WebSearchRestore.loss(current: defaults, fallbackOrder: ["naver", "google", "daum"]).needsConfirmation)
        let reordered = WebSearchRestore.loss(current: defaults, fallbackOrder: ["google", "naver"])
        #expect(reordered.needsConfirmation)
        #expect(WebSearchRestore.confirmationDetail(for: reordered) == "Fallback 목록도 처음 순서로 돌아갑니다. 되돌릴 수 없습니다.")
        let both = WebSearchRestore.Loss(removed: 1, modified: 0, fallbackOrderChanged: true)
        #expect(WebSearchRestore.confirmationDetail(for: both) == "직접 추가한 키워드 1개가 지워집니다. Fallback 목록도 처음 순서로 돌아갑니다. 되돌릴 수 없습니다.")
    }

    @Test func openSearchRejectsNonWebTemplates() async {
        let html = #"<link rel="search" type="application/opensearchdescription+xml" href="/os.xml">"#
        let xml = #"<OpenSearchDescription><ShortName>x</ShortName><Url type="text/html" template="smb://attacker.example/{searchTerms}"/></OpenSearchDescription>"#
        await #expect(throws: OpenSearchLookup.Failure.self) {
            try await OpenSearchLookup.lookUp(site: "example.org") { url in Data((url.path == "/os.xml" ? xml : html).utf8) }
        }
        let fileLink = #"<link rel="search" type="application/opensearchdescription+xml" href="file:///etc/hosts">"#
        await #expect(throws: OpenSearchLookup.Failure.self) {
            try await OpenSearchLookup.lookUp(site: "example.org") { _ in Data(fileLink.utf8) }
        }
    }

    @Test func iconFilesThatCannotBeDrawnAreRefused() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let notImage = directory.appending(path: "note.png")
        try Data("not an image".utf8).write(to: notImage)
        #expect(WebSearchIconCache.problem(with: notImage) == "그림으로 읽을 수 없는 파일입니다")
        let big = directory.appending(path: "big.png")
        try Data(count: WebSearchIconCache.maxBytes + 1).write(to: big)
        #expect(WebSearchIconCache.problem(with: big)?.hasPrefix("1MB 이하") == true)
        #expect(WebSearchIconCache.problem(with: directory.appending(path: "missing.png")) == "파일을 읽을 수 없습니다")
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 4, height: 4).fill()
        image.unlockFocus()
        let png = directory.appending(path: "ok.png")
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: png)
        #expect(WebSearchIconCache.problem(with: png) == nil)
    }

}
