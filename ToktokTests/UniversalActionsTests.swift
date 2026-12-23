import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

// MARK: - 가짜

/// 실행할 수 없는 파일 액션 (외부 도구 없음 흉내). 실행 횟수를 센다.
@MainActor
private final class BlockedFileAction: FileAction, ItemAction {
    let id = "blocked"
    let title = "도구가 없는 변환"
    let symbol = "xmark"
    let shortcutHint: String? = nil
    let category = ActionCategory.convert
    private(set) var performed = 0

    func canHandle(_ urls: [URL]) -> Bool { !urls.isEmpty }
    func unavailableReason(for urls: [URL]) -> String? { "ffmpeg 가 필요합니다 (brew install ffmpeg)" }
    func perform(_ urls: [URL]) async throws -> [URL] {
        performed += 1
        return []
    }
}

/// 하위 목록을 테스트가 정할 때 돌려주는 비동기 묶음
@MainActor
private final class ManualAsyncMenu: AsyncItemActionMenu {
    let id = "manualMenu"
    let title = "최근 문서 흉내"
    let symbol = "clock"
    let shortcutHint: String? = "›"
    let emptyChildrenMessage = "비었습니다"
    private var waiting: CheckedContinuation<[any ItemAction], Never>?
    /// 돌려준 하위 목록 수. 뷰 모델의 로드 Task 는 이 함수가 돌아간 그 메인 액터 차례 안에서 결과를 처리하므로
    /// 이 수가 늘었으면 처리(또는 버리기)도 끝났다.
    private(set) var completedLoads = 0

    var isWaiting: Bool { waiting != nil }

    func canHandle(_ item: SearchItem) -> Bool { item.path != nil }
    func perform(_ item: SearchItem) async throws {}

    func loadChildActions(for item: SearchItem) async -> [any ItemAction] {
        let children = await withCheckedContinuation { waiting = $0 }
        completedLoads += 1
        return children
    }

    func finish(_ children: [any ItemAction]) {
        waiting?.resume(returning: children)
        waiting = nil
    }
}

/// 선택 읽기를 테스트가 정한 때에 끝내는 문
@MainActor
private final class SelectionGate {
    private var waiting: CheckedContinuation<String?, Never>?

    var isWaiting: Bool { waiting != nil }

    func wait() async -> String? {
        await withCheckedContinuation { waiting = $0 }
    }

    func open(with text: String?) {
        waiting?.resume(returning: text)
        waiting = nil
    }
}

/// 받은 항목을 기록하는 액션 (웹 검색 항목의 기본 액션 흉내, 브라우저를 열지 않는다)
@MainActor
private final class RecordingSearchAction: ItemAction {
    let id = "test.recordSearch"
    let title = "검색 기록"
    let symbol = "magnifyingglass"
    let shortcutHint: String? = nil
    private(set) var performed: [SearchItem] = []

    func canHandle(_ item: SearchItem) -> Bool { item.kind == .webSearch }
    func perform(_ item: SearchItem) async throws { performed.append(item) }
}

@MainActor
private final class FakeUniversalLauncher: UniversalActionsPresenting {
    var isVisible = false
    var currentQuery = ""
    private(set) var shown: [UniversalSelection] = []
    private(set) var hideCount = 0

    func hide() { hideCount += 1 }
    func showUniversalActions(_ selection: UniversalSelection) { shown.append(selection) }
}

// MARK: - 액션 목록 (흐리게·비동기 묶음)

