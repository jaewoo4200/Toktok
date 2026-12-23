import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// SearchCoordinator 의 발행 규칙. 프로바이더 A 는 곧바로, B 는 테스트가 `release` 할 때 응답한다 (앱 색인 → Spotlight 순서를 흉내 낸다).
@Suite("SearchCoordinator")
@MainActor
final class SearchCoordinatorTests {
    private let directory: URL
    private let fast = FakeProvider(id: "fast") { _ in [] }
    private let slow = FakeProvider(id: "slow")
    /// 설정의 테스트 전용 UserDefaults 도메인 (값을 바꾸는 테스트가 있어 끝나면 값과 plist 파일을 지운다)
    private let settingsDefaults: TestSupport.TestDefaults
    private let settings: SettingsStore
    private let coordinator: SearchCoordinator

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        let suite = TestSupport.makeDefaults("coordinator")
        settingsDefaults = suite
        settings = SettingsStore(defaults: suite.defaults)
        coordinator = SearchCoordinator(
            providers: [fast, slow],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        settingsDefaults.cleanup()
    }

    private var resultIDs: [String] { coordinator.results.map(\.id) }

    /// 검색을 시작하고 fast 의 결과가 반영될 때까지(slow 만 남을 때까지) 기다린다
    private func searchAndWaitForFast(_ text: String, fast items: [SearchItem]) async {
        fast.respond = { _ in items }
        let waitingBefore = slow.waitingCount
        coordinator.search(text)
        await TestSupport.waitUntil("fast 결과 반영") {
            slow.waitingCount == waitingBefore + 1 && coordinator.pendingProviders == 1
        }
    }

    private func releaseSlowAndFinish(_ items: [SearchItem]) async {
        slow.release(items)
        await TestSupport.waitUntil("모든 프로바이더 완료") { coordinator.pendingProviders == 0 }
    }

    /// 이전 결과를 깔아 둔다
    private func seed(_ items: [SearchItem]) async {
        await searchAndWaitForFast("abc", fast: items)
        await releaseSlowAndFinish([])
        #expect(resultIDs.count == items.count)
    }

