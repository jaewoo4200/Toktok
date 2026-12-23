import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 결과가 없을 때 대신 보이는 항목을 내는 가짜 (웹 검색 흉내). 키워드 `fb` 의 키워드 검색은 늘 빈 결과다.
/// `fallbackItems(for:)` 가 불린 질의를 적어 둔다 (언제 불리는지 확인용).
@MainActor
private final class FakeFallbackProvider: KeywordSearchProvider, FallbackSearchProvider {
    let id = "fakeFallback"
    let keywords: Set<String> = ["fb"]
    var items: [SearchItem]
    /// `fallbackItems(for:)` 가 받은 질의 (호출 순서대로)
    private(set) var fallbackQueries: [ParsedQuery] = []
    /// 키워드 검색으로 받은 질의
    private(set) var received: [ParsedQuery] = []

    init(items: [SearchItem]) {
        self.items = items
    }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        received.append(query)
        return []
    }

    func fallbackItems(for query: ParsedQuery) -> [SearchItem] {
        fallbackQueries.append(query)
        return items
    }
}

/// SearchCoordinator 의 Fallback(웹 검색) 발행 (SPEC F-09 "결과가 없을 때만 표시").
/// 보통 프로바이더는 `fast`(바로 응답)·`slow`(테스트가 `release` 할 때 응답) 가짜, Fallback 은 `FakeFallbackProvider`.
/// 결과는 고정 시간이 아니라 `pendingProviders` 등 상태가 바뀔 때까지 기다려 본다.
@Suite("SearchCoordinator Fallback")
@MainActor
final class SearchFallbackTests {
    private let directory: URL
    private let settingsDefaults: TestSupport.TestDefaults
    private let settings: SettingsStore
    private let fast = FakeProvider(id: "fast") { _ in [] }
    private let slow = FakeProvider(id: "slow")
    private let fallback = FakeFallbackProvider(items: [
        SearchItem(id: "fallback:a", title: "웹에서 찾기 A", kind: .webSearch),
        SearchItem(id: "fallback:b", title: "웹에서 찾기 B", kind: .webSearch),
        SearchItem(id: "fallback:c", title: "웹에서 찾기 C", kind: .webSearch),
    ])
    private var fallbackIDs: [String] { fallback.items.map(\.id) }