@Suite("액션 목록: 실행할 수 없는 줄·비동기 묶음")
@MainActor
final class ActionListAvailabilityTests {
    private let directory: URL
    private let blocked = BlockedFileAction()
    private let menu = ManualAsyncMenu()
    private let fast = FakeProvider(id: "fast") { _ in [] }
    private let viewModel: LauncherViewModel
    private let file: SearchItem

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        let path = directory.appending(path: "clip.mov").path(percentEncoded: false)
        try Data("x".utf8).write(to: URL(fileURLWithPath: path))
        file = SearchItem(id: "file:" + path, title: "clip.mov", kind: .file, path: path)
        let registry = ActionRegistry()
        registry.register(OpenAction(), trigger: .plain)
        registry.register(blocked)
        registry.register(menu)
        let settings = TestSupport.makeSettings()
        let coordinator = SearchCoordinator(providers: [fast], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        viewModel = LauncherViewModel(coordinator: coordinator, registry: registry, settings: settings)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func openActions() async {
        fast.respond = { [file] _ in [file] }
        viewModel.setQuery("clip")
        await TestSupport.waitUntil("검색 완료") { viewModel.coordinator.pendingProviders == 0 && !viewModel.results.isEmpty }
        _ = viewModel.handle(.openActions)
    }

    private var list: [any ItemAction] {
        guard case .actions(_, let list, _) = viewModel.mode else { return [] }
        return list
    }

    /// 액션 목록 맨 위에서 그 줄까지 내린다
    private func select(_ id: String) throws {
        let index = try #require(list.firstIndex { $0.id == id })
        _ = viewModel.handle(.moveToFirst)
        for _ in 0..<index { _ = viewModel.handle(.moveDown) }
    }

    @Test func unavailableActionIsReportedAndShowsReasonInsteadOfRunning() async throws {
        await openActions()
        #expect(viewModel.actionUnavailableReasons == ["blocked": "ffmpeg 가 필요합니다 (brew install ffmpeg)"])
        #expect(viewModel.actionUnavailableReasons["open"] == nil)
        try select("blocked")
        #expect(viewModel.handle(.submit(.plain)).isHandled, "실행 효과가 아니다")
        #expect(viewModel.errorMessage == "ffmpeg 가 필요합니다 (brew install ffmpeg)")
        #expect(blocked.performed == 0)
        #expect(viewModel.mode.isActions, "목록은 그대로")
    }

    @Test func unavailableReasonCoversBufferedActions() {
        let urls = [URL(fileURLWithPath: file.path!)]
        let buffered = BufferedFileAction.wrap(blocked, urls: urls)
        let bufferItem = FileBuffer().adding(file).item
        #expect(LauncherViewModel.unavailableReason(of: buffered, for: bufferItem) == "ffmpeg 가 필요합니다 (brew install ffmpeg)")
        #expect(LauncherViewModel.unavailableReason(of: OpenAction(), for: file) == nil)
        #expect(LauncherViewModel.unavailableReason(of: LargeTypeAction(), for: file) == nil, "파일 액션이 아니면 없음")
    }

    @Test func asyncMenuShowsLoadingThenChildren() async throws {
        await openActions()
        try select("manualMenu")
        #expect(viewModel.handle(.submit(.plain)).isHandled)
        #expect(list.map(\.id) == ["notice.loading"])
        #expect(viewModel.handle(.submit(.plain)).isHandled, "안내 줄은 실행하지 않는다")
        await TestSupport.waitUntil("하위 목록 요청") { menu.isWaiting }
        menu.finish([OpenAction()])
        await TestSupport.waitUntil("하위 목록 표시") { list.first?.id == "open" }
        // ← 로 묶음 밖으로
        _ = viewModel.handle(.closeActions)
        #expect(list.contains { $0.id == "manualMenu" })
    }

    @Test func emptyAsyncMenuShowsNoticeAndLateResultsAreDropped() async throws {
        await openActions()
        try select("manualMenu")
        _ = viewModel.handle(.submit(.plain))
        await TestSupport.waitUntil("하위 목록 요청") { menu.isWaiting }
        menu.finish([])
        await TestSupport.waitUntil("빈 안내") { list.first?.id == "notice.empty" }
        #expect(list.first?.title == "비었습니다")

        // 불러오는 중에 묶음을 떠나면 늦게 온 결과는 버린다
        _ = viewModel.handle(.closeActions)
        try select("manualMenu")
        _ = viewModel.handle(.submit(.plain))
        await TestSupport.waitUntil("하위 목록 요청") { menu.isWaiting }
        let loadsBefore = menu.completedLoads
        _ = viewModel.handle(.closeActions)
        menu.finish([OpenAction()])
        await TestSupport.waitUntil("늦은 결과 처리") { menu.completedLoads == loadsBefore + 1 }
        #expect(list.contains { $0.id == "manualMenu" }, "윗 목록에 그대로 있다")
    }
}

// MARK: - Universal Actions

@Suite("Universal Actions")
@MainActor
final class UniversalActionsTests {
    private let directory: URL
    private let viewModel: LauncherViewModel

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        let settings = TestSupport.makeSettings()
        let coordinator = SearchCoordinator(
            providers: [WebSearchProvider(settings: settings)], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings
        )
        viewModel = LauncherViewModel(coordinator: coordinator, registry: .makeDefault(), settings: settings)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeFile(_ name: String) throws -> URL {
        let url = directory.appending(path: name)
        try Data(name.utf8).write(to: url)
        return url
    }

