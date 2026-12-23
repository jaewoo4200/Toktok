import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 낱말 키워드(google, youtube …)가 앱·파일 이름 검색을 삼키지 않는지 확인한다: 실제 WebSearchProvider 와 SearchCoordinator 를 함께 돌린다.
/// 설정은 테스트 전용 UserDefaults 도메인, 학습 장부는 임시 폴더만 쓴다.
@Suite("낱말 키워드와 보통 검색")
@MainActor
final class WordKeywordSearchTests {
    private let testDefaults: TestSupport.TestDefaults
    private let settings: SettingsStore
    private let directory: URL
    private let chrome = SearchItem(
        id: "app:/Applications/Google Chrome.app", title: "Google Chrome", kind: .application,
        path: "/Applications/Google Chrome.app", kindPriority: 100
    )
    private let youtubeMusic = SearchItem(
        id: "app:/Applications/YouTube Music.app", title: "YouTube Music", kind: .application,
        path: "/Applications/YouTube Music.app", kindPriority: 100
    )

    init() throws {
        testDefaults = TestSupport.makeDefaults("wordkeyword")
        settings = SettingsStore(defaults: testDefaults.defaults)
        directory = try TestSupport.makeTemporaryDirectory()
    }

    deinit {
        testDefaults.cleanup()
        try? FileManager.default.removeItem(at: directory)
    }

    /// 앱 프로바이더 흉내: 검색어의 모든 낱말이 이름에 든 앱만 돌려준다
    private func makeCoordinator() -> (SearchCoordinator, FakeProvider) {
        let apps = [chrome, youtubeMusic]
        let plain = FakeProvider(id: "apps") { query in
            let words = query.text.lowercased().split(separator: " ")
            return apps.filter { app in words.allSatisfy { app.title.lowercased().contains($0) } }
        }
        let coordinator = SearchCoordinator(
            providers: [plain, WebSearchProvider(settings: settings)],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )
        return (coordinator, plain)
    }

    private func ids(_ coordinator: SearchCoordinator, _ raw: String) async -> [String] {
        coordinator.search(raw)
        await TestSupport.waitUntil("검색 완료: \(raw)") { coordinator.pendingProviders == 0 && coordinator.query.raw == raw }
        return coordinator.results.map(\.id)
    }

    @Test func wordWebKeywordKeepsTheAppAboveTheWebRow() async {
        let (coordinator, _) = makeCoordinator()
        #expect(await ids(coordinator, "google chrome") == [chrome.id, "web:google"])
        #expect(await ids(coordinator, "google ch") == [chrome.id, "web:google"])
        #expect(await ids(coordinator, "youtube music") == [youtubeMusic.id, "web:youtube"])
        // 키워드 뒤 공백만 쳐도 앱이 남는다
        #expect(await ids(coordinator, "google ") == [chrome.id, "web:google"])
    }

    @Test func wordWebKeywordWithoutANameMatchShowsOnlyTheWebRow() async {
        let (coordinator, _) = makeCoordinator()
        #expect(await ids(coordinator, "google 날씨") == ["web:google"])
        #expect(await ids(coordinator, "youtube 고양이") == ["web:youtube"])
    }

    @Test func bareWordKeywordLeavesTheAppAlone() async {
        // 공백 없이 낱말만 치면 웹 줄을 내지 않는다 (WebSearchProvider): 앱만
        let (coordinator, _) = makeCoordinator()
        #expect(await ids(coordinator, "google") == [chrome.id])
    }

    @Test func shortKeywordStaysExclusive() async {
        // 짧은 키워드(g)는 전처럼 키워드 결과만: 보통 프로바이더는 "g chrome" 을 받지 않는다
        let (coordinator, plain) = makeCoordinator()
        #expect(await ids(coordinator, "g chrome") == ["web:google"])
        #expect(!plain.received.contains { $0.text == "g chrome" })
    }

    @Test func wordKeywordRule() {
        let web = WebSearchProvider(settings: settings)
        #expect(web.sharesQueryWithPlainSearch(keyword: "google"))
        #expect(web.sharesQueryWithPlainSearch(keyword: "maps"))
        #expect(!web.sharesQueryWithPlainSearch(keyword: "g"))
        #expect(!web.sharesQueryWithPlainSearch(keyword: "nt"))
        #expect(WordKeyword.matches("hide") && WordKeyword.matches("forcequit") && WordKeyword.matches("define"))
        #expect(!WordKeyword.matches("vol") && !WordKeyword.matches("1p") && !WordKeyword.matches(">") && !WordKeyword.matches("caf"))
    }
}