    /// 넉넉한 대기 한도 (가짜 프로바이더는 보통 몇 ms 안에 끝난다)
    private static let timeout: Duration = .seconds(10)

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        let suite = TestSupport.makeDefaults("fallback")
        settingsDefaults = suite
        settings = SettingsStore(defaults: suite.defaults)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        settingsDefaults.cleanup()
    }

    private func makeCoordinator(_ providers: [SearchProvider]) -> SearchCoordinator {
        SearchCoordinator(providers: providers, usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
    }

    /// 검색을 시작하고 모든 프로바이더가 끝나 발행될 때까지 기다린다 (`search` 는 돌릴 프로바이더 수를 곧바로 `pendingProviders` 에 둔다)
    private func searchAndFinish(_ coordinator: SearchCoordinator, _ raw: String) async {
        coordinator.search(raw)
        await TestSupport.waitUntil(timeout: Self.timeout, "\(raw) 검색 완료") {
            coordinator.pendingProviders == 0 && coordinator.resultsAreCurrent
        }
    }

    // MARK: - 보일 때

    @Test func allProvidersEmptyInDefaultModeShowsFallback() async {
        let coordinator = makeCoordinator([fast, fallback])
        await searchAndFinish(coordinator, "zzqx")
        #expect(coordinator.results.map(\.id) == fallbackIDs, "Fallback 은 돌려준 순서 그대로")
        #expect(coordinator.isShowingFallback)
        #expect(fallback.fallbackQueries.map(\.text) == ["zzqx"])
        #expect(fallback.fallbackQueries.first?.mode == .default)
        #expect(fallback.received.isEmpty, "기본 모드에서 키워드 전용 프로바이더는 검색하지 않는다")
    }

    @Test func fallbackIsCappedAtMaxRankedResults() async {
        settings.maxRankedResults = 2
        let coordinator = makeCoordinator([fast, fallback])
        await searchAndFinish(coordinator, "zzqx")
        #expect(coordinator.results.map(\.id) == Array(fallbackIDs.prefix(2)))
        #expect(coordinator.isShowingFallback)
    }

    @Test func emptyFallbackListIsNotShowingFallback() async {
        fallback.items = []
        let coordinator = makeCoordinator([fast, fallback])
        await searchAndFinish(coordinator, "zzqx")
        #expect(coordinator.results.isEmpty)
        #expect(!coordinator.isShowingFallback, "보일 Fallback 이 없으면 Fallback 상태가 아니다")
    }

    // MARK: - 보이지 않을 때

    @Test func anyResultSuppressesFallback() async {
        let file = TestSupport.fileItem("abc.txt")
        fast.respond = { _ in [file] }
        let coordinator = makeCoordinator([fast, fallback])
        await searchAndFinish(coordinator, "abc")
        #expect(coordinator.results.map(\.id) == [file.id])
        #expect(!coordinator.isShowingFallback)
        #expect(fallback.fallbackQueries.isEmpty, "결과가 있으면 Fallback 을 만들지도 않는다")
    }

    @Test func pendingProvidersDelayFallbackUntilAllFinish() async {
        let coordinator = makeCoordinator([fast, slow, fallback])
        coordinator.search("zzqx")
        // fast 의 빈 결과가 반영되고 slow 만 남은 상태 (양성 신호: 남은 프로바이더 1)
        await TestSupport.waitUntil(timeout: Self.timeout, "fast 결과 반영") {
            slow.waitingCount == 1 && coordinator.pendingProviders == 1
        }
        #expect(!coordinator.isShowingFallback, "아직 끝나지 않은 프로바이더가 있으면 Fallback 을 보이지 않는다")
        #expect(fallback.fallbackQueries.isEmpty)
        #expect(!coordinator.results.contains { $0.id.hasPrefix("fallback:") })

        slow.release([])
        await TestSupport.waitUntil(timeout: Self.timeout, "모든 프로바이더 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.isShowingFallback)
        #expect(coordinator.results.map(\.id) == fallbackIDs)
        #expect(fallback.fallbackQueries.count == 1, "모두 끝난 뒤 한 번만 만든다")
    }

    @Test func pendingProviderThatReturnsResultsNeverShowsFallback() async {
        let coordinator = makeCoordinator([fast, slow, fallback])
        coordinator.search("abc")
        await TestSupport.waitUntil(timeout: Self.timeout, "fast 결과 반영") {
            slow.waitingCount == 1 && coordinator.pendingProviders == 1
        }
        let file = TestSupport.fileItem("abc.txt")
        slow.release([file])
        await TestSupport.waitUntil(timeout: Self.timeout, "모든 프로바이더 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.id) == [file.id])
        #expect(!coordinator.isShowingFallback)
        #expect(fallback.fallbackQueries.isEmpty)
    }

    @Test func keywordModeNeverShowsFallback() async {
        let coordinator = makeCoordinator([fast, fallback])
        await searchAndFinish(coordinator, "fb zzqx")
        #expect(fallback.received.map(\.text) == ["zzqx"], "키워드 프로바이더는 돌았다 (빈 결과)")
        #expect(coordinator.query.keyword == "fb")
        #expect(coordinator.results.isEmpty)
        #expect(!coordinator.isShowingFallback)
        #expect(fallback.fallbackQueries.isEmpty)
    }

    @Test func fileModeNeverShowsFallback() async {
        let coordinator = makeCoordinator([fast, fallback])
        await searchAndFinish(coordinator, " zzqx")
        #expect(fast.received.last?.mode == .files, "앞 공백은 파일 모드")
        #expect(coordinator.results.isEmpty)
        #expect(!coordinator.isShowingFallback)
        #expect(fallback.fallbackQueries.isEmpty)
    }

    // MARK: - 다음 질의

    @Test func nextQueryWithResultsClearsFallback() async {
        let coordinator = makeCoordinator([fast, fallback])
        await searchAndFinish(coordinator, "zzqx")
        #expect(coordinator.isShowingFallback)

        let file = TestSupport.fileItem("abc.txt")
        fast.respond = { _ in [file] }
        await searchAndFinish(coordinator, "abc")
        #expect(coordinator.results.map(\.id) == [file.id])
        #expect(!coordinator.isShowingFallback)
    }

    @Test func emptiedFieldClearsFallbackImmediately() async {
        let coordinator = makeCoordinator([fast, fallback])
        await searchAndFinish(coordinator, "zzqx")
        #expect(coordinator.isShowingFallback)

        coordinator.search("")
        #expect(!coordinator.isShowingFallback, "빈 검색창은 그 자리에서 정리한다")
        #expect(coordinator.results.isEmpty)
    }

    @Test func nextQueryStillPendingDropsFallbackAfterStaleGrace() async {
        let coordinator = makeCoordinator([fast, slow, fallback])
        coordinator.search("zzqx")
        await TestSupport.waitUntil(timeout: Self.timeout, "fast 결과 반영") { coordinator.pendingProviders == 1 }
        slow.release([])
        await TestSupport.waitUntil(timeout: Self.timeout, "첫 질의 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.isShowingFallback)

        // 다음 질의: fast 는 빈 결과, slow 는 아직. 첫 결과가 늦으면 이전 질의의 Fallback 목록을 비운다 (resultsAreCurrent 가 참으로 바뀌는 것이 신호)
        coordinator.search("zzqy")
        await TestSupport.waitUntil(timeout: Self.timeout, "이전 목록 정리") {
            coordinator.pendingProviders == 1 && coordinator.resultsAreCurrent
        }
        #expect(!coordinator.isShowingFallback)
        #expect(coordinator.results.isEmpty)

        // 끝나면 새 질의의 Fallback 이 다시 보인다
        slow.release([])
        await TestSupport.waitUntil(timeout: Self.timeout, "다음 질의 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.isShowingFallback)
        #expect(fallback.fallbackQueries.map(\.text) == ["zzqx", "zzqy"])
    }

    // MARK: - ⌃↩ 와 실제 웹 검색 프로바이더

    @Test func controlReturnFallbackItemsAreMadeEvenWithResults() async {
        let file = TestSupport.fileItem("abc.txt")
        fast.respond = { _ in [file] }
        let coordinator = makeCoordinator([fast, fallback])
        await searchAndFinish(coordinator, "abc")
        #expect(coordinator.fallbackItems(forText: "abc").map(\.id) == fallbackIDs, "⌃↩ 용: 결과가 있어도 만든다")
        #expect(fallback.fallbackQueries.last?.text == "abc")
        #expect(makeCoordinator([fast]).fallbackItems(forText: "abc").isEmpty, "Fallback 프로바이더가 없으면 빈 배열")
    }

    @Test func webSearchFallbackFollowsConfiguredOrder() async {
        settings.fallbackOrder = ["google", "naver"]
        let coordinator = makeCoordinator([fast, WebSearchProvider(settings: settings)])
        await searchAndFinish(coordinator, "zzqx")
        #expect(coordinator.isShowingFallback)
        #expect(coordinator.results.map(\.id) == ["web:google", "web:naver"])
    }

    @Test func webSearchFallbackItemsOnlyForNonEmptyDefaultQueries() {
        let provider = WebSearchProvider(settings: settings)
        #expect(!provider.fallbackItems(for: ParsedQuery(raw: "날씨", mode: .default, text: "날씨")).isEmpty)
        #expect(provider.fallbackItems(for: ParsedQuery(raw: "", mode: .default, text: "")).isEmpty, "빈 질의")
        #expect(provider.fallbackItems(for: ParsedQuery(raw: " 날씨", mode: .files, text: "날씨")).isEmpty, "파일 모드")
        #expect(provider.fallbackItems(for: ParsedQuery(raw: "n 날씨", mode: .keyword("n"), text: "날씨")).isEmpty, "키워드 모드")
    }
}