    // MARK: 설정·핫키

    @Test func hotkeyDefaultsToOptionCommandBackslashAndPersists() {
        let suite = TestSupport.makeDefaults("universal")
        defer { suite.cleanup() }
        let settings = UniversalActionsSettings(defaults: suite.defaults)
        #expect(settings.hotkey == UniversalActionsSettings.defaultHotkey)
        #expect(UniversalActionsSettings.defaultHotkey.keyCode == 42)
        #expect(UniversalActionsSettings.defaultHotkey.modifiers == [.option, .command])
        settings.hotkey = nil
        #expect(UniversalActionsSettings(defaults: suite.defaults).hotkey == nil, "끈 것이 남는다")
        let combo = HotkeyCombo(keyCode: 2, modifiers: [.control, .option])
        settings.hotkey = combo
        #expect(UniversalActionsSettings(defaults: suite.defaults).hotkey == combo)
    }

    @Test func pressTogglesTheLauncher() {
        #expect(ToktokHotkeys.universalActionsPressAction(isVisible: true, query: "x") == .hide)
        #expect(ToktokHotkeys.universalActionsPressAction(isVisible: false, query: "") == .open(query: nil))
        #expect(ToktokHotkeyKind.universalActions.name == "선택 항목 액션 핫키")
    }

    /// 가짜 registrar 와 별도 설정으로 (실제 전역 핫키는 등록하지 않는다): 켜기·끄기, 녹화 중 해제, 눌림 → 선택 읽기 → 런처
    @Test func hotkeyFollowsSettingsPausesWhileRecordingAndPresentsTheSelection() async {
        let suite = TestSupport.makeDefaults("universal-hotkey")
        defer { suite.cleanup() }
        let settings = UniversalActionsSettings(defaults: suite.defaults)
        let registrar = FakeHotkeyRegistrar()
        var suspensions: [Bool] = []
        let launcher = FakeUniversalLauncher()
        let presenter = UniversalActionsController(launcher: launcher, reader: reader(front: "x", text: "글"))
        let controller = GlobalHotkeyController(
            name: ToktokHotkeyKind.universalActions.name, source: .universalActionsHotkey, registrar: registrar,
            hotkey: { settings.hotkey }, pressAction: ToktokHotkeys.universalActionsPressAction,
            workflowPlan: { HotkeyPlan() }, retryWorkflowHotkeys: {}, suspendOtherHotkeys: { suspensions.append($0) }
        )
        controller.presenter = presenter
        controller.start()
        let combo = UniversalActionsSettings.defaultHotkey
        #expect(registrar.combos == [combo])
        #expect(controller.status == .registered(combo))

        // 눌림: 닫혀 있으면 선택을 읽어 런처에, 열려 있으면 닫는다
        registrar.press(combo)
        await presenter.pendingRead?.value
        #expect(launcher.shown == [.text("글")])
        launcher.isVisible = true
        registrar.press(combo)
        #expect(launcher.hideCount == 1)
        #expect(launcher.shown.count == 1)

        settings.hotkey = nil
        await TestSupport.waitUntil("끄면 해제") { registrar.combos.isEmpty }
        #expect(controller.status == .off)
        let other = HotkeyCombo(keyCode: 2, modifiers: [.control, .option])
        settings.hotkey = other
        await TestSupport.waitUntil("새 조합으로 등록") { registrar.combos == [other] }

        controller.setRecording(true)
        #expect(suspensions == [true], "녹화하는 동안 다른 톡톡 핫키도 푼다")
        await TestSupport.waitUntil("녹화 중 해제") { registrar.combos.isEmpty }
        #expect(controller.status == .suspended)
        controller.setRecording(false)
        await TestSupport.waitUntil("녹화가 끝나면 다시") { registrar.combos == [other] }
        controller.stop()
        #expect(registrar.combos.isEmpty)
    }