    /// 지금부터 `staleGrace` 가 지났다는 양성 신호. 지금 만든 대조 코디네이터의 같은 유예 정리가 돌 때까지 기다린다
    /// (그보다 먼저 건 유예 정리는 그 전에 끝났다). 대조 검색은 마지막에 풀어 끝낸다.
    private func waitForStaleGraceFromNow() async {
        let pending = FakeProvider(id: "pacer")
        let pacer = SearchCoordinator(providers: [pending], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        pacer.search("pacer")
        await TestSupport.waitUntil(timeout: .seconds(10), "대조 코디네이터의 유예 정리") { pacer.resultsAreCurrent }
        pending.release([])
        await TestSupport.waitUntil(timeout: .seconds(10), "대조 검색 끝") { pacer.pendingProviders == 0 }
    }

    // MARK: -

    @Test func emptyQueryClearsWithoutCallingProviders() async {
        await seed([TestSupport.fileItem("abc1")])
        coordinator.search("   ")
        #expect(coordinator.results.isEmpty)
        #expect(coordinator.pendingProviders == 0)
        #expect(coordinator.query.isEmpty)
        #expect(fast.received.count == 1)
    }

    @Test func emptyIntermediateResultIsNotPublished() async {
        let old = TestSupport.fileItem("abc1")
        await seed([old])

        // fast 가 먼저 0개를 돌려줘도 목록을 비우지 않는다 (패널이 접혔다 펴지지 않게)
        await searchAndWaitForFast("abcd", fast: [])
        #expect(resultIDs == [old.id])
        #expect(coordinator.query.text == "abcd")

        let new = TestSupport.fileItem("abcd")
        await releaseSlowAndFinish([new])
        #expect(resultIDs == [new.id])
    }

    @Test func emptyFinalResultIsPublished() async {
        await seed([TestSupport.fileItem("abc1")])
        await searchAndWaitForFast("zzzz", fast: [])
        await releaseSlowAndFinish([])
        #expect(coordinator.results.isEmpty)
    }

    @Test func newQueryReplacesPreviousListWithItsFirstResultEvenIfSmaller() async {
        let old = ["abc1", "abc2", "abc3"].map { TestSupport.fileItem($0) }
        await seed(old)
        #expect(coordinator.lastSettledResultCount == 3)

        // 이전 질의의 목록이 새 질의의 결과인 것처럼 남지 않는다: 첫 결과(1개)가 오면 바로 바꾼다. 높이는 lastSettledResultCount 로 유지한다.
        let appOnly = TestSupport.fileItem("abcd", priority: 100)
        await searchAndWaitForFast("abcd", fast: [appOnly])
        #expect(resultIDs == [appOnly.id])
        #expect(coordinator.resultsAreCurrent)
        #expect(coordinator.lastSettledResultCount == 3, "검색이 끝나기 전에는 직전 검색의 줄 수를 기억한다")

        let files = [TestSupport.fileItem("abcd1"), TestSupport.fileItem("abcd2")]
        await releaseSlowAndFinish(files)
        #expect(Set(resultIDs) == Set(([appOnly] + files).map(\.id)))
        #expect(resultIDs.first == appOnly.id)
        #expect(coordinator.lastSettledResultCount == 3)
    }

    @Test func previousListIsStaleUntilFirstResultAndClearedAfterGrace() async {
        let old = TestSupport.fileItem("abc1")
        await seed([old])

        // fast 가 0개를 돌려주고 slow 만 남았다: 이전 목록은 잠시 보이지만 "현재 결과" 가 아니다
        await searchAndWaitForFast("abcd", fast: [])
        #expect(resultIDs == [old.id])
        #expect(!coordinator.resultsAreCurrent)

        // 유예가 지나면 이전 목록을 비운다 (그 뒤로는 현재 질의의 빈 결과). 정리되면 resultsAreCurrent 가 참이 된다.
        await TestSupport.waitUntil(timeout: .seconds(10), "유예 뒤 이전 목록 정리") { coordinator.resultsAreCurrent }
        #expect(coordinator.results.isEmpty)
        #expect(coordinator.resultsAreCurrent)
        #expect(coordinator.pendingProviders == 1)

        let new = TestSupport.fileItem("abcd")
        await releaseSlowAndFinish([new])
        #expect(resultIDs == [new.id])
    }

    @Test func staleClearIsCancelledWhenResultsArriveInTime() async {
        await seed([TestSupport.fileItem("abc1")])
        let fresh = TestSupport.fileItem("abcd")
        await searchAndWaitForFast("abcd", fast: [fresh])
        await waitForStaleGraceFromNow()
        #expect(resultIDs == [fresh.id], "제때 온 결과를 유예 뒤에 비우지 않는다")
    }

    @Test func smallerFinalResultIsPublishedOnceAllProvidersFinish() async {
        await seed(["abc1", "abc2", "abc3"].map { TestSupport.fileItem($0) })

        let only = TestSupport.fileItem("abcd")
        await searchAndWaitForFast("abcd", fast: [only])
        await releaseSlowAndFinish([])
        #expect(resultIDs == [only.id])
    }

    @Test func growingResultIsPublishedBeforeSlowProviderFinishes() async {
        await seed([TestSupport.fileItem("abc1")])

        let apps = [TestSupport.fileItem("abcd1", priority: 100), TestSupport.fileItem("abcd2", priority: 90)]
        await searchAndWaitForFast("abcd", fast: apps)
        #expect(resultIDs == apps.map(\.id))
        #expect(coordinator.pendingProviders == 1)

        await releaseSlowAndFinish([TestSupport.fileItem("abcd3")])
        #expect(resultIDs.count == 3)
    }

    @Test func staleSearchResultsAreDropped() async {
        await searchAndWaitForFast("abc", fast: [TestSupport.fileItem("abc1")])
        // 첫 검색의 slow 가 끝나기 전에 입력이 바뀐다
        let current = TestSupport.fileItem("abcd1")
        await searchAndWaitForFast("abcd", fast: [current])
        #expect(slow.waitingCount == 2)

        let stale = TestSupport.fileItem("abcd-stale")
        slow.release([stale])
        let fresh = TestSupport.fileItem("abcd2")
        await releaseSlowAndFinish([fresh])

        #expect(Set(resultIDs) == [current.id, fresh.id])
        #expect(coordinator.query.text == "abcd")
    }

    @Test func firstProviderWinsForDuplicateIDs() async {
        let fromFast = TestSupport.fileItem("abc1")
        var fromSlow = fromFast
        fromSlow.title = "abc1 from slow"
        await searchAndWaitForFast("abc", fast: [fromFast])
        await releaseSlowAndFinish([fromSlow])

        #expect(coordinator.results.map(\.item.title) == ["abc1"])
    }

    @Test func providersBelowMinimumQueryLengthAreSkipped() async {
        slow.minimumLength = 2
        fast.respond = { _ in [TestSupport.fileItem("a1")] }
        coordinator.search("a")
        #expect(coordinator.pendingProviders == 1)
        await TestSupport.waitUntil("fast 완료") { coordinator.pendingProviders == 0 }
        #expect(resultIDs == [TestSupport.fileItem("a1").id])
        #expect(slow.received.isEmpty)
        #expect(fast.received.map(\.text) == ["a"])
    }

    @Test func noEligibleProviderClearsPreviousResults() async {
        await seed([TestSupport.fileItem("abc1")])
        let calls = (fast.received.count, slow.received.count)
        fast.minimumLength = 5
        slow.minimumLength = 5

        coordinator.search("abcd")
        #expect(coordinator.results.isEmpty, "이전 질의의 결과가 남아 있으면 안 된다")
        #expect(coordinator.pendingProviders == 0)
        #expect(fast.received.count == calls.0)
        #expect(slow.received.count == calls.1)
    }

    @Test func clearDropsInFlightResults() async {
        await searchAndWaitForFast("abc", fast: [TestSupport.fileItem("abc1")])
        coordinator.clear()
        #expect(coordinator.results.isEmpty)
        #expect(coordinator.pendingProviders == 0)
        #expect(coordinator.query.raw.isEmpty)

        slow.release([TestSupport.fileItem("abc2")])
        // 취소된 작업이 그 결과를 받을 차례가 지났다는 신호: 그 뒤에 시작한 검색의 fast 결과(빈 결과라 목록을 바꾸지 않는다)가 반영될 때까지 기다린다
        await searchAndWaitForFast("zzzz", fast: [])
        #expect(coordinator.results.isEmpty)
        await releaseSlowAndFinish([])
        #expect(!resultIDs.contains(TestSupport.fileItem("abc2").id))
    }

    @Test func resultsAreRankedAndNotCappedAtVisibleRows() async {
        // 같은 길이의 제목은 매칭 점수가 같아 kindPriority 순서가 된다. 보이는 줄 수(9)가 아니라 결과 최대 수(100)까지 발행한다.
        let items = (0..<12).map { TestSupport.fileItem("abc\($0 % 10)\($0 / 10)", priority: $0) }
        await searchAndWaitForFast("abc", fast: items)
        await releaseSlowAndFinish([])

        #expect(settings.maxResults == 9)
        #expect(coordinator.results.count == 12)
        #expect(coordinator.results.map(\.item.kindPriority) == Array((0..<12).reversed()))
    }

    // MARK: - 파일 날짜 (results-nav-1)

    private func dated(_ title: String, daysAgo: Double?, priority: Int = 40) -> SearchItem {
        var item = TestSupport.fileItem(title, priority: priority)
        item.recency = daysAgo.map { Date().addingTimeInterval(-$0 * 86_400) }
        return item
    }

    @Test func filesWithoutLearningAreOrderedByRecencyWithinMatchKind() async {
        let app = dated("Reporter", daysAgo: nil, priority: 100)
        let oldShort = dated("report.pdf", daysAgo: 300)
        let newLong = dated("report final summary 2026.docx", daysAgo: 1)
        let newDeep = dated("report-draft.md", daysAgo: 2, priority: 36)
        let oldWordStart = dated("q3 report.key", daysAgo: 500)
        let newWordStart = dated("team report.key", daysAgo: 0)
        await searchAndWaitForFast("repo", fast: [oldWordStart, oldShort, newWordStart, app, newDeep, newLong])
        await releaseSlowAndFinish([])

        // 앱(날짜 없음)은 그대로 맨 위, 이어진 prefix 파일들은 자리를 날짜순으로 다시 채운다(깊이 감점은 자리만 정한다), 그 아래 wordStart 파일들도 날짜순
        #expect(resultIDs == [app, newLong, newDeep, oldShort, newWordStart, oldWordStart].map(\.id))
    }

    @Test func learningStillBeatsFileRecency() async {
        let old = dated("report.pdf", daysAgo: 300)
        let new = dated("report final summary 2026.docx", daysAgo: 1)
        await searchAndWaitForFast("repo", fast: [old, new])
        await releaseSlowAndFinish([])
        #expect(resultIDs == [new.id, old.id], "학습이 없으면 최근 파일이 위")

        // 한 번 고르면(래치 + 같은 질의 선택 수) 날짜보다 우선한다
        coordinator.recordSelection(old)
        await searchAndWaitForFast("repo", fast: [new, old])
        await releaseSlowAndFinish([])
        #expect(resultIDs == [old.id, new.id])
    }

    @Test func layoutVariantMatchKeepsItsDiscountEvenWithRecency() async throws {
        // "ekdns" 는 한글 자판으로 "다운": 원문이 이름과 전혀 맞지 않아 자판 보정 변형으로만 맞은 파일은 할인한 점수 그대로 둔다.
        // 날짜로 띠 천장까지 다시 매기면 할인이 사라져 원문으로 맞은 최근 파일을 넘어선다.
        let variantOnly = dated("다운로드 정리.txt", daysAgo: 0)
        let direct = dated("team ekdns notes.txt", daysAgo: 0)
        await searchAndWaitForFast("ekdns", fast: [variantOnly, direct])
        await releaseSlowAndFinish([])
        #expect(resultIDs == [direct.id, variantOnly.id])
        let variantResult = try #require(coordinator.results.first { $0.id == variantOnly.id })
        #expect(variantResult.match.kind == .prefix)
        #expect(variantResult.score < MatchKind.prefix.scoreFloor, "할인(×0.8)이 남아 있어야 한다: \(variantResult.score)")
    }

    // MARK: - 파일 검색 생략 (SearchPolicy)

    private func makeCoordinatorWithFileProvider() -> (SearchCoordinator, FakeFileSearchProvider, FakeProvider) {
        let app = FakeProvider(id: "app") { query in [TestSupport.fileItem("app-\(query.text)", priority: 100)] }
        let file = FakeFileSearchProvider(id: "file", minimumLength: 2) { query in [TestSupport.fileItem("file-\(query.text)")] }
        let coordinator = SearchCoordinator(providers: [app, file], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        return (coordinator, file, app)
    }

    @Test func fileSearchProviderIsSkippedForCalculatorExpressions() async {
        let (coordinator, file, app) = makeCoordinatorWithFileProvider()
        coordinator.search("1+2")
        #expect(coordinator.pendingProviders == 1, "파일 프로바이더는 아예 부르지 않는다")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(file.received.isEmpty)
        #expect(app.received.map(\.text) == ["1+2"])
        #expect(coordinator.results.map(\.item.title) == ["app-1+2"])
    }

    @Test func fileSearchProviderRunsForOrdinaryTextAndFileMode() async {
        let (coordinator, file, _) = makeCoordinatorWithFileProvider()
        coordinator.search("보고서")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(file.received.map(\.text) == ["보고서"])

        // 파일 모드는 수식처럼 보여도 파일을 찾는다
        coordinator.search(" 1+2")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(file.received.map(\.text) == ["보고서", "1+2"])
        #expect(file.received.last?.mode == .files)
    }

    @Test func fileSearchProviderIsSkippedInKeywordModeButNotForBareKeyword() async {
        let (coordinator, file, _) = makeCoordinatorWithFileProvider()
        coordinator.keywords = ["caf"]
        coordinator.search("caf 1h")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(file.received.isEmpty, "키워드 모드에는 파일이 무의미하다")

        // 키워드만 치면 그 글자로 보통 검색도 돌리므로 파일 검색이 따라온다
        coordinator.search("caf")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(file.received.map(\.text) == ["caf"])
    }

    // MARK: - 점진 발행 (StreamingSearchProvider)

    @Test func partialResultsArePublishedBeforeStreamingProviderFinishes() async {
        let app = FakeProvider(id: "app") { _ in [TestSupport.fileItem("abc-app", priority: 100)] }
        let spotlight = FakeStreamingProvider(id: "spotlight")
        let coordinator = SearchCoordinator(providers: [app, spotlight], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        coordinator.search("abc")
        await TestSupport.waitUntil("앱 결과 반영") { coordinator.pendingProviders == 1 && coordinator.results.count == 1 }

        // 첫 중간 결과: 앱 + 파일 1개
        spotlight.emitPartial([TestSupport.fileItem("abc1")])
        #expect(coordinator.results.map(\.item.title) == ["abc-app", "abc1"])
        #expect(coordinator.pendingProviders == 1, "중간 결과는 프로바이더를 끝내지 않는다")

        // 두 번째 중간 결과는 전체 스냅샷으로 바꿔치기 (abc1 이 빠지고 abc2, abc3)
        spotlight.emitPartial([TestSupport.fileItem("abc2"), TestSupport.fileItem("abc3")])
        #expect(coordinator.results.map(\.item.title) == ["abc-app", "abc2", "abc3"])

        // 최종 결과가 중간 결과를 대체한다
        spotlight.release([TestSupport.fileItem("abc9")])
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.item.title) == ["abc-app", "abc9"])
    }

    @Test func partialResultsOfStaleSearchAreIgnored() async {
        let spotlight = FakeStreamingProvider(id: "spotlight")
        // 빈 결과만 내는 대조 프로바이더: 현재 검색 몫의 결과가 반영되는 것을 '앞선 작업이 처리됐다' 는 신호로 쓴다
        let app = FakeProvider(id: "app")
        let coordinator = SearchCoordinator(providers: [spotlight, app], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        coordinator.search("abc")
        await TestSupport.waitUntil("첫 검색 시작") { spotlight.waitingCount == 1 && app.waitingCount == 1 }
        coordinator.search("abcd")
        await TestSupport.waitUntil("둘째 검색 시작") { spotlight.waitingCount == 2 && app.waitingCount == 2 }

        // 첫 검색(취소됨)의 중간 결과는 버린다. FakeStreamingProvider 는 가장 최근 검색에만 넘기므로 첫 검색의 handler 를 직접 흉내 낸다.
        spotlight.release([TestSupport.fileItem("abc-stale")])
        // 그 뒤에 푼 결과들(첫 검색의 app, 둘째 검색의 app)이 반영될 때면 앞서 푼 첫 검색의 결과도 처리가 끝났다
        app.release([])
        app.release([])
        await TestSupport.waitUntil("둘째 검색의 app 결과 반영") { coordinator.pendingProviders == 1 }
        #expect(coordinator.results.isEmpty)
        #expect(coordinator.query.text == "abcd")

        spotlight.emitPartial([TestSupport.fileItem("abcd1")])
        #expect(coordinator.results.map(\.item.title) == ["abcd1"])
        spotlight.release([TestSupport.fileItem("abcd1"), TestSupport.fileItem("abcd2")])
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.count == 2)
    }

    @Test func emptyPartialResultDoesNotClearList() async {
        let app = FakeProvider(id: "app") { _ in [TestSupport.fileItem("abc-app", priority: 100)] }
        let spotlight = FakeStreamingProvider(id: "spotlight")
        let coordinator = SearchCoordinator(providers: [app, spotlight], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        coordinator.search("abc")
        await TestSupport.waitUntil("앱 결과 반영") { coordinator.results.count == 1 }
        spotlight.emitPartial([TestSupport.fileItem("abc1")])
        #expect(coordinator.results.count == 2)
        spotlight.emitPartial([])
        #expect(coordinator.results.count == 2, "비어 있는 중간 결과로 목록이 줄지 않는다 (끝나기 전에는 이전 목록 유지)")
        spotlight.release([])
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.count == 1)
    }

    @Test func resultsAreCappedAtMaxRankedResultsAndProvidersGetThatLimit() async {
        settings.maxRankedResults = 5
        let items = (0..<12).map { TestSupport.fileItem("abc\($0 % 10)\($0 / 10)", priority: $0) }
        fast.respond = { _ in items }
        coordinator.search("abc")
        await TestSupport.waitUntil("fast 결과 반영") { slow.waitingCount == 1 }
        #expect(fast.receivedLimits.last == 5)
        await releaseSlowAndFinish([])

        #expect(coordinator.results.count == 5)
        #expect(coordinator.results.map(\.item.kindPriority) == Array((7..<12).reversed()))
    }

    // MARK: - 학습 질의 키

    /// 키워드 항목을 내는 가짜 프로바이더 ("n" → 항목 하나). 기본 모드에서는 응답하지 않는다.
    @MainActor
    private final class FakeKeywordProvider: KeywordSearchProvider {
        let id = "fakekw"
        let keywords: Set<String>
        let item: SearchItem
        let sharesQuery: Bool
        init(keyword: String, item: SearchItem, sharesQuery: Bool = false) {
            keywords = [keyword]
            self.item = item
            self.sharesQuery = sharesQuery
        }
        func sharesQueryWithPlainSearch(keyword: String) -> Bool { sharesQuery }
        func warmUp() async {}
        func minimumQueryLength(for mode: QueryMode) -> Int { 0 }
        func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
            guard let keyword = query.keyword, keywords.contains(keyword) else { return [] }
            return [item]
        }
    }

