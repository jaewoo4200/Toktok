import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 친 주소 바로 열기(URLProvider)와 URL 기록(URLHistoryStore·URLHistoryProvider·액션).
/// 기록 파일은 임시 폴더, 설정은 테스트 전용 도메인, 브라우저 열기와 확인 창은 가짜다.
@Suite("URL open and history")
@MainActor
final class URLFeatureTests {
    private let directory: URL
    private let testDefaults: TestSupport.TestDefaults
    private let settings: SettingsStore
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        testDefaults = TestSupport.makeDefaults("url")
        settings = SettingsStore(defaults: testDefaults.defaults)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        testDefaults.cleanup()
    }

    private var historyFile: URL { directory.appending(path: "url-history.json") }

    /// 학습 장부에서 지우라고 넘겨받은 항목 ID 들 (가짜)
    private final class ForgottenIDs {
        var ids: [Set<String>] = []
    }

    private let forgotten = ForgottenIDs()

    private func makeStore() -> URLHistoryStore {
        let forgotten = self.forgotten
        return URLHistoryStore(fileURL: historyFile, settings: settings, now: { [unowned self] in self.now }, forgetUsage: { forgotten.ids.append($0) })
    }

    /// 연 주소를 기록하는 가짜 열기
    private final class OpenedURLs {
        var urls: [URL] = []
    }

    // MARK: - 친 주소

    @Test func typedURLGetsAPinnedOpenRow() async {
        let provider = URLProvider()
        let items = await provider.search(QueryParser.parse("naver.com/abc"), limit: 10)
        #expect(items.map(\.id) == ["url:typed"])
        #expect(items.first?.payload[WebSearchPayload.url] == "https://naver.com/abc")
        #expect(items.first?.payload[ActionRegistry.defaultActionPayloadKey] == OpenTypedURLAction.actionID)
        #expect(items.first?.kindPriority == 100)
        for text in ["report.pdf", "naver", "1+2"] {
            #expect(await provider.search(QueryParser.parse(text), limit: 10).isEmpty, "\(text)")
        }
        #expect(await provider.search(QueryParser.parse(" naver.com"), limit: 10).isEmpty, "파일 모드에서는 주소로 보지 않는다")
    }

    @Test func typedURLIsShownAboveResultsInsteadOfFallback() async {
        let file = TestSupport.fileItem("naver.com 메모")
        let files = FakeProvider(id: "files") { _ in [file] }
        let coordinator = SearchCoordinator(
            providers: [files, URLProvider(), WebSearchProvider(settings: settings)],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )
        coordinator.search("naver.com")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 && !coordinator.results.isEmpty }
        #expect(coordinator.results.first?.id == "url:typed")
    }

    @Test func typedURLReplacesTheFallbackWhenNothingElseMatches() async {
        // 주소 말고는 결과가 없는 흔한 경우: Fallback(웹 검색) 대신 주소 줄 하나 (나머지 검색은 아무것도 못 찾는다)
        let nothing = FakeProvider(id: "files") { _ in [] }
        let withURL = SearchCoordinator(
            providers: [nothing, URLProvider(), WebSearchProvider(settings: settings)],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )
        withURL.search("naver.com")
        await TestSupport.waitUntil("검색 완료") { withURL.pendingProviders == 0 && !withURL.results.isEmpty }
        #expect(withURL.results.map(\.id) == ["url:typed"])
        #expect(!withURL.isShowingFallback)

        // 대조: 주소 프로바이더가 없으면 같은 글자가 Fallback 웹 검색이 된다
        let withoutURL = SearchCoordinator(
            providers: [nothing, WebSearchProvider(settings: settings)],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )
        withoutURL.search("naver.com")
        await TestSupport.waitUntil("검색 완료") { withoutURL.pendingProviders == 0 && !withoutURL.results.isEmpty }
        #expect(withoutURL.isShowingFallback)
    }

    @Test func openingRecordsTheURLAndCopyStillWorks() async throws {
        let store = makeStore()
        let opened = OpenedURLs()
        let action = OpenTypedURLAction(store: store, open: { opened.urls.append($0); return true })
        let item = URLProvider.item(for: URL(string: "https://naver.com/abc")!, typed: "naver.com/abc")
        #expect(action.canHandle(item))
        try await action.perform(item)
        #expect(opened.urls.map(\.absoluteString) == ["https://naver.com/abc"])
        #expect(store.history.entries.map(\.url) == ["https://naver.com/abc"])

        // ⌥↩ 는 URL 복사, 보통 웹 검색 열기는 이 항목을 맡지 않는다 (액션 목록에 같은 줄이 두 번 나오지 않게)
        let registry = ActionRegistry.makeDefault()
        #expect(registry.action(for: item, trigger: .option_)?.id == "copyURL")
        #expect(!OpenURLAction().canHandle(item))
        #expect(OpenURLAction().canHandle(WebSearchProvider.item(for: WebSearchEngine.defaults[0], text: "a")!))
    }

    @Test func failedOpenDoesNotRecord() async {
        let store = makeStore()
        let action = OpenTypedURLAction(store: store, open: { _ in false })
        let item = URLProvider.item(for: URL(string: "https://naver.com")!, typed: "naver.com")
        await #expect(throws: ActionError.self) { try await action.perform(item) }
        #expect(store.history.entries.isEmpty)
    }

    // MARK: - 기록

    @Test func historyIsSavedAndOfferedByPrefix() async throws {
        let store = makeStore()
        store.record(URL(string: "https://www.naver.com/abc")!)
        now = now.addingTimeInterval(60)
        store.record(URL(string: "https://news.naver.com")!)
        // 파일에 남아 다시 읽힌다
        let reloaded = makeStore()
        #expect(reloaded.history.entries.map(\.url) == ["https://news.naver.com", "https://www.naver.com/abc"])

        let provider = URLHistoryProvider(store: reloaded)
        #expect(provider.minimumQueryLength(for: .default) == 2)
        let items = await provider.search(QueryParser.parse("nav"), limit: 20)
        #expect(items.map(\.id) == ["urlHistory:https://www.naver.com/abc"])
        #expect(items.first?.title == "naver.com/abc")
        #expect(items.first?.payload[URLHistoryPayload.url] == "https://www.naver.com/abc")
        // 친 글이 곧 그 주소면 위의 "주소 열기" 줄이 있으므로 기록 줄은 뺀다
        #expect(await provider.search(QueryParser.parse("news.naver.com"), limit: 20).isEmpty)
        #expect(await provider.search(QueryParser.parse("news"), limit: 20).count == 1)
    }

    @Test func historyHonorsSwitchAndRetention() {
        let store = makeStore()
        settings.urlHistoryEnabled = false
        store.record(URL(string: "https://naver.com")!)
        #expect(store.history.entries.isEmpty)

        settings.urlHistoryEnabled = true
        settings.urlHistoryRetention = .week
        store.record(URL(string: "https://naver.com")!)
        #expect(store.matches("nav", limit: 10).count == 1)
        now = now.addingTimeInterval(URLHistoryRetention.week.interval + 1)
        #expect(store.matches("nav", limit: 10).isEmpty)
        #expect(makeStore().history.entries.isEmpty, "만료된 기록은 파일에서도 지운다")
    }

    @Test func deleteOneAndClearAll() async throws {
        let store = makeStore()
        store.record(URL(string: "https://a.example.com")!)
        store.record(URL(string: "https://b.example.com")!)
        let entry = try #require(store.history.entries.first { $0.url == "https://a.example.com" })
        let item = URLHistoryProvider.item(entry)

        try await URLHistoryDeleteAction(store: store).perform(item)
        #expect(store.history.entries.map(\.url) == ["https://b.example.com"])

        let cancelled = URLHistoryClearAllAction(store: store, confirm: { throw ConfirmationPrompt.Cancelled() })
        await #expect(throws: ConfirmationPrompt.Cancelled.self) { try await cancelled.perform(item) }
        #expect(store.history.entries.count == 1)

        try await URLHistoryClearAllAction(store: store, confirm: {}).perform(item)
        #expect(store.history.entries.isEmpty)
        #expect(makeStore().history.entries.isEmpty)
    }

    @Test func corruptHistoryFileIsBackedUp() throws {
        try Data("not json".utf8).write(to: historyFile)
        let store = makeStore()
        #expect(store.history.entries.isEmpty)
        #expect(FileManager.default.fileExists(atPath: historyFile.appendingPathExtension("bak").path))
    }

    @Test func forwardDeleteRemovesHistoryItemInPlace() async {
        let entry = URLHistoryEntry(url: "https://naver.com/abc", lastOpened: now)
        let item = URLHistoryProvider.item(entry)
        let fake = FakeProvider(id: "history") { _ in [item] }
        let coordinator = SearchCoordinator(providers: [fake], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        let viewModel = LauncherViewModel(coordinator: coordinator, registry: .makeDefault(), settings: settings)
        viewModel.setQuery("naver")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 && !viewModel.results.isEmpty }
        guard case .performInPlace(let action, let target) = viewModel.handle(.deleteSelected) else {
            Issue.record("URL 기록 항목의 fn⌫ 는 제자리 삭제여야 한다")
            return
        }
        #expect(action.id == URLHistoryDeleteAction.actionID)
        #expect(target.id == item.id)
    }

    @Test func userInfoIsHiddenAndNotRecorded() async throws {
        let url = try #require(URLDetector.url(from: "smb://user:secret@nas.local/share"))
        let item = URLProvider.item(for: url, typed: "smb://user:secret@nas.local/share")
        #expect(item.title == "nas.local/share")
        #expect(item.subtitle?.contains("secret") == false)
        #expect(item.matchKeys.joined().contains("secret") == false)
        // 열 때는 사용자 정보를 그대로 넘긴다 (서버 접속에 쓰인다). 기록에는 남기지 않는다.
        #expect(item.payload[WebSearchPayload.url] == "smb://user:secret@nas.local/share")
        let store = makeStore()
        try await OpenTypedURLAction(store: store, open: { _ in true }).perform(item)
        #expect(store.history.entries.map(\.url) == ["smb://nas.local/share"])
        let saved = try String(contentsOf: historyFile, encoding: .utf8)
        #expect(!saved.contains("secret"))
    }

    @Test func removingHistoryAlsoForgetsLearningAndIsNotLearned() async throws {
        let store = makeStore()
        store.record(URL(string: "https://a.example.com")!)
        store.record(URL(string: "https://b.example.com")!)
        store.remove("https://a.example.com")
        #expect(forgotten.ids == [["urlHistory:https://a.example.com"]])
        store.removeAll()
        #expect(forgotten.ids.last == ["urlHistory:https://b.example.com"])
        #expect(!URLHistoryDeleteAction(store: store).recordsUsage)
        #expect(!URLHistoryClearAllAction(store: store, confirm: {}).recordsUsage)
        #expect(OpenTypedURLAction(store: store, open: { _ in true }).recordsUsage)
        #expect(URLHistoryProvider.item(URLHistoryEntry(url: "https://a.example.com", lastOpened: now)).id == URLHistoryStore.itemID(for: "https://a.example.com"))
    }

    @Test func retentionIsAppliedWhenLoadingAndWhenTheSettingChanges() throws {
        settings.urlHistoryRetention = .year
        let store = makeStore()
        store.record(URL(string: "https://old.example.com")!)
        now = now.addingTimeInterval(URLHistoryRetention.month.interval + 60)
        store.record(URL(string: "https://new.example.com")!)
        #expect(store.history.entries.count == 2)

        // 기간을 줄이면 바로 (검색을 기다리지 않고) 지우고, 학습에서도 지운다
        settings.urlHistoryRetention = .month
        store.applyRetention()
        #expect(store.history.entries.map(\.url) == ["https://new.example.com"])
        #expect(forgotten.ids.last == ["urlHistory:https://old.example.com"])

        // 읽을 때도 적용한다
        settings.urlHistoryRetention = .week
        now = now.addingTimeInterval(URLHistoryRetention.week.interval + 60)
        #expect(makeStore().history.entries.isEmpty)
    }

}