    /// 다른 핫키 칸의 겹침 경고에 이 핫키가 들어가고, 자기 칸에는 들어가지 않는다 (공용 설정은 읽기만 한다)
    @Test func activeCombosIncludeTheUniversalActionsHotkeyForOtherFields() {
        let name = ToktokHotkeyKind.universalActions.name
        let expected = UniversalActionsSettings.shared.hotkey.map { [$0] } ?? []
        #expect(ToktokHotkeys.activeCombos(excluding: .launcher).filter { $0.name == name }.map(\.combo) == expected)
        #expect(ToktokHotkeys.activeCombos(excluding: .clipboardViewer).filter { $0.name == name }.map(\.combo) == expected)
        #expect(!ToktokHotkeys.activeCombos(excluding: .universalActions).contains { $0.name == name })
    }

    /// 톡톡의 Carbon 서명은 모두 다르다 (핫키 ID 가 겹쳐도 서로의 눌림을 받지 않게)
    @Test func everyToktokCarbonSignatureIsDistinct() {
        let signatures: [OSType] = [
            CarbonHotkeyRegistrar.workflowSignature,        // TOKH
            CarbonHotkeyRegistrar.clipboardSignature,       // TOKC
            CarbonHotkeyRegistrar.launcherSignature,        // TOKL
            CarbonHotkeyRegistrar.snippetViewerSignature,   // TOKS
            CarbonHotkeyRegistrar.musicSignature,           // TOKM
            CarbonHotkeyRegistrar.universalActionsSignature, // TOKU
        ]
        #expect(Set(signatures).count == signatures.count)
        #expect(CarbonHotkeyRegistrar.universalActionsSignature == 0x544F_4B55)
    }

    // MARK: 선택 읽기

    private func reader(front: String?, finder: FinderSelectionResult = .paths([]), text: String? = nil) -> UniversalSelectionReader {
        UniversalSelectionReader(frontmostBundleID: { front }, finderSelection: { finder }, selectedText: { text })
    }

    @Test func readerUsesFinderSelectionWhenFinderIsInFront() async {
        let finder = UniversalSelectionReader.finderBundleID
        #expect(await reader(front: finder, finder: .paths(["/a", "/b"])).read() == .files([URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b")]))
        #expect(await reader(front: finder, finder: .paths([]), text: "무시").read() == .nothing(UniversalSelectionReader.finderEmptyMessage))
        #expect(await reader(front: finder, finder: .denied).read() == .nothing(FinderAutomation.permissionMessage))
        #expect(await reader(front: finder, finder: .timedOut).read() == .nothing(FinderAutomation.timeoutMessage))
        if case .nothing(let message) = await reader(front: finder, finder: .failed("x")).read() {
            #expect(message.contains("x"))
        } else {
            Issue.record("실패는 안내 문구")
        }
    }

