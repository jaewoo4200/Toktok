import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 클립 ⌘S → 새 스니펫 (clipboard-snippets-ui-9)과 빈 뷰어 맨 위 '모든 스니펫' 줄 (clipboard-snippets-ui-10 일부).
/// 임시 기록·임시 스니펫 파일만 쓰고 설정 창은 열지 않는다 (열기 요청만 센다).
@Suite("ClipboardSaveAsSnippet")
@MainActor
final class ClipboardSaveAsSnippetTests {
    private let directory: URL
    private let history: ClipboardHistory
    private let snippets: SnippetStore

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        history = ClipboardHistory(settings: ClipboardFixture.makeSettings(), directory: directory.appending(path: "clip"),
                                   pasteboard: ClipboardFixture.makePasteboard(), currentSource: { nil })
        snippets = SnippetStore(fileURL: directory.appending(path: "snippets.json"))
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func textItem(_ text: String) throws -> SearchItem {
        let entry = try #require(history.store?.add(ClipboardFixture.textEntry(text), at: Date()))
        return ClipboardProvider.item(for: entry, now: Date(), homeDirectory: nil)
    }

    @Test func savesTheFullTextAsANewSnippetAndOpensIt() async throws {
        var opened = 0
        let action = ClipboardSaveAsSnippetAction(history: history, snippetStore: { [snippets] in snippets }, openSnippetSettings: { opened += 1 }, isEnabled: { true })
        let item = try textItem("  회의 안내\n둘째 줄\n셋째 줄")

        #expect(action.canHandle(item))
        try await action.perform(item)
        let snippet = try #require(snippets.snippets.last)
        #expect(snippet.text == "  회의 안내\n둘째 줄\n셋째 줄", "요약이 아니라 전체 텍스트")
        #expect(snippet.name == "회의 안내")
        #expect(snippet.keyword.isEmpty)
        #expect(snippets.requestedSelectionID == snippet.id, "설정 창이 이 스니펫을 골라 보인다")
        #expect(opened == 1)
    }

