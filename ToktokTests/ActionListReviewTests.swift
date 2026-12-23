import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 실행할 수 없는 이유를 테스트가 바꾸는 파일 액션 (도구 설치·설정 변경 흉내)
@MainActor
private final class SwitchableFileAction: FileAction, ItemAction {
    let id = "switchable"
    let title = "도구가 있어야 하는 변환"
    let symbol = "wand.and.stars"
    let shortcutHint: String? = nil
    var reason: String? = "도구가 없습니다"

    func canHandle(_ urls: [URL]) -> Bool { !urls.isEmpty }
    func unavailableReason(for urls: [URL]) -> String? { reason }
    func perform(_ urls: [URL]) async throws -> [URL] { [] }
}

/// 리뷰 A1UA 의 리드 몫: 이유 캐시 무효화(1), Universal 목록 닫기(31), 통계 분류(10), 학습 제외(11), 최근 문서 시간 초과·이름 겹침(28·30), 설정 검색어(29)
@Suite("리뷰 A1UA: 액션 목록·Universal Actions")
@MainActor
final class ActionListReviewTests {
    private let directory: URL
    private let switchable = SwitchableFileAction()
    private let fast = FakeProvider(id: "fast") { _ in [] }
    private let viewModel: LauncherViewModel
    private let file: SearchItem
    private let fileURL: URL

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        fileURL = directory.appending(path: "clip.mov")
        try Data("x".utf8).write(to: fileURL)
        let path = fileURL.path(percentEncoded: false)
        file = SearchItem(id: "file:" + path, title: "clip.mov", kind: .file, path: path)
        let registry = ActionRegistry()
        registry.register(OpenAction(), trigger: .plain)
        registry.register(switchable)
        registry.register(FileActionGroup(id: "group", title: "묶음", symbol: "square", category: .tool, members: [switchable, OpenAction()]))
        let settings = TestSupport.makeSettings()
        let coordinator = SearchCoordinator(providers: [fast], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        viewModel = LauncherViewModel(coordinator: coordinator, registry: registry, settings: settings)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func searchFile() async {
        fast.respond = { [file] _ in [file] }
        viewModel.setQuery("clip")
        await TestSupport.waitUntil("검색 완료") { viewModel.coordinator.pendingProviders == 0 && !viewModel.results.isEmpty }
    }

    private var listIDs: [String] {
        guard case .actions(_, let list, _) = viewModel.mode else { return [] }
        return list.map(\.id)
    }

    private func select(_ id: String) throws {
        let index = try #require(listIDs.firstIndex(of: id))
        _ = viewModel.handle(.moveToFirst)
        for _ in 0..<index { _ = viewModel.handle(.moveDown) }
    }

    // MARK: 1 — 이유 캐시

    @Test func reopeningTheListPicksUpChangedAvailability() async throws {
        await searchFile()
        _ = viewModel.handle(.openActions)
        #expect(viewModel.actionUnavailableReasons["switchable"] == "도구가 없습니다")
        switchable.reason = nil   // 도구를 설치했다
        #expect(viewModel.actionUnavailableReasons["switchable"] == "도구가 없습니다", "같은 목록 안에서는 다시 계산하지 않는다")
        _ = viewModel.handle(.closeActions)
        _ = viewModel.handle(.openActions)
        #expect(viewModel.actionUnavailableReasons["switchable"] == nil, "다시 열면 반영된다")

        // 묶음에 들어가고 나올 때도 새로 계산한다
        switchable.reason = "다시 없습니다"
        try select("group")
        _ = viewModel.handle(.submit(.plain))
        #expect(viewModel.actionUnavailableReasons["switchable"] == "다시 없습니다")
        _ = viewModel.handle(.closeActions)
        #expect(viewModel.actionUnavailableReasons["switchable"] == "다시 없습니다")
        viewModel.reset()
        #expect(viewModel.actionUnavailableReasons.isEmpty)
    }

    // MARK: 31 — Universal 목록의 ←·Esc

    @Test func universalListClosesThePanelFromItsFirstLevel() throws {
        viewModel.showUniversalActions(.files([fileURL]))
        #expect(viewModel.mode.isActions)
        #expect(viewModel.actionListDismissLabel == "⎋ 닫기")
        #expect(viewModel.handle(.closeActions).isHide)
        #expect(viewModel.handle(.cancel).isHide)

        // 묶음 안에서는 한 단 위로, 다시 첫 단계면 닫기
        try select("group")
        _ = viewModel.handle(.submit(.plain))
        #expect(viewModel.actionListDismissLabel == "← 결과")
        #expect(viewModel.handle(.closeActions).isHandled)
        #expect(viewModel.actionListDismissLabel == "⎋ 닫기")
    }

    @Test func listsOpenedFromResultsStillGoBackToResults() async {
        viewModel.showUniversalActions(.files([fileURL]))
        await searchFile()
        #expect(!viewModel.actionListClosesPanel, "입력이 바뀌면 끈다")
        _ = viewModel.handle(.openActions)
        #expect(viewModel.actionListDismissLabel == "← 결과")
        #expect(viewModel.handle(.cancel).isHandled)
        #expect(!viewModel.mode.isActions)
    }

    // MARK: 10, 11 — 통계·학습

    @Test func universalActionsHaveTheirOwnStatisticsAndTextIsNotLearned() {
        #expect(LauncherController.Invocation.universalActionsHotkey.usageCategory == .panelUniversalActionsHotkey)
        #expect(UsageCategory.panelUniversalActionsHotkey.rawValue == "panel.universalActionsHotkey")
        #expect(!LauncherController.recordsUsage(of: UniversalTextActions.item(for: "고른 글")))
        #expect(LauncherController.recordsUsage(of: file))
    }

    // MARK: 28, 30 — 최근 문서

    @Test func recentDocumentsTimeoutShowsANoticeInsteadOfEmpty() async throws {
        let app = directory.appending(path: "Viewer.app/Contents")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleDocumentTypes": [["LSItemContentTypes": ["public.movie"]]]]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appending(path: "Info.plist"))
        let appPath = directory.appending(path: "Viewer.app").path(percentEncoded: false)
        let appItem = SearchItem(id: "app:" + appPath, title: "Viewer", kind: .application, path: appPath)

        let timedOut = RecentDocumentsAction(recentDocuments: { _, _ in RecentDocumentsFound(urls: [], isIncomplete: true) }, open: { _, _ in })
        let notice = await timedOut.loadChildActions(for: appItem)
        #expect(notice.map(\.title) == [RecentDocumentsAction.incompleteMessage])
        #expect(notice.first is ActionListNotice)

        let empty = RecentDocumentsAction(recentDocuments: { _, _ in [] }, open: { _, _ in })
        #expect(await empty.loadChildActions(for: appItem).isEmpty, "다 읽고 없으면 빈 목록 (뷰 모델이 '없습니다' 안내)")
    }

    @Test func duplicateDocumentNamesGetTheirParentFolder() throws {
        let a = directory.appending(path: "a/README.md")
        let b = directory.appending(path: "b/README.md")
        let c = directory.appending(path: "notes.txt")
        #expect(RecentDocumentsAction.distinctTitles(for: [a, b, c]) == ["README.md — a", "README.md — b", "notes.txt"])
        let row = OpenRecentDocumentAction(document: a, application: fileURL, title: "README.md — a", open: { _, _ in })
        #expect(row.title == "README.md — a")
        #expect(row.helpText == a.path, "마우스를 올리면 전체 경로")
    }

    // MARK: 29 — 설정 검색어

    @Test func triggerSectionFindsTheSelectionHotkey() {
        let keywords = SettingsSection.trigger.keywords
        #expect(keywords.contains("선택 항목 액션 핫키"))
        #expect(keywords.contains("universal actions"))
        #expect(SettingsSection.trigger.summary.contains("선택 항목 액션 핫키"))
    }
}