    @Test func readerUsesSelectedTextElsewhere() async {
        #expect(await reader(front: "com.apple.Safari", text: "고른 글").read() == .text("고른 글"))
        #expect(await reader(front: "com.apple.Safari", text: "  \n").read() == .nothing(UniversalSelectionReader.noSelectionMessage))
        #expect(await reader(front: nil, text: nil).read() == .nothing(UniversalSelectionReader.noSelectionMessage))
    }

    @Test func lateSelectionIsDroppedWhenTheLauncherWasOpenedMeanwhile() async {
        let gate = SelectionGate()
        let launcher = FakeUniversalLauncher()
        let controller = UniversalActionsController(launcher: launcher, reader: UniversalSelectionReader(
            frontmostBundleID: { "x" }, finderSelection: { .paths([]) }, selectedText: { await gate.wait() }
        ))

        // 닫힌 채 읽기 시작 → 그 사이 사용자가 다른 경로(더블 탭)로 런처를 열었다 → 그 입력을 덮지 않는다
        controller.show(source: .universalActionsHotkey, query: nil)
        await TestSupport.waitUntil("선택 읽기 시작") { gate.isWaiting }
        launcher.isVisible = true
        gate.open(with: "늦은 글")
        await controller.pendingRead?.value
        #expect(launcher.shown.isEmpty)

        // 열린 채 시작한 읽기는 그대로 보인다
        controller.show(source: .universalActionsHotkey, query: nil)
        await TestSupport.waitUntil("다시 읽기 시작") { gate.isWaiting }
        gate.open(with: "글")
        await controller.pendingRead?.value
        #expect(launcher.shown == [.text("글")])
    }

    @Test func controllerReadsSelectionThenPresents() async {
        let launcher = FakeUniversalLauncher()
        let controller = UniversalActionsController(launcher: launcher, reader: reader(front: "x", text: "글"))
        controller.show(source: .launcherHotkey, query: nil)
        await controller.pendingRead?.value
        #expect(launcher.shown == [.text("글")])
        launcher.isVisible = true
        #expect(controller.isVisible)
        controller.hide()
        #expect(launcher.hideCount == 1)
    }

    // MARK: 런처 진입

    @Test func oneFileOpensItsActionList() throws {
        let url = try makeFile("보고서.txt")
        viewModel.showUniversalActions(.files([url]))
        guard case .actions(let ranked, let list, _) = viewModel.mode else {
            Issue.record("액션 목록이 아니다")
            return
        }
        #expect(ranked.item.path == url.path(percentEncoded: false))
        #expect(ranked.item.kind == .textFile)
        #expect(list.first?.id == "open")
        #expect(list.contains { $0.id == RevealInFinderAction.actionID })
    }

    @Test func severalFilesUseTheFileBuffer() throws {
        let urls = [try makeFile("a.txt"), try makeFile("b.txt")]
        viewModel.showUniversalActions(.files(urls))
        #expect(viewModel.fileBuffer.count == 2)
        guard case .actions(let ranked, let list, _) = viewModel.mode else {
            Issue.record("버퍼 액션 목록이 아니다")
            return
        }
        #expect(FileBuffer.isBufferItem(ranked.item))
        #expect(list.allSatisfy { $0 is BufferedFileAction })
    }

    @Test func textOpensCopyURLAndWebSearchActions() throws {
        viewModel.showUniversalActions(.text("https://example.com/a"))
        guard case .actions(let ranked, let list, _) = viewModel.mode else {
            Issue.record("글자 액션 목록이 아니다")
            return
        }
        #expect(UniversalTextActions.isTextItem(ranked.item))
        let ids = list.map(\.id)
        #expect(ids.first == "universal.copyText")
        #expect(ids.contains(OpenURLAction().id), "URL 이면 열기")
        #expect(ids.contains { $0.hasPrefix("universal.web.") }, "Fallback 웹 검색")
        #expect(ids.contains(LargeTypeAction.actionID))
        #expect(Set(ids).count == ids.count, "겹치는 줄 없음")
    }