    @Test func onlyTextClipsCanBeSaved() throws {
        let action = ClipboardSaveAsSnippetAction(history: history, snippetStore: { [snippets] in snippets }, openSnippetSettings: {}, isEnabled: { true })
        let image = try #require(history.store?.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:1", imagePNG: ClipboardFixture.pngData(width: 2, height: 2),
                                                                             imageWidth: 2, imageHeight: 2), at: Date()))
        #expect(!action.canHandle(ClipboardProvider.item(for: image, now: Date(), homeDirectory: nil)))
        #expect(!action.canHandle(ClipboardProvider.snippetListItem(query: "snip ")))
    }

    /// 리뷰 34번: 스니펫 기능이 꺼져 있으면 ⌘S 액션이 보이지 않는다
    @Test func hiddenWhenSnippetsAreOff() throws {
        let action = ClipboardSaveAsSnippetAction(history: history, snippetStore: { [snippets] in snippets }, openSnippetSettings: {}, isEnabled: { false })
        #expect(!action.canHandle(try textItem("x")))
    }

    /// 리뷰 35번: 스니펫 파일 저장이 막혀 있으면 만든 것처럼 보이지 않게 실패를 알리고 아무것도 더하지 않는다
    @Test func blockedSnippetFileRefusesTheSave() async throws {
        let snippetsURL = directory.appending(path: "blocked-snippets.json", directoryHint: .notDirectory)
        try Data("[]".utf8).write(to: snippetsURL)
        let path = snippetsURL.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        let blocked = SnippetStore(fileURL: snippetsURL, collectionsFileURL: directory.appending(path: "blocked-collections.json"))
        #expect(!blocked.canSave)
        var opened = 0
        let action = ClipboardSaveAsSnippetAction(history: history, snippetStore: { blocked }, openSnippetSettings: { opened += 1 }, isEnabled: { true })

        await #expect(throws: ActionError.self) { try await action.perform(try self.textItem("남지 않을 글")) }
        #expect(blocked.snippets.isEmpty && opened == 0)
    }

    @Test func defaultNameUsesTheFirstNonEmptyLine() {
        #expect(ClipboardSaveAsSnippetAction.defaultName(for: "\n\n  첫 줄 \n다음") == "첫 줄")
        #expect(ClipboardSaveAsSnippetAction.defaultName(for: "   ") == "새 스니펫")
        let long = String(repeating: "가", count: 60)
        let name = ClipboardSaveAsSnippetAction.defaultName(for: long)
        #expect(name.count == ClipboardSaveAsSnippetAction.nameLimit)
        #expect(name.hasSuffix("…"))
    }

    @Test func commandSOnAClipRunsTheSaveActionAndIsIgnoredElsewhere() async throws {
        let clip = try textItem("저장할 글")
        let file = TestSupport.fileItem("abc.txt")
        let fast = FakeProvider(id: "fast") { _ in [clip, file] }
        let settings = TestSupport.makeSettings()
        let coordinator = SearchCoordinator(providers: [fast], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        let registry = ActionRegistry()
        registry.registerClipboardActions(history: history, snippetsEnabled: { true })
        let viewModel = LauncherViewModel(coordinator: coordinator, registry: registry, settings: settings)
        viewModel.setQuery("abc")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 && coordinator.resultsAreCurrent }

        let ids = coordinator.results.map(\.item.id)
        let clipIndex = try #require(ids.firstIndex(of: clip.id))
        let fileIndex = try #require(ids.firstIndex(of: file.id))
        func select(_ index: Int) {
            _ = viewModel.handle(.moveToFirst)
            for _ in 0..<index { _ = viewModel.handle(.moveDown) }
        }
        select(clipIndex)
        #expect(viewModel.handle(.saveAsSnippet).performed?.actionID == ClipboardSaveAsSnippetAction.actionID)
        select(fileIndex)
        #expect(viewModel.handle(.saveAsSnippet).isIgnored, "클립 텍스트가 아니면 ⌘S 는 무시")
    }

    @Test func registryListsSaveAsSnippetForTextClips() throws {
        let registry = ActionRegistry()
        registry.registerClipboardActions(history: history, snippetsEnabled: { true })
        let item = try textItem("x")
        #expect(registry.actions(for: item).map(\.id).contains(ClipboardSaveAsSnippetAction.actionID))
        #expect(registry.actions(for: item).first { $0.id == ClipboardSaveAsSnippetAction.actionID }?.shortcutHint == "⌘S")
    }

    // MARK: - '모든 스니펫' 줄

    @Test func emptyViewerQueryStartsWithAllSnippetsRow() async throws {
        _ = try textItem("클립 하나")
        let provider = ClipboardProvider(history: history, snippetListQuery: { "snip " })
        let items = await provider.search(QueryParser.parse("clip", keywords: provider.keywords), limit: 40)
        #expect(items.map(\.title) == ["모든 스니펫", "클립 하나"])
        let row = items[0]
        #expect(row.kind != .clipboard, "클립 액션이 붙지 않는다")
        #expect(row.payload[LauncherViewModel.invalidPayloadKey] == "1")
        #expect(row.payload[LauncherViewModel.autocompletePayloadKey] == "snip ")

        let filtered = await provider.search(QueryParser.parse("clip 클립", keywords: provider.keywords), limit: 40)
        #expect(filtered.map(\.title) == ["클립 하나"], "검색어가 있으면 줄을 넣지 않는다")
        let off = ClipboardProvider(history: history, snippetListQuery: { nil })
        #expect(await off.search(QueryParser.parse("clip", keywords: off.keywords), limit: 40).map(\.title) == ["클립 하나"])
    }

    /// 리뷰 1·3·7번: 줄은 맨 위지만 처음 선택·⌘1 은 첫 클립 (⌥⌘C → ↩ = 가장 최근 클립 붙여넣기), ↑ 로 올라가 ↩ 하면 스니펫 목록
    @Test func allSnippetsRowKeepsReturnAndCommandOneOnTheNewestClip() async throws {
        _ = try textItem("오래된 클립")
        let newest = try textItem("가장 최근 클립")
        let provider = ClipboardProvider(history: history, snippetListQuery: { "snip " })
        let settings = TestSupport.makeSettings()
        let coordinator = SearchCoordinator(providers: [provider], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        let viewModel = LauncherViewModel(coordinator: coordinator, registry: .makeDefault(), settings: settings)
        viewModel.setQuery("clip")
        await TestSupport.waitUntil("뷰어") { coordinator.pendingProviders == 0 && coordinator.resultsAreCurrent && coordinator.results.count == 3 }
        #expect(coordinator.results.first?.item.title == "모든 스니펫")
        #expect(viewModel.leadingHeaderCount == 1)
        #expect(viewModel.selectedIndex == 1, "처음 선택은 첫 클립")
        #expect(viewModel.handle(.submit(.plain)).performed?.itemID == newest.id, "↩ = 가장 최근 클립")
        #expect(viewModel.handle(.activateShortcut(0)).performed?.itemID == newest.id, "⌘1 = 가장 최근 클립")

        _ = viewModel.handle(.moveToFirst)
        _ = viewModel.handle(.moveUp)
        #expect(viewModel.selectedIndex == 0, "↑ 로 안내 줄을 고를 수 있다")
        _ = viewModel.handle(.submit(.plain))
        #expect(viewModel.query == "snip ")
    }

    @Test func snippetListQueryFollowsFeatureSettings() {
        let features = FeatureSettings(defaults: TestSupport.makeDefaults("snippet-list").defaults)
        let query = ClipboardProvider.snippetListQuery(features: features)
        #expect(query() == "snip ")
        features.snippetKeyword = " Sn , snippets"
        #expect(query() == "sn ")
        features.snippetsEnabled = false
        #expect(query() == nil)
    }
}