    private func makeKeywordCoordinator(keyword: String, keywordItem: SearchItem, plain: FakeProvider) -> SearchCoordinator {
        SearchCoordinator(
            providers: [plain, FakeKeywordProvider(keyword: keyword, item: keywordItem)],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )
    }

    @Test func rankingKeyFollowsMode() {
        #expect(SearchCoordinator.rankingKey(for: QueryParser.parse("sa")) == "sa")
        #expect(SearchCoordinator.rankingKey(for: QueryParser.parse(" sa")) == "open sa")
        #expect(SearchCoordinator.rankingKey(for: QueryParser.parse("'sa")) == "open sa")
        #expect(SearchCoordinator.rankingKey(for: QueryParser.parse("open sa")) == "open sa")
        #expect(SearchCoordinator.rankingKey(for: QueryParser.parse(" ")) == "")
        #expect(SearchCoordinator.rankingKey(for: QueryParser.parse("n", keywords: ["n"])) == "n")
        #expect(SearchCoordinator.rankingKey(for: QueryParser.parse("clip sa", keywords: ["clip"])) == "clip sa")
    }

    @Test func keywordOnlyQueryLearnsUnderTheKeywordAndKeywordItemsLearnWithoutQuery() async {
        let naver = SearchItem(id: "web:naver", title: "네이버 검색", kind: .webSearch)
        let notes = SearchItem(id: "app:/Applications/Notes.app", title: "n", kind: .application, path: "/Applications/Notes.app", kindPriority: 100)
        let plain = FakeProvider(id: "plain") { _ in [notes] }
        let coordinator = makeKeywordCoordinator(keyword: "n", keywordItem: naver, plain: plain)

        coordinator.search("n")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.id) == [naver.id, notes.id], "키워드 항목이 맨 위, 보통 결과가 아래")

        // 보통 결과(Notes)는 랭킹에 쓴 키("n")로, 키워드 항목(네이버)은 질의 없이 기록한다
        #expect(coordinator.learningQuery(for: notes) == "n")
        #expect(coordinator.learningQuery(for: naver) == "")

        coordinator.recordSelection(notes)
        coordinator.recordSelection(naver)
        let ledger = coordinator.usageLedgerForTesting
        #expect(ledger.latch(for: "n")?.itemID == notes.id, "키워드 항목이 래치를 차지하지 않는다")
        #expect(ledger.stats(for: notes.id)?.queryHits["n"] == 1)
        #expect(ledger.stats(for: naver.id)?.count == 1)
        #expect(ledger.stats(for: naver.id)?.queryHits.isEmpty == true)
    }

    @Test func keywordFollowedBySpaceRunsOnlyTheKeywordProvider() async {
        // "clip" 만 치면 그 글자로 보통 검색도 돌지만, 공백까지 치면("clip ": 클립보드 뷰어 핫키가 여는 질의) 키워드 결과만 나온다
        let clipItem = SearchItem(id: "clip:1", title: "복사한 글", kind: .clipboard)
        let clipApp = SearchItem(id: "app:/Applications/Clipper.app", title: "clip", kind: .application, path: "/Applications/Clipper.app", kindPriority: 100)
        let plain = FakeProvider(id: "plain") { _ in [clipApp] }
        let coordinator = makeKeywordCoordinator(keyword: "clip", keywordItem: clipItem, plain: plain)

        coordinator.search("clip")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.id) == [clipItem.id, clipApp.id], "키워드만 치면 보통 결과가 아래에 붙는다")

        coordinator.search("clip ")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.id) == [clipItem.id], "공백 뒤에는 보통 결과가 섞이지 않는다")
        #expect(plain.received.map(\.text) == ["clip"], "보통 프로바이더는 공백 없는 질의에서만 불렸다")
    }

    @Test func wordKeywordSharesItsQueryWithPlainSearch() async {
        // 낱말 키워드(google) 뒤에 글자가 붙어도 원문 전체로 보통 검색이 함께 돈다: "google chrome" 에서 Chrome 앱이 사라지지 않고,
        // 원문 전체가 이름의 앞부분과 맞은 결과는 웹 줄보다 위, 낱말 중간에서 맞은 결과는 아래
        let webRow = SearchItem(id: "web:google", title: "구글에서 검색", kind: .webSearch)
        let chrome = SearchItem(id: "app:/Applications/Google Chrome.app", title: "Google Chrome", kind: .application, path: "/Applications/Google Chrome.app", kindPriority: 100)
        let notes = TestSupport.fileItem("team google chrome notes.txt")
        // 실제 프로바이더처럼 검색어의 모든 낱말이 이름에 든 항목만 돌려준다
        let plain = FakeProvider(id: "plain") { query in
            let words = query.text.lowercased().split(separator: " ")
            return [notes, chrome].filter { item in words.allSatisfy { item.title.lowercased().contains($0) } }
        }
        let coordinator = SearchCoordinator(
            providers: [plain, FakeKeywordProvider(keyword: "google", item: webRow, sharesQuery: true)],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )

        coordinator.search("google chrome")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.id) == [chrome.id, webRow.id, notes.id])
        #expect(plain.received.last?.text == "google chrome", "보통 프로바이더는 원문 전체를 받는다")
        #expect(plain.received.last?.mode == .default)
        #expect(coordinator.isKeywordItem(webRow) && !coordinator.isKeywordItem(chrome))
        // 학습 키는 원문 전체 (키워드 + 인자)
        #expect(coordinator.learningQuery(for: chrome) == "google chrome")

        coordinator.search("google ch")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.id) == [chrome.id, webRow.id, notes.id], "접두 일치 앱이 웹 줄보다 위, 낱말 중간에서 맞은 파일은 아래")

        // 키워드 뒤 공백만 쳐도 앱이 사라지지 않는다 ("google " → 원문 "google" 로 보통 검색)
        coordinator.search("google ")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.id) == [chrome.id, webRow.id, notes.id])

        // 이름으로 맞는 것이 없으면 키워드 줄만
        coordinator.search("google 날씨")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.id) == [webRow.id])

        // 키워드만 친 경우는 전과 같다: 키워드 줄이 위, 보통 결과가 아래
        coordinator.search("google")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.id) == [webRow.id, chrome.id, notes.id])
    }

    @Test func keywordWithArgumentDoesNotTouchPlainLatch() async {
        let clipItem = SearchItem(id: "clip:1", title: "sa 어쩌구", kind: .clipboard)
        let safari = SearchItem(id: "app:/Applications/Safari.app", title: "Safari", kind: .application, path: "/Applications/Safari.app", kindPriority: 100)
        let plain = FakeProvider(id: "plain") { _ in [safari] }
        let coordinator = makeKeywordCoordinator(keyword: "clip", keywordItem: clipItem, plain: plain)

        coordinator.search("sa")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        coordinator.recordSelection(safari)
        #expect(coordinator.usageLedgerForTesting.latch(for: "sa")?.itemID == safari.id)

        coordinator.search("clip sa")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.id) == [clipItem.id])
        #expect(coordinator.learningQuery(for: clipItem) == "")
        coordinator.recordSelection(clipItem)
        coordinator.recordSelection(clipItem)
        #expect(coordinator.usageLedgerForTesting.latch(for: "sa")?.itemID == safari.id, "clip sa 의 선택이 sa 의 래치를 덮어쓰지 않는다")
    }

    @Test func fileModeLearnsAndRanksUnderItsOwnKey() async {
        // 같은 길이 제목 + 같은 우선순위 → 래치가 없으면 fast 가 준 순서(a, b)
        let a = TestSupport.fileItem("sa1")
        let b = TestSupport.fileItem("sa2")
        await searchAndWaitForFast(" sa", fast: [a, b])
        await releaseSlowAndFinish([])
        #expect(resultIDs == [a.id, b.id])
        #expect(coordinator.learningQuery(for: b) == "open sa")

        coordinator.recordSelection(b)
        await searchAndWaitForFast(" sa", fast: [a, b])
        await releaseSlowAndFinish([])
        #expect(resultIDs == [b.id, a.id], "파일 모드의 래치가 파일 모드 검색에 적용된다")

        // 기본 모드 "sa" 의 래치는 생기지 않았다
        #expect(coordinator.usageLedgerForTesting.latch(for: "sa") == nil)
        #expect(coordinator.usageLedgerForTesting.latch(for: "open sa")?.itemID == b.id)
    }
}