    @Test func nothingShowsTheMessage() {
        viewModel.showUniversalActions(.nothing("고른 것이 없습니다"))
        #expect(viewModel.errorMessage == "고른 것이 없습니다")
        #expect(!viewModel.mode.isActions)
    }

    @Test func longTextKeepsFullCopyButShortTitleAndNoWebSearchOrURL() {
        let board = NSPasteboard(name: .init("toktok-tests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let limit = UniversalTextActions.searchableCharacterLimit
        #expect(limit == 2_000)
        #expect(UniversalTextActions.titleCharacterLimit == 200)
        let long = String(repeating: "가", count: limit + 1)
        let item = UniversalTextActions.item(for: long)
        #expect(item.title.count == UniversalTextActions.titleCharacterLimit, "제목은 앞 200자")
        #expect(item.payload[UniversalTextActions.textPayloadKey] == long, "복사는 전체")
        #expect(item.payload[LargeTypePayload.text] == long, "큰 글자도 전체")

        let search = SearchItem(id: "web:test", title: "테스트 검색", kind: .webSearch)
        let registry = ActionRegistry()
        #expect(UniversalTextActions.actions(for: item, registry: registry, webSearches: [search], pasteboard: board).map(\.id) == ["universal.copyText"],
                "긴 글자에는 웹 검색 줄이 없다")
        let short = UniversalTextActions.item(for: String(repeating: "가", count: limit))
        #expect(UniversalTextActions.actions(for: short, registry: registry, webSearches: [search], pasteboard: board).map(\.id)
                == ["universal.copyText", "universal.web.web:test"])

        // URL 감지도 짧은 글자만
        let longURL = "https://example.com/" + String(repeating: "a", count: limit)
        #expect(UniversalTextActions.item(for: longURL).payload[WebSearchPayload.url] == nil)
        #expect(UniversalTextActions.item(for: "https://example.com/a").payload[WebSearchPayload.url] == "https://example.com/a")
        #expect(UniversalTextActions.isSearchable(String(repeating: "a", count: limit)))
        #expect(!UniversalTextActions.isSearchable(String(repeating: "a", count: limit + 1)))
    }

    @Test func webSearchRowRunsTheSearchItemsDefaultAction() async throws {
        let search = SearchItem(id: "web:test", title: "테스트 검색에서 “글” 검색", kind: .webSearch)
        let registry = ActionRegistry()
        let recorder = RecordingSearchAction()
        registry.register(recorder, trigger: .plain)
        let row = WebSearchShortcutAction(search: search, registry: registry)
        let text = UniversalTextActions.item(for: "글")

        #expect(row.canHandle(text))
        #expect(!row.canHandle(search), "고른 글자 항목에만")
        #expect(row.id == "universal.web.web:test")
        #expect(row.title == search.title)
        try await row.perform(text)
        #expect(recorder.performed.map(\.id) == [search.id], "고른 글자 항목이 아니라 검색 항목으로 실행한다")

        // 검색 항목의 기본 액션이 없으면 알린다
        let orphan = WebSearchShortcutAction(search: search, registry: ActionRegistry())
        await #expect(throws: ActionError.self) { try await orphan.perform(text) }
    }

    @Test func copySelectedTextWritesToThePasteboard() async throws {
        let board = NSPasteboard(name: .init("toktok-tests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let item = UniversalTextActions.item(for: "줄 하나\n줄 둘")
        #expect(item.title == "줄 하나 줄 둘", "제목은 한 줄")
        let copy = CopySelectedTextAction(pasteboard: board)
        #expect(copy.canHandle(item))
        #expect(!copy.canHandle(TestSupport.fileItem("x")))
        try await copy.perform(item)
        #expect(board.string(forType: .string) == "줄 하나\n줄 둘")
    }
}
