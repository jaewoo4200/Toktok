import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 임시 폴더 트리: Documents/(a.txt), Empty/, b2.txt, b10.txt, .hidden, Tool.app/(패키지), docs-link → Documents
private struct BrowseTree: Sendable {
    let root: URL

    init() throws {
        root = try TestSupport.makeTemporaryDirectory()
        let fm = FileManager.default
        try fm.createDirectory(at: url("Documents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: url("Empty"), withIntermediateDirectories: true)
        try fm.createDirectory(at: url("Tool.app/Contents"), withIntermediateDirectories: true)
        for name in ["Documents/a.txt", "b2.txt", "b10.txt", ".hidden"] {
            try Data(name.utf8).write(to: url(name))
        }
        try fm.createSymbolicLink(at: url("docs-link"), withDestinationURL: url("Documents"))
    }

    func url(_ relative: String) -> URL { root.appending(path: relative) }

    /// 끝에 `/` 없는 절대 경로 (relative 가 비면 트리 자신)
    func path(_ relative: String) -> String {
        var base = root.path(percentEncoded: false)
        if base.count > 1, base.hasSuffix("/") { base.removeLast() }
        return relative.isEmpty ? base : base + "/" + relative
    }

    /// 절대 경로 탐색 입력 ("<root>/" 또는 "<root>/Documents/")
    func input(_ relative: String = "") -> String { path(relative) + "/" }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

// MARK: - 프로바이더

@Suite("FileBrowserProvider")
@MainActor
final class FileBrowserProviderTests {
    private let tree: BrowseTree
    private let suite = TestSupport.makeDefaults("fileBrowser")
    private let settings: FileBrowserSettings
    private let provider: FileBrowserProvider

    init() throws {
        tree = try BrowseTree()
        settings = FileBrowserSettings(defaults: suite.defaults)
        // `~` 가 임시 폴더를 가리키게 한다
        settings.homeDirectory = tree.path("")
        provider = FileBrowserProvider(settings: settings)
    }

    deinit {
        tree.remove()
        suite.cleanup()
    }

    private func items(_ raw: String, limit: Int = 100) async -> [SearchItem] {
        await provider.search(QueryParser.parse(raw), limit: limit)
    }

    private func titles(_ raw: String, limit: Int = 100) async -> [String] {
        await items(raw, limit: limit).map(\.title)
    }

    /// 안내 줄 하나만 나왔으면 그 종류 ("missing", "empty" …)
    private func hintKind(_ raw: String) async -> String? {
        let result = await items(raw)
        guard result.count == 1, result[0].id.hasPrefix(FileBrowserProvider.hintIDPrefix) else { return nil }
        #expect(result[0].payload[LauncherViewModel.invalidPayloadKey] == "1", "안내 줄은 ↩ 로 실행하지 않는다")
        return String(result[0].id.dropFirst(FileBrowserProvider.hintIDPrefix.count))
    }

    private static let homeListing = ["docs-link", "Documents", "Empty", "b2.txt", "b10.txt", "Tool.app"]

    @Test func listsHomeFoldersFirstByNameWithoutHiddenFiles() async {
        #expect(await titles("~/") == Self.homeListing)
        #expect(await titles("~") == Self.homeListing, "~ 만 쳐도 홈 내용")
        #expect(await titles(tree.input()) == Self.homeListing, "절대 경로도 같다")
        #expect(await titles("~/Documents/") == ["a.txt"])
        #expect(await titles("~/docs-link/") == ["a.txt"], "폴더를 가리키는 링크 안으로")
    }

    @Test func fragmentFiltersByPrefixOrWildcard() async {
        #expect(await titles("~/b") == ["b2.txt", "b10.txt"])
        #expect(await titles("~/B1") == ["b10.txt"])
        #expect(await titles("~/b*0") == ["b10.txt"])
        #expect(await titles("~/do") == ["docs-link", "Documents"])
        #expect(await hintKind("~/zz") == "noMatch")
    }

    @Test func hiddenFilesNeedDotFragmentOrSetting() async {
        #expect(await titles("~/.") == [".hidden"])
        #expect(await !titles("~/").contains(".hidden"))
        settings.showsHiddenFiles = true
        #expect(await titles("~/").contains(".hidden"))
    }

    /// macOS 숨김 플래그(UF_HIDDEN, Finder 가 감추는 /usr·~/Library)도 숨김. 이름을 치면 보인다.
    @Test func flagHiddenEntriesShowOnlyWhenNamedOrSettingIsOn() async throws {
        var secret = tree.url("Secret")
        try FileManager.default.createDirectory(at: secret, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isHidden = true
        try secret.setResourceValues(values)
        #expect(await !titles("~/").contains("Secret"))
        #expect(await titles("~/Se") == ["Secret"])
        settings.showsHiddenFiles = true
        #expect(await titles("~/").contains("Secret"))
    }

    @Test func sortOrderAndFoldersFirstFollowSettings() async throws {
        let fm = FileManager.default
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        // 링크(docs-link)는 날짜를 정할 수 없어(setAttributes 가 가리키는 곳을 바꾼다) 비교에서 뺀다
        for (index, name) in ["Tool.app", "b10.txt", "Empty", "b2.txt", "Documents"].enumerated() {
            try fm.setAttributes([.modificationDate: base.addingTimeInterval(Double(10 - index) * 60)], ofItemAtPath: tree.path(name))
        }
        settings.sortOrder = .modified
        settings.foldersFirst = false
        #expect(await titles("~/").filter { $0 != "docs-link" } == ["Tool.app", "b10.txt", "Empty", "b2.txt", "Documents"])
        settings.foldersFirst = true
        #expect(await titles("~/").filter { $0 != "docs-link" } == ["Empty", "Documents", "Tool.app", "b10.txt", "b2.txt"])
        settings.sortOrder = .name
        #expect(await titles("~/b") == ["b2.txt", "b10.txt"])
    }

    @Test func createdOrderReadsCreationDates() async throws {
        let base = Date(timeIntervalSince1970: 1_600_000_000)
        for (index, name) in ["b2.txt", "Tool.app", "b10.txt"].enumerated() {
            try FileManager.default.setAttributes([.creationDate: base.addingTimeInterval(Double(index) * 3600)], ofItemAtPath: tree.path(name))
        }
        settings.sortOrder = .created
        settings.foldersFirst = true
        let files = await titles("~/").filter { ["b2.txt", "Tool.app", "b10.txt"].contains($0) }
        #expect(files == ["b10.txt", "Tool.app", "b2.txt"], "최근에 만든 것부터")
    }

    @Test func itemsCarryPathAutocompleteAndFolderFlag() async throws {
        let items = await provider.search(QueryParser.parse("~/"), limit: 100)
        let documents = try #require(items.first { $0.title == "Documents" })
        #expect(documents.id == "file:" + tree.path("Documents"))
        #expect(documents.kind == .folder)
        #expect(documents.path == tree.path("Documents"))
        #expect(documents.payload[LauncherViewModel.autocompletePayloadKey] == "~/Documents/")
        #expect(documents.payload[FileBrowserPayload.folder] == "1")
        #expect(documents.subtitle == "~/Documents")

        let file = try #require(items.first { $0.title == "b2.txt" })
        #expect(file.kind == .textFile)
        #expect(file.payload[LauncherViewModel.autocompletePayloadKey] == "~/b2.txt")
        #expect(file.payload[FileBrowserPayload.folder] == nil)

        let app = try #require(items.first { $0.title == "Tool.app" })
        #expect(app.kind == .application, "앱 번들은 들어가지 않고 실행한다")
        #expect(app.payload[FileBrowserPayload.folder] == nil)

        // 절대 경로로 친 질의는 자동완성도 절대 경로
        let absolute = await provider.search(QueryParser.parse(tree.input()), limit: 100)
        #expect(absolute.first { $0.title == "Documents" }?.payload[LauncherViewModel.autocompletePayloadKey] == tree.input("Documents"))
    }

    /// 목록이 limit 을 넘으면 마지막 줄이 '항목 N개 더' 안내 (안내 줄까지 limit 줄)
    @Test func truncatedListEndsWithMoreHint() async throws {
        let result = await items("~/", limit: 3)
        #expect(result.map(\.title) == ["docs-link", "Documents", "항목 4개 더"])
        let more = try #require(result.last)
        #expect(more.id == FileBrowserProvider.hintIDPrefix + "more")
        #expect(more.payload[LauncherViewModel.invalidPayloadKey] == "1")
        #expect(await titles("~/", limit: 6).count == 6, "딱 맞으면 안내 없음")
    }

    /// 빈 화면은 없다: 읽지 못한 폴더, 빈 폴더, 맞는 항목 없음, 숨김만 있는 폴더는 안내 줄
    @Test func unreadableEmptyAndUnmatchedFoldersShowAHint() async throws {
        #expect(await hintKind("~/nope/") == "missing")
        #expect(await hintKind("~/b2.txt/") == "notFolder")
        #expect(await hintKind("~/Empty/") == "empty")
        #expect(await hintKind("~/zz") == "noMatch")
        try FileManager.default.createDirectory(at: tree.url("OnlyHidden"), withIntermediateDirectories: true)
        try Data().write(to: tree.url("OnlyHidden/.x"))
        #expect(await hintKind("~/OnlyHidden/") == "onlyHidden")

        let locked = tree.path("Locked")
        try FileManager.default.createDirectory(atPath: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        #expect(await hintKind("~/Locked/") == "unreadable")
    }

    @Test(arguments: ["abc", " ~/", "open ~/", "~me", "previous version.docx", "pre"])
    func otherQueriesReturnNothing(raw: String) async {
        settings.lastBrowsedInput = "~/Documents/"
        #expect(await titles(raw).isEmpty)
    }

    /// `previous` 는 등록 키워드가 아니라 보통 검색의 명령 줄 ("prev" 부터, 기록이 있을 때만)
    @Test func previousCommandRowAppearsForPreviousPrefixWithHistory() async throws {
        #expect(await items("previous").isEmpty, "기록이 없으면 없다")
        settings.lastBrowsedInput = "~/Documents/"
        for typed in ["previous", "Prev", "previ"] {
            let item = try #require(await items(typed).first, "\(typed)")
            #expect(item.id == FileBrowserProvider.previousItemID)
            #expect(item.payload[LauncherViewModel.autocompletePayloadKey] == "~/Documents/")
            #expect(item.payload[LauncherViewModel.invalidPayloadKey] == "1")
            #expect(item.path == tree.path("Documents"))
            #expect(item.matchKeys.contains("previous"))
        }
        #expect(QueryParser.parse("previous").mode == .default, "키워드 모드로 잡지 않는다")
    }

    // MARK: 읽기·캐시·취소

    @Test func readFolderReusesUnchangedSnapshotAndRereadsChangedFolder() throws {
        let first = try FileBrowserProvider.readFolder(tree.path("Documents")).get()
        #expect(first.entries.map(\.entry.name) == ["a.txt"])
        let reused = try FileBrowserProvider.readFolder(tree.path("Documents"), reusing: first).get()
        #expect(reused.readAt == first.readAt, "폴더가 그대로면 다시 읽지 않는다")
        try Data().write(to: tree.url("Documents/new.txt"))
        let reread = try FileBrowserProvider.readFolder(tree.path("Documents"), reusing: first).get()
        #expect(Set(reread.entries.map(\.entry.name)) == ["a.txt", "new.txt"])
        #expect(first.isLocalVolume)
    }

    @Test func cancelledReadStopsEarly() async {
        let path = tree.path("")
        let count = await Task.detached { () -> Int in
            withUnsafeCurrentTask { $0?.cancel() }
            return (try? FileBrowserProvider.readFolder(path).get())?.entries.count ?? -1
        }.value
        #expect(count == 0, "취소된 읽기는 항목을 더 읽지 않는다")
    }

    @Test func nonLocalVolumeItemsUseTypeSymbols() throws {
        let listed = FileBrowserProvider.ListedEntry(
            entry: DirectoryEntry(name: "a", isFolder: true), path: "/Volumes/NAS/a", contentType: nil, isApplication: false
        )
        let query = try #require(PathQuery.parse("/Volumes/NAS/"))
        #expect(FileBrowserProvider.makeItem(listed, query: query, home: "/Users/me", usesFileIcon: false).icon == .systemSymbol("folder"))
        #expect(FileBrowserProvider.makeItem(listed, query: query, home: "/Users/me").icon == .fileAtPath("/Volumes/NAS/a"))
    }

    @Test func settingsPersistUnderFileBrowserKeys() {
        settings.sortOrder = .created
        settings.foldersFirst = false
        settings.showsHiddenFiles = true
        settings.lastBrowsedInput = "/Users/"
        let reloaded = FileBrowserSettings(defaults: suite.defaults)
        #expect(reloaded.sortOrder == .created)
        #expect(!reloaded.foldersFirst)
        #expect(reloaded.showsHiddenFiles)
        #expect(reloaded.lastBrowsedInput == "/Users/")
        #expect(suite.defaults.string(forKey: "fileBrowser.sortOrder") == "created")

        // 탐색 입력이 아닌 값은 버린다
        suite.defaults.set("abc", forKey: "fileBrowser.lastBrowsedInput")
        #expect(FileBrowserSettings(defaults: suite.defaults).lastBrowsedInput == nil)
        // 새 설치의 기본값
        let fresh = FileBrowserSettings(defaults: TestSupport.makeDefaults("fresh").defaults)
        #expect(fresh.sortOrder == .name && fresh.foldersFirst && !fresh.showsHiddenFiles && fresh.lastBrowsedInput == nil)
    }

    @Test func settingsStoreSharesItsDefaultsWithFileBrowserSettings() {
        let store = SettingsStore(defaults: suite.defaults)
        store.fileBrowser.showsHiddenFiles = true
        #expect(suite.defaults.bool(forKey: "fileBrowser.showsHiddenFiles"))
        #expect(store.fileBrowser === store.fileBrowser)
    }
}

// MARK: - 코디네이터 경로

@Suite("SearchCoordinator 탐색·find·와일드카드")
@MainActor
final class FileBrowseCoordinatorTests {
    private let tree: BrowseTree
    private let directory: URL
    private let settings: SettingsStore
    private let other = FakeProvider(id: "other") { _ in [TestSupport.fileItem("other")] }
    private let coordinator: SearchCoordinator

    init() throws {
        tree = try BrowseTree()
        directory = try TestSupport.makeTemporaryDirectory()
        settings = TestSupport.makeSettings()
        settings.fileBrowser.homeDirectory = tree.path("")
        coordinator = SearchCoordinator(
            providers: [other, FileBrowserProvider(settings: settings.fileBrowser), WebSearchProvider(settings: settings)],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )
    }

    deinit {
        tree.remove()
        try? FileManager.default.removeItem(at: directory)
    }

    private func search(_ raw: String) async {
        coordinator.search(raw)
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 && coordinator.resultsAreCurrent }
    }

    @Test func pathQueryRunsOnlyBrowseProviderInItsOrder() async throws {
        await search("~/")
        #expect(coordinator.results.map(\.item.title) == ["docs-link", "Documents", "Empty", "b2.txt", "b10.txt", "Tool.app"])
        #expect(other.received.isEmpty, "다른 프로바이더는 돌지 않는다")
        // 탐색 항목은 키워드 항목처럼 학습 질의 없이 기록한다 (순서가 정렬 설정이라 질의별 래치가 무의미하다)
        let first = try #require(coordinator.results.first?.item)
        #expect(coordinator.learningQuery(for: first) == "")
    }

    @Test func emptyBrowseShowsHintInsteadOfFallback() async {
        await search("~/zzz")
        #expect(coordinator.results.map(\.id) == [FileBrowserProvider.hintIDPrefix + "noMatch"])
        #expect(!coordinator.isShowingFallback)
        // 보통 질의는 결과가 없으면 여전히 Fallback 이 있다
        other.respond = { _ in [] }
        await search("zzzqqq")
        #expect(coordinator.isShowingFallback)
    }

    @Test func findQueryMakesRevealTheDefaultAction() async throws {
        let registry = ActionRegistry.makeDefault()
        await search("find other")
        let found = try #require(coordinator.results.first?.item)
        #expect(found.payload[ActionRegistry.defaultActionPayloadKey] == RevealInFinderAction.actionID)
        #expect(registry.defaultAction(for: found)?.id == RevealInFinderAction.actionID)
        #expect(registry.actions(for: found).first?.id == RevealInFinderAction.actionID, "액션 목록 첫 줄도 ↩ 와 같다")

        await search("open other")
        let opened = try #require(coordinator.results.first?.item)
        #expect(opened.payload[ActionRegistry.defaultActionPayloadKey] == nil)
        #expect(registry.defaultAction(for: opened)?.id == "open")
    }

    @Test func revealIntentKeepsItemsOwnDefaultActionAndSkipsPathlessItems() {
        let own = SearchItem(id: "x", title: "x", kind: .file, path: "/tmp/x", payload: [ActionRegistry.defaultActionPayloadKey: "custom"])
        let pathless = SearchItem(id: "y", title: "y", kind: .other)
        let match = MatchResult(kind: .exact, score: 1, ranges: [], keyIndex: 0)
        let ranked = [RankedSearchItem(item: own, score: 1, match: match), RankedSearchItem(item: pathless, score: 1, match: match)]
        let applied = SearchCoordinator.applyingFileIntent(ranked, of: QueryParser.parse("find x"))
        #expect(applied.map { $0.item.payload[ActionRegistry.defaultActionPayloadKey] } == ["custom", nil])
        #expect(SearchCoordinator.applyingFileIntent(ranked, of: QueryParser.parse("open x")) == ranked)
    }

    /// `*` 를 뺀 글자로 점수를 매겨, 와일드카드에 맞는 이름이 이름 매칭으로 앞에 선다
    @Test func wildcardQueryScoresNamesWithoutStars() async {
        other.respond = { _ in [TestSupport.fileItem("a-other.txt"), TestSupport.fileItem("report.pdf")] }
        await search("open re*rt")
        #expect(coordinator.results.first?.item.title == "report.pdf")
        #expect(coordinator.results.first?.match.ranges.isEmpty == false)
    }
}

// MARK: - 뷰 모델 키

@Suite("런처 파일 탐색·버퍼 키")
@MainActor
final class FileBrowseKeyTests {
    private let tree: BrowseTree
    private let directory: URL
    private let settings: SettingsStore
    private let fast = FakeProvider(id: "fast") { _ in [] }
    private let viewModel: LauncherViewModel

    init() throws {
        tree = try BrowseTree()
        directory = try TestSupport.makeTemporaryDirectory()
        settings = TestSupport.makeSettings()
        // 뷰 모델과 프로바이더가 같은 홈을 본다 (`~` 표기 키 동작)
        settings.fileBrowser.homeDirectory = tree.path("")
        let coordinator = SearchCoordinator(
            providers: [fast, FileBrowserProvider(settings: settings.fileBrowser)],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )
        viewModel = LauncherViewModel(coordinator: coordinator, registry: .makeDefault(), settings: settings)
    }

    deinit {
        tree.remove()
        try? FileManager.default.removeItem(at: directory)
    }

    private func type(_ text: String, items: [SearchItem] = []) async {
        fast.respond = { _ in items }
        viewModel.setQuery(text)
        await settle()
    }

    /// 입력이 바뀌면(키 처리가 setQuery 를 부르면) 그 검색이 끝날 때까지 기다린다
    private func settle() async {
        await TestSupport.waitUntil("검색 완료") {
            viewModel.coordinator.pendingProviders == 0 && viewModel.coordinator.resultsAreCurrent
        }
    }

    private func select(title: String) throws {
        let index = try #require(viewModel.results.firstIndex { $0.item.title == title }, "\(title) 없음")
        viewModel.selectedIndex = index
    }

    /// 보통 결과(Spotlight 흉내): 모두 "abc" 로 맞는 제목, 경로는 트리 안
    private func item(_ title: String, _ relative: String?, kind: ItemKind, priority: Int) -> SearchItem {
        SearchItem(id: "t:" + title, title: title, kind: kind, path: relative.map(tree.path), kindPriority: priority)
    }

    // MARK: 탐색

    @Test func returnEntersBrowsedFolderButOpensFiles() async throws {
        await type(tree.input())
        #expect(viewModel.isBrowsing)
        try select(title: "Documents")
        #expect(viewModel.handle(.submit(.plain)).isHandled)
        #expect(viewModel.query == tree.input("Documents"))
        await settle()
        #expect(viewModel.results.map(\.item.title) == ["a.txt"])
        #expect(viewModel.handle(.submit(.plain)).performed?.actionID == "open")
        // ⌘↩ 는 폴더에서도 Finder 에서 보기 (들어가지 않는다)
        await type(tree.input())
        try select(title: "Documents")
        #expect(viewModel.handle(.submit(.command_)).performed?.actionID == RevealInFinderAction.actionID)
    }

    @Test func functionReturnBehavesLikeReturnOnBrowsedFolders() async throws {
        // 노트북의 fn+↩: fn 에 매인 액션이 없는 항목에서는 ↩ 와 같다 (폴더 안으로 들어간다, Finder 에서 열지 않는다)
        await type(tree.input())
        try select(title: "Documents")
        #expect(viewModel.handle(.submit(ActionTrigger(function: true))).isHandled)
        #expect(viewModel.query == tree.input("Documents"))
        // fn+⌘↩ 는 ⌘↩ (Finder 에서 보기)
        await type(tree.input())
        try select(title: "Documents")
        #expect(viewModel.handle(.submit(ActionTrigger(command: true, function: true))).performed?.actionID == RevealInFinderAction.actionID)
    }

    @Test func deleteBackwardGoesUpOnlyWhenFragmentIsEmpty() async {
        await type(tree.input("Documents"))
        #expect(viewModel.handle(.deleteBackward).isHandled)
        #expect(viewModel.query == tree.input())
        await type(tree.input("Documents") + "a")
        #expect(viewModel.handle(.deleteBackward).isIgnored, "조각이 있으면 필드가 한 글자 지운다")
        await type("/")
        #expect(viewModel.handle(.deleteBackward).isIgnored, "루트에서는 지운다")
        await type("~")
        #expect(viewModel.handle(.deleteBackward).isIgnored, "~ 만 친 상태는 지운다")
        await type("abc/", items: [TestSupport.fileItem("abc")])
        #expect(viewModel.handle(.deleteBackward).isIgnored, "탐색이 아니면 지운다")
    }

    @Test func commandUpGoesToParentOrFallsBackToFirstRow() async {
        await type(tree.input("Documents"))
        #expect(viewModel.handle(.browseParent).isHandled)
        #expect(viewModel.query == tree.input())
        await type("abc", items: [TestSupport.fileItem("abc1"), TestSupport.fileItem("abc2")])
        viewModel.selectedIndex = 1
        #expect(viewModel.handle(.browseParent).isHandled)
        #expect(viewModel.selectedIndex == 0, "탐색이 아니면 맨 위 줄")
        #expect(viewModel.query == "abc")
    }

    @Test func tabCompletesSelectedPath() async throws {
        await type(tree.path("") + "/Doc")
        try select(title: "Documents")
        #expect(viewModel.handle(.autocomplete).isHandled)
        #expect(viewModel.query == tree.input("Documents"))
        await settle()
        try select(title: "a.txt")
        #expect(viewModel.handle(.autocomplete).isHandled)
        #expect(viewModel.query == tree.path("Documents/a.txt"))
    }

    @Test func commandDownStartsBrowsingFromNormalResults() async throws {
        let results = [
            item("abc1", "Documents", kind: .folder, priority: 60),
            item("abc2", "Documents/a.txt", kind: .textFile, priority: 50),
            item("abc3", nil, kind: .command, priority: 90),
        ]
        await type("abc", items: results)
        try select(title: "abc1")
        #expect(viewModel.handle(.browseInto).isHandled)
        #expect(viewModel.query == "~/Documents/", "홈 안의 폴더는 ~ 표기")

        // 파일·앱·경로 없는 항목은 예전 ⌘↓ (맨 아래 줄)
        for title in ["abc2", "abc3"] {
            await type("abc", items: results)
            try select(title: title)
            #expect(viewModel.handle(.browseInto).isHandled)
            #expect(viewModel.query == "abc", "\(title)")
            #expect(viewModel.selectedIndex == 2, "\(title)")
        }
    }

    /// `~` 표기로 탐색할 때의 상위·⌫
    @Test func homeShorthandParentAndDeleteKeepNotation() async {
        await type("~/Documents/")
        #expect(viewModel.handle(.deleteBackward).isHandled)
        #expect(viewModel.query == "~/")
        await type("~/Documents/a")
        #expect(viewModel.handle(.browseParent).isHandled)
        #expect(viewModel.query == "~/")
        await type("~/")
        #expect(viewModel.handle(.deleteBackward).isHandled)
        #expect(viewModel.query == (tree.path("") as NSString).deletingLastPathComponent + "/", "홈의 상위는 절대 경로")
    }

    /// 탐색 중 → (⌃·fn 탭도 같은 명령) 는 그 항목의 파일 액션 목록이고, 목록의 ↩ 는 들어가지 않고 고른 액션을 실행한다
    @Test func rightArrowOnBrowsedFolderOpensFileActions() async throws {
        await type(tree.input())
        try select(title: "Documents")
        #expect(viewModel.handle(.openActions).isHandled)
        guard case .actions(let ranked, let list, _) = viewModel.mode else {
            Issue.record("액션 목록이 열리지 않았다")
            return
        }
        #expect(ranked.item.title == "Documents")
        #expect(list.first?.id == "open")
        #expect(list.contains { $0.id == RevealInFinderAction.actionID })
        #expect(viewModel.handle(.submit(.plain)).performed?.actionID == "open")
        #expect(viewModel.query == tree.input(), "폴더로 들어가지 않았다")
    }

    @Test func commandDownOnBrowsedFolderEntersAndOnBrowsedFileMovesToLast() async throws {
        await type(tree.input())
        try select(title: "Empty")
        #expect(viewModel.handle(.browseInto).isHandled)
        #expect(viewModel.query == tree.input("Empty"))
        await type(tree.input())
        try select(title: "b2.txt")
        #expect(viewModel.handle(.browseInto).isHandled)
        #expect(viewModel.query == tree.input(), "탐색 중의 파일은 이미 그 폴더 안")
        #expect(viewModel.selectedIndex == viewModel.results.count - 1)
    }

    /// 탐색하는 폴더가 바뀔 때마다 기록한다 (닫을 때가 아니라): 다른 질의로 넘어가 실행해도 남는다
    @Test func lastBrowsedFolderIsRecordedWhileBrowsingAndRestored() async {
        #expect(viewModel.handle(.browsePrevious).isHandled)
        #expect(viewModel.errorMessage != nil, "기록이 없으면 안내")
        await type(tree.input("Documents") + "a")
        #expect(settings.fileBrowser.lastBrowsedInput == tree.input("Documents"))
        await type("abc")
        #expect(settings.fileBrowser.lastBrowsedInput == tree.input("Documents"), "탐색이 아닌 질의는 지우지 않는다")
        viewModel.reset()
        #expect(viewModel.handle(.browsePrevious).isHandled)
        #expect(viewModel.query == tree.input("Documents"))
    }

    /// ⌫ 로 상위 폴더를 거쳐 입력을 지우고 나가도 마지막 탐색 폴더는 들어가 있던 폴더다. 상위 폴더에 머문 채 닫으면 그 폴더다.
    @Test func walkingUpWithDeleteDoesNotOverwriteLastBrowsedFolder() async {
        let documents = tree.input("Documents")
        await type(documents)
        #expect(settings.fileBrowser.lastBrowsedInput == documents)
        let parent = tree.input()
        await type(parent)
        #expect(settings.fileBrowser.lastBrowsedInput == documents, "조상 폴더로 올라가는 길은 기록하지 않는다")
        await type("safari")
        viewModel.reset()
        #expect(settings.fileBrowser.lastBrowsedInput == documents)

        // 조상 폴더에 머문 채 닫으면 그 폴더가 마지막 탐색 폴더
        await type(documents)
        await type(parent)
        viewModel.reset()
        #expect(settings.fileBrowser.lastBrowsedInput == parent)

        #expect(LauncherViewModel.isStrictAncestor("/", of: "/Users/x/", home: "/Users/x"))
        #expect(LauncherViewModel.isStrictAncestor("~/", of: "~/Projects/", home: "/Users/x"))
        #expect(!LauncherViewModel.isStrictAncestor("~/Projects/", of: "~/Projects/", home: "/Users/x"))
        #expect(!LauncherViewModel.isStrictAncestor("~/Pro/", of: "~/Projects/", home: "/Users/x"), "이름 접두는 조상이 아니다")
        #expect(!LauncherViewModel.isStrictAncestor("~/Projects/", of: "~/", home: "/Users/x"))
    }

    @Test func previousCommandFillsLastBrowsedFolderWithoutSwallowingSearch() async {
        settings.fileBrowser.lastBrowsedInput = tree.input("Documents")
        await type("previous")
        #expect(viewModel.results.first?.id == FileBrowserProvider.previousItemID)
        #expect(viewModel.handle(.submit(.plain)).isHandled)
        #expect(viewModel.query == tree.input("Documents"))
        // 낱말이 더 있으면 보통 검색이다 (키워드 모드가 아니다)
        await type("previous version", items: [TestSupport.fileItem("previous version.docx")])
        #expect(viewModel.coordinator.query.mode == .default)
        #expect(viewModel.results.map(\.item.title) == ["previous version.docx"])
    }

    // MARK: 버퍼

    @Test func bufferTogglesAddsAdvancesRemovesAndClears() async throws {
        await type("abc", items: ["abc1", "abc2", "abc3"].map { TestSupport.fileItem($0) })
        let first = try #require(viewModel.selectedResult?.item)
        #expect(viewModel.handle(.buffer(.toggle)).isHandled)
        #expect(viewModel.fileBuffer.contains(path: first.path))
        #expect(viewModel.selectedIndex == 0, "⌥↑ 는 선택을 옮기지 않는다")
        #expect(viewModel.handle(.buffer(.toggle)).isHandled)
        #expect(viewModel.fileBuffer.isEmpty, "다시 누르면 뺀다")

        for _ in 0..<4 { #expect(viewModel.handle(.buffer(.addAndAdvance)).isHandled) }
        #expect(viewModel.fileBuffer.entries.map(\.title) == ["abc1", "abc2", "abc3"], "마지막 줄에서 다시 눌러도 같은 항목은 한 번만")
        #expect(viewModel.selectedIndex == 2)

        #expect(viewModel.handle(.buffer(.removeLast)).isHandled)
        #expect(viewModel.fileBuffer.entries.map(\.title) == ["abc1", "abc2"])
        #expect(viewModel.handle(.buffer(.clear)).isHandled)
        #expect(viewModel.fileBuffer.isEmpty)
        // 빈 버퍼의 ⌥← ⌥→ ⌥⌫ 는 무시돼 필드가 단어 단위로 움직이고 지운다
        #expect(viewModel.handle(.buffer(.removeLast)).isIgnored)
        #expect(viewModel.handle(.buffer(.showActions)).isIgnored)
        #expect(viewModel.handle(.buffer(.clear)).isIgnored)
    }

    @Test func bufferKeepsAcrossQueriesAndClearsOnReset() async throws {
        await type("abc", items: [TestSupport.fileItem("abc1")])
        _ = viewModel.handle(.buffer(.toggle))
        await type(tree.input())
        try select(title: "b2.txt")
        _ = viewModel.handle(.buffer(.toggle))
        #expect(viewModel.fileBuffer.count == 2, "다른 질의·폴더에서 계속 모은다")
        viewModel.reset()
        #expect(viewModel.fileBuffer.isEmpty)
    }

    @Test func bufferIgnoresItemsWithoutPath() async {
        await type("abc", items: [SearchItem(id: "x", title: "abc", kind: .command)])
        #expect(viewModel.handle(.buffer(.toggle)).isIgnored)
        #expect(viewModel.handle(.buffer(.addAndAdvance)).isIgnored)
        #expect(viewModel.fileBuffer.isEmpty)
    }

    @Test func bufferActionsRunFileActionsOnEveryBufferedFile() async throws {
        await type(tree.input())
        try select(title: "b2.txt")
        _ = viewModel.handle(.buffer(.toggle))
        try select(title: "b10.txt")
        _ = viewModel.handle(.buffer(.toggle))

        #expect(viewModel.handle(.buffer(.showActions)).isHandled)
        guard case .actions(let ranked, let list, _) = viewModel.mode else {
            Issue.record("액션 목록이 열리지 않았다")
            return
        }
        #expect(FileBuffer.isBufferItem(ranked.item))
        #expect(ranked.item.title == "버퍼의 항목 2개")
        let ids = list.map(\.id)
        #expect(Array(ids.prefix(5)) == ["open", RevealInFinderAction.actionID, "copyPath", "terminal", "trash"])
        #expect(!ids.contains(LargeTypeAction.actionID), "파일 액션만")
        #expect(list.allSatisfy { $0.canHandle(ranked.item) })

        // ↩ 는 첫 액션(열기)을 버퍼의 두 파일에 (실행은 하지 않고 효과만 본다)
        let effect = viewModel.handle(.submit(.plain))
        guard case .perform(let action, let target) = effect, let buffered = action as? BufferedFileAction else {
            Issue.record("버퍼 액션 실행 효과가 아니다: \(effect)")
            return
        }
        #expect(FileBuffer.isBufferItem(target))
        #expect(buffered.base.id == "open")
        #expect(buffered.urls.map { $0.path(percentEncoded: false) } == [tree.path("b2.txt"), tree.path("b10.txt")])
        // 버퍼 항목은 경로가 없어 단일 파일 액션에는 걸리지 않는다
        #expect(!RevealInFinderAction().canHandle(target))
    }

    @Test func bufferedActionFailsWithUnavailableReasonInsteadOfRunning() async throws {
        let unavailable = UnavailableFileAction()
        let buffered = BufferedFileAction.wrap(unavailable, urls: [tree.url("b2.txt")])
        let bufferItem = FileBuffer().adding(TestSupport.fileItem("x")).item
        await #expect(throws: ActionError.self) { try await buffered.perform(bufferItem) }
        #expect(unavailable.performed == 0)
    }

    @Test func bufferedConversionsRunOnEveryFileAndBufferItemIsNotLearned() throws {
        let urls = [tree.url("b2.txt"), tree.url("b10.txt")]
        let bufferItem = FileBuffer().adding(TestSupport.fileItem("x")).item
        let progress = FakeProgressAction()
        let targets = try #require(LauncherController.progressTargets(for: BufferedFileAction.wrap(progress, urls: urls), item: bufferItem))
        #expect(targets.action === progress)
        #expect(targets.urls == urls)
        #expect(LauncherController.progressTargets(for: BufferedFileAction.wrap(OpenAction(), urls: urls), item: bufferItem) == nil, "진행 액션이 아니면 보통 실행")
        let file = TestSupport.fileItem("one")
        #expect(LauncherController.progressTargets(for: progress, item: file)?.urls == [URL(fileURLWithPath: "/tmp/toktok-tests/one")])
        #expect(!LauncherController.recordsUsage(of: bufferItem))
        #expect(LauncherController.recordsUsage(of: file))
    }

    @Test func bufferedMenuChildrenKeepTheBufferURLs() throws {
        let urls = [tree.url("b2.txt"), tree.url("b10.txt")]
        let group = FileActionGroup(id: "g", title: "묶음", symbol: "square", category: .tool, members: [UnavailableFileAction(), FakeProgressAction()])
        let menu = try #require(BufferedFileAction.wrap(group, urls: urls) as? any ItemActionMenu)
        let children = menu.childActions(for: FileBuffer().adding(TestSupport.fileItem("x")).item)
        #expect(children.map(\.id) == ["unavailable", "fakeProgress"])
        #expect(children.allSatisfy { ($0 as? BufferedFileAction)?.urls == urls })
    }

    @Test func bufferCommandsAreIgnoredOutsideResultList() async {
        await type("abc", items: [TestSupport.fileItem("abc1")])
        _ = viewModel.handle(.openActions)
        #expect(viewModel.mode.isActions)
        #expect(viewModel.handle(.buffer(.toggle)).isIgnored)
    }

    // MARK: 미리보기·안내 줄

    @Test func togglePreviewCommandBecomesEffect() {
        guard case .togglePreview = viewModel.handle(.togglePreview) else {
            Issue.record("미리보기 효과가 아니다")
            return
        }
    }

    @Test(arguments: [
        ("find ", "Finder에서 찾기…"),
        ("tags ", "태그로 찾기…"),
        ("open ", "파일 열기…"),
        (" ", "파일 열기…"),
    ])
    func fileModeHintNamesWhatReturnDoes(raw: String, title: String) async {
        await type(raw)
        #expect(viewModel.showsFileModeHint)
        #expect(viewModel.fileModeHint.title == title)
    }

    @Test func browsingFollowsTheQuery() async {
        await type("~/")
        #expect(viewModel.isBrowsing)
        await type(" ~/")
        #expect(!viewModel.isBrowsing, "파일 모드가 먼저")
        await type("abc")
        #expect(!viewModel.isBrowsing)
    }
}

/// 진행을 알리는 파일 액션 (변환 흉내, 실행하지 않는다)
@MainActor
private final class FakeProgressAction: ProgressReportingFileAction, ItemAction {
    let id = "fakeProgress"
    let title = "변환 흉내"
    let symbol = "arrow.triangle.2.circlepath"
    let shortcutHint: String? = nil
    let category = ActionCategory.convert

    func canHandle(_ urls: [URL]) -> Bool { true }
    func perform(_ urls: [URL], progress: ConversionProgress) async throws -> [URL] { [] }
}

/// 실행할 수 없는 파일 액션 (외부 도구 없음 흉내)
@MainActor
private final class UnavailableFileAction: FileAction {
    let id = "unavailable"
    let title = "없는 도구"
    let symbol = "xmark"
    let category = ActionCategory.tool
    private(set) var performed = 0

    func canHandle(_ urls: [URL]) -> Bool { true }
    func unavailableReason(for urls: [URL]) -> String? { "도구 필요" }
    func perform(_ urls: [URL]) async throws -> [URL] {
        performed += 1
        return []
    }
}

// MARK: - 키 매핑

@Suite("파일 탐색·버퍼 키 매핑")
@MainActor
struct FileBrowseKeyMappingTests {
    private func keyEvent(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode
        ))
    }

    @Test func optionArrowsAndDeleteBecomeBufferCommands() throws {
        // 화살표 키 이벤트에는 .function·.numericPad 가 함께 온다
        let arrowFlags: NSEvent.ModifierFlags = [.option, .function, .numericPad]
        #expect(LauncherPanel.bufferCommand(for: try keyEvent(126, arrowFlags)) == .buffer(.toggle))
        #expect(LauncherPanel.bufferCommand(for: try keyEvent(125, arrowFlags)) == .buffer(.addAndAdvance))
        #expect(LauncherPanel.bufferCommand(for: try keyEvent(123, arrowFlags)) == .buffer(.removeLast))
        #expect(LauncherPanel.bufferCommand(for: try keyEvent(124, arrowFlags)) == .buffer(.showActions))
        #expect(LauncherPanel.bufferCommand(for: try keyEvent(51, .option)) == .buffer(.clear))
        // ⌥ 만일 때만: ⇧⌥↑(선택 넓히기), ⌘⌥, 수정키 없음은 평소대로
        #expect(LauncherPanel.bufferCommand(for: try keyEvent(126, [.option, .shift, .function])) == nil)
        #expect(LauncherPanel.bufferCommand(for: try keyEvent(126, [.option, .command])) == nil)
        #expect(LauncherPanel.bufferCommand(for: try keyEvent(126, [.function, .numericPad])) == nil)
        #expect(LauncherPanel.bufferCommand(for: try keyEvent(0, .option)) == nil, "⌥A 는 글자")
    }

    /// sendEvent 의 가로채기 판정: keyDown 이고 입력기 조합 중이 아닐 때만
    @Test func interceptionSkipsComposingTextAndKeyUp() throws {
        let up = try keyEvent(126, [.option, .function, .numericPad])
        #expect(LauncherPanel.interceptedCommand(for: up, hasMarkedText: false) == .buffer(.toggle))
        #expect(LauncherPanel.interceptedCommand(for: up, hasMarkedText: true) == nil, "조합 중이면 입력기의 몫")
        let release = try #require(NSEvent.keyEvent(
            with: .keyUp, location: .zero, modifierFlags: [.option, .function], timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 126
        ))
        #expect(LauncherPanel.interceptedCommand(for: release, hasMarkedText: false) == nil)
    }

    /// 패널이 ⌥ 화살표를 처리기에 넘기고, 처리기가 받으면 이벤트를 삼킨다
    @Test func panelSendsBufferKeysToCommandHandler() throws {
        let panel = LauncherPanel(width: 400)
        var received: [LauncherCommand] = []
        panel.commandHandler = { command in
            received.append(command)
            return true
        }
        panel.sendEvent(try keyEvent(125, [.option, .function, .numericPad]))
        #expect(received == [.buffer(.addAndAdvance)])
    }

    @Test func browseKeyEquivalentsMapByKeyCode() {
        #expect(LauncherPanel.browseKeyEquivalent(keyCode: 44, flags: [.command, .option]) == .browsePrevious)
        #expect(LauncherPanel.browseKeyEquivalent(keyCode: 34, flags: [.command, .shift]) == .togglePreview)
        #expect(LauncherPanel.browseKeyEquivalent(keyCode: 44, flags: .command) == nil, "⌘/ 는 아니다")
        #expect(LauncherPanel.browseKeyEquivalent(keyCode: 34, flags: .command) == nil, "⌘I 는 아니다")
    }

    @Test func fieldMapsCommandArrowsToBrowsingAndHomeEndToRows() throws {
        var commands: [LauncherCommand] = []
        let field = LauncherTextField()
        let view = SearchFieldView(
            field: field, text: "", placeholder: "톡톡", palette: LauncherTextPalette(tone: nil, shadow: false),
            onTextChange: { _ in }, onCommand: { commands.append($0); return true }
        )
        let coordinator = view.makeCoordinator()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        field.frame = window.contentView?.bounds ?? .zero
        window.contentView?.addSubview(field)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.string = "~/Documents/"

        for selector in [
            #selector(NSResponder.moveToEndOfDocument(_:)), #selector(NSResponder.scrollToEndOfDocument(_:)),
            #selector(NSResponder.moveToBeginningOfDocument(_:)), #selector(NSResponder.scrollToBeginningOfDocument(_:)),
        ] {
            #expect(coordinator.control(field, textView: editor, doCommandBy: selector))
        }
        #expect(commands == [.browseInto, .moveToLast, .browseParent, .moveToFirst])

        // ⌫ 는 캐럿이 입력 끝일 때만 뷰 모델에 (가운데·선택 중에는 필드가 지운다)
        commands = []
        let deleteBackward = #selector(NSResponder.deleteBackward(_:))
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        #expect(!coordinator.control(field, textView: editor, doCommandBy: deleteBackward))
        editor.setSelectedRange(NSRange(location: 0, length: 2))
        #expect(!coordinator.control(field, textView: editor, doCommandBy: deleteBackward))
        #expect(commands.isEmpty)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        #expect(coordinator.control(field, textView: editor, doCommandBy: deleteBackward))
        #expect(commands == [.deleteBackward])
        window.orderOut(nil)
    }
}

// MARK: - 앱 검색 와일드카드

@Suite("앱 검색 와일드카드")
@MainActor
final class AppWildcardSearchTests {
    private let directory: URL

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        for name in ["Visual Studio Code.app", "Safari.app", "Calendar.app"] {
            try FileManager.default.createDirectory(at: directory.appending(path: name + "/Contents"), withIntermediateDirectories: true)
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func starSkipsUnknownPartsOfAppNames() async {
        let settings = TestSupport.makeSettings()
        settings.appScopes = [directory.path(percentEncoded: false)]
        let provider = AppIndexProvider(settings: settings)
        await provider.warmUp()
        func titles(_ raw: String) async -> [String] {
            await provider.search(QueryParser.parse(raw), limit: 10).map(\.title)
        }
        #expect(await titles("vis*code") == ["Visual Studio Code"])
        #expect(await titles("saf*").contains("Safari"))
        #expect(await titles("code*vis").isEmpty, "조각 순서가 다르면 아니다")
    }
}
