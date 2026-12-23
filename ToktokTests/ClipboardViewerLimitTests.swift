import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 뷰어에서 보관 중인 기록 전체 스크롤 (clipboard-snippets-ui-5): 클립보드 키워드 모드는 결과 최대 수 대신 보관 개수까지 보인다.
@Suite("ClipboardViewerLimit")
@MainActor
struct ClipboardViewerLimitTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeHistory(entries: Int) throws -> ClipboardHistory {
        let history = ClipboardHistory(settings: ClipboardFixture.makeSettings(), directory: try TestSupport.makeTemporaryDirectory(),
                                       pasteboard: ClipboardFixture.makePasteboard(), currentSource: { nil })
        let store = try #require(history.store)
        for index in 0..<entries {
            store.add(ClipboardFixture.textEntry("클립 \(index)"), at: t0.addingTimeInterval(Double(index)))
        }
        return history
    }

    @Test func viewerShowsEveryStoredEntryBeyondTheResultLimit() async throws {
        let history = try makeHistory(entries: 130)
        history.settings.maxEntries = 500
        let settings = TestSupport.makeSettings()
        settings.maxRankedResults = 20
        let coordinator = SearchCoordinator(providers: [ClipboardProvider(history: history)],
                                            usageStore: TestSupport.makeUsageStore(in: try TestSupport.makeTemporaryDirectory()),
                                            settings: settings)

        coordinator.search("clip")
        await TestSupport.waitUntil("클립보드 전체") { coordinator.pendingProviders == 0 && !coordinator.results.isEmpty }
        #expect(coordinator.results.count == 130, "결과 최대 수(20)가 아니라 보관한 130개 전부")
        #expect(coordinator.results.first?.item.title == "클립 129", "최신순")
        #expect(coordinator.results.last?.item.title == "클립 0")
    }

    @Test func otherKeywordProvidersKeepTheResultLimit() throws {
        let history = try makeHistory(entries: 0)
        history.settings.maxEntries = 2000
        #expect(ClipboardProvider(history: history).keywordModeResultLimit(defaultLimit: 100) == 2001, "보관 개수 + 맨 위 안내 줄")
        #expect(ClipboardClearProvider(history: history).keywordModeResultLimit(defaultLimit: 100) == 100, "기본 구현은 결과 최대 수 그대로")
        history.settings.maxEntries = 100
        #expect(ClipboardProvider(history: history).keywordModeResultLimit(defaultLimit: 300) == 301, "결과 최대 수보다 작게 줄이지는 않는다")
    }

    /// 리뷰 13번: 기록이 꽉 차도 안내 줄 때문에 가장 오래된 클립이 잘리지 않는다
    @Test func fullHistoryStillShowsTheOldestClipUnderTheHeader() async throws {
        let history = try makeHistory(entries: 30)
        history.settings.maxEntries = 30
        let settings = TestSupport.makeSettings()
        settings.maxRankedResults = 20
        let coordinator = SearchCoordinator(providers: [ClipboardProvider(history: history, snippetListQuery: { "snip " })],
                                            usageStore: TestSupport.makeUsageStore(in: try TestSupport.makeTemporaryDirectory()),
                                            settings: settings)
        coordinator.search("clip")
        await TestSupport.waitUntil("뷰어") { coordinator.pendingProviders == 0 && !coordinator.results.isEmpty }
        #expect(coordinator.results.count == 31, "안내 줄 + 30개")
        #expect(coordinator.results.last?.item.title == "클립 0")
    }

    /// 리뷰 15번: 키워드만 친 `clip` 에서 함께 도는 보통 검색 프로바이더는 평소 결과 최대 수를 받는다
    @Test func plainProvidersKeepTheNormalLimitForABareKeyword() async throws {
        let history = try makeHistory(entries: 3)
        history.settings.maxEntries = 500
        let settings = TestSupport.makeSettings()
        settings.maxRankedResults = 20
        let plain = FakeProvider(id: "plain") { _ in [] }
        let coordinator = SearchCoordinator(providers: [ClipboardProvider(history: history), plain],
                                            usageStore: TestSupport.makeUsageStore(in: try TestSupport.makeTemporaryDirectory()),
                                            settings: settings)
        coordinator.search("clip")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 && !coordinator.results.isEmpty }
        #expect(!plain.receivedLimits.isEmpty, "키워드만 친 질의라 보통 검색도 돈다")
        #expect(plain.receivedLimits.allSatisfy { $0 == 20 }, "보통 검색 job 은 보관 개수가 아니라 결과 최대 수")
    }
}
