import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// WorkflowProvider: 켜진 워크플로의 키워드를 SearchCoordinator 에 등록하고, 입력 객체 종류별로 결과 항목을 만든다.
/// 실제 SearchCoordinator · LauncherViewModel · ActionRegistry 로 끝까지 확인한다 (스크립트 필터는 실제 bash 를 띄운다).
@Suite("WorkflowProvider")
@MainActor
final class WorkflowProviderTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let provider: WorkflowProvider
    private let coordinator: SearchCoordinator
    private let settings: SettingsStore
    private let echo: InstalledWorkflow
    private let keyword: InstalledWorkflow
    private let list: InstalledWorkflow
    private let extras: InstalledWorkflow
    private let output: URL

    init() throws {
        let env = try WorkflowTestEnvironment()
        try env.write(WorkflowFixtures.echo(env))
        try env.write(WorkflowFixtures.keyword(env))
        try env.write(WorkflowFixtures.list(env))
        try env.write(WorkflowFixtures.extras(env), to: .toktok)
        let store = env.makeStore()
        let echo = try #require(store.workflow(id: "alfred:\(WorkflowFixtures.echoDir)"))
        let keyword = try #require(store.workflow(id: "alfred:\(WorkflowFixtures.keywordDir)"))
        let list = try #require(store.workflow(id: "alfred:\(WorkflowFixtures.listDir)"))
        let extras = try #require(store.workflow(id: "toktok:\(WorkflowFixtures.extrasDir)"))
        for workflow in [echo, keyword, list, extras] {
            store.setEnabled(true, for: workflow)
        }
        let output = env.outputFile("extras.txt")
        store.setVariable("OUT", value: output.path, for: extras)

        let settings = TestSupport.makeSettings()
        // 키워드 접두 안내 줄의 학습 횟수는 앱의 실제 사용 기록이 아니라 빈 값으로
        let provider = WorkflowProvider(store: store, usageCount: { _ in 0 }, dependencies: .live(bridge: WorkflowLauncherBridge()))
        self.env = env
        self.store = store
        self.provider = provider
        self.settings = settings
        self.echo = echo
        self.keyword = keyword
        self.list = list
        self.extras = extras
        self.output = output
        coordinator = SearchCoordinator(providers: [provider], usageStore: TestSupport.makeUsageStore(in: env.root), settings: settings)
    }

    deinit {
        env.cleanup()
    }

    /// 검색을 시작하고 모든 프로바이더가 끝날 때까지 기다린다 (스크립트 필터는 50–200 ms)
    @discardableResult
    private func search(_ text: String) async -> [SearchItem] {
        coordinator.search(text)
        await TestSupport.waitUntil(timeout: .seconds(5), "\"\(text)\" 검색 완료") { coordinator.pendingProviders == 0 }
        return coordinator.results.map(\.item)
    }

    private func makeViewModel() -> (LauncherViewModel, ActionRegistry) {
        let registry = ActionRegistry.makeDefault()
        WorkflowActions.register(in: registry, engine: WorkflowEngine(store: store))
        return (LauncherViewModel(coordinator: coordinator, registry: registry, settings: settings), registry)
    }

    private func setQueryAndWait(_ viewModel: LauncherViewModel, _ text: String) async {
        viewModel.setQuery(text)
        await TestSupport.waitUntil(timeout: .seconds(5), "\"\(text)\" 검색 완료") { coordinator.pendingProviders == 0 }
    }

    private func itemID(_ workflow: InstalledWorkflow, _ object: String, _ uid: String) -> String {
        "wf:\(workflow.id):\(object):\(uid)"
    }

    // MARK: - 키워드 등록

    @Test func enabledKeywordsAreRegistered() {
        let expected: Set<String> = ["ech", "rem", "lst", "bad", "nonjson", "quiet", "need", "flt"]
        #expect(provider.keywords == expected)
        #expect(coordinator.allKeywords.isSuperset(of: expected))
        #expect(provider.minimumQueryLength(for: .keyword("ech")) == 0)
        #expect(provider.minimumQueryLength(for: .default) == 2, "키워드 접두 안내 줄은 두 글자부터")
        #expect(provider.respondsOutsideKeywordMode)
        #expect(provider.searchesBareKeywordAsPlainQuery)
    }

    @Test func disabledWorkflowHasNoKeywordAndNoResults() async {
        store.setEnabled(false, for: list)
        #expect(!coordinator.allKeywords.contains("lst"))

        let items = await search("lst b")
        #expect(coordinator.query.mode == .default)
        #expect(items.isEmpty)

        // 키워드 모드로 직접 불러도 바인딩이 없다
        let direct = await provider.search(ParsedQuery(raw: "lst b", mode: .keyword("lst"), text: "b"), limit: 40)
        #expect(direct.isEmpty)
    }

    /// 기본 검색은 키워드 접두 안내 줄만 낸다 ("hello" 로 시작하는 키워드는 없다). 파일 모드는 아무것도 내지 않는다.
    @Test func nonKeywordQueriesAreIgnored() async {
        let direct = await provider.search(ParsedQuery(raw: "hello", mode: .default, text: "hello"), limit: 40)
        #expect(direct.isEmpty)
        let files = await provider.search(ParsedQuery(raw: " ec", mode: .files, text: "ec"), limit: 40)
        #expect(files.isEmpty, "파일 모드에서는 안내 줄도 없다")
    }

    // MARK: - Script Filter

    @Test func scriptFilterItemsCarryWorkflowPayload() async throws {
        let items = await search("ech hi")
        #expect(coordinator.query.mode == .keyword("ech"))
        #expect(coordinator.query.text == "hi")
        #expect(items.map(\.title) == ["hello hi", "invalid"])
        #expect(items.map(\.id) == [itemID(echo, "sf", "a"), itemID(echo, "sf", "item1")])

        let first = try #require(items.first)
        #expect(first.kind == .other)
        #expect(first.subtitle == nil)
        #expect(first.payload[WorkflowPayload.workflowID] == echo.id)
        #expect(first.payload[WorkflowPayload.objectUID] == "sf")
        #expect(first.payload[WorkflowPayload.arg] == "hi")
        #expect(first.payload[WorkflowPayload.args] == #"["hi"]"#)
        #expect(WorkflowPayload.decodeList(first.payload[WorkflowPayload.args]) == ["hi"])
        #expect(first.payload[WorkflowPayload.valid] == "1")
        #expect(first.payload[WorkflowPayload.invalid] == nil)
        #expect(first.payload[WorkflowPayload.itemUID] == "a")
        #expect(first.payload[WorkflowPayload.autocomplete] == "ech done")
        #expect(first.payload[WorkflowPayload.mods] == #"{"cmd":{"arg":["cmd-hi"],"subtitle":"cmd"},"ctrl":{"arg":["ctrl-hi"],"subtitle":"ctrl"}}"#)
        #expect(first.payload[ActionRegistry.defaultActionPayloadKey] == WorkflowRunAction.actionID)
        if case .imageData = first.icon {} else {
            Issue.record("워크플로 icon.png 를 아이콘으로 써야 한다: \(first.icon)")
        }

        let invalid = items[1]
        #expect(invalid.payload[WorkflowPayload.valid] == "0")
        #expect(invalid.payload[WorkflowPayload.invalid] == "1")
        #expect(invalid.payload[WorkflowPayload.autocomplete] == "ech auto")
        #expect(invalid.payload[WorkflowPayload.arg] == "")
        #expect(invalid.payload[WorkflowPayload.args] == "[]")
        #expect(invalid.payload[WorkflowPayload.itemUID] == nil)
        #expect(invalid.payload[WorkflowPayload.mods] == nil)
    }

    @Test func optionalArgumentScriptFilterRunsWithEmptyQuery() async {
        let items = await search("ech")
        #expect(coordinator.query.mode == .keyword("ech"))
        #expect(items.map(\.title) == ["hello ", "invalid"])
    }

    @Test func requiredArgumentScriptFilterShowsPlaceholderWithoutRunning() async throws {
        let items = await search("need")
        let placeholder = try #require(items.first)
        #expect(items.count == 1)
        #expect(placeholder.title == "Need input")
        #expect(placeholder.subtitle == "이어서 입력하세요")
        #expect(placeholder.id == itemID(extras, "need", "placeholder"))
        #expect(placeholder.payload[WorkflowPayload.invalid] == "1")
        #expect(placeholder.payload[WorkflowPayload.autocomplete] == "need ", "↩/Tab 이 공백을 넣어 인자 입력으로 넘어간다")
        #expect(placeholder.payload[WorkflowPayload.hint] == nil)
    }

    @Test func failingScriptFilterShowsErrorItem() async throws {
        let items = await search("bad x")
        let error = try #require(items.first)
        #expect(items.count == 1)
        #expect(error.title == "워크플로 스크립트 오류 (exit 2)")
        #expect(error.subtitle == "nope")
        #expect(error.payload[WorkflowPayload.invalid] == "1")
        #expect(error.icon == .systemSymbol("exclamationmark.triangle"))
    }

    @Test func nonJSONOutputShowsErrorItem() async throws {
        let items = await search("nonjson x")
        #expect(items.map(\.title) == ["워크플로 출력을 읽을 수 없습니다"])
        #expect(items.first?.payload[WorkflowPayload.invalid] == "1")
    }

    @Test func emptyOutputYieldsNoItems() async {
        let items = await search("quiet x")
        #expect(items.isEmpty)
    }

    @Test func alfredFiltersResultsRunsScriptOnceAndFiltersLocally() async {
        #expect(await search("flt b").map(\.title) == ["Beta"])
        #expect(await search("flt g").map(\.title) == ["Gamma"])
        #expect(await search("flt").map(\.title) == ["Alpha", "Beta", "Gamma"])
        #expect(env.lines(of: output) == ["run"], "캐시된 결과를 거른다 (스크립트는 한 번만)")
    }

    // MARK: - Keyword

    @Test func keywordInputWithoutRequiredArgumentIsPlaceholder() async throws {
        let items = await search("rem")
        #expect(coordinator.query.mode == .keyword("rem"))
        let item = try #require(items.first)
        #expect(items.count == 1)
        // 입력이 없으면 제목의 {query} 를 치환하지 않는다
        #expect(item.title == "Add {query}")
        #expect(item.subtitle == "sub")
        #expect(item.id == itemID(keyword, "kw", "keyword"))
        #expect(item.payload[WorkflowPayload.invalid] == "1")
        #expect(item.payload[WorkflowPayload.valid] == "0")
        #expect(item.payload[WorkflowPayload.autocomplete] == "rem ", "↩/Tab 이 \"rem \" 을 채워 인자 입력으로")
    }

    @Test func keywordInputSubstitutesQuery() async throws {
        let items = await search("rem buy milk")
        let item = try #require(items.first)
        #expect(items.count == 1)
        #expect(item.title == "Add buy milk")
        #expect(item.subtitle == "sub")
        #expect(item.id == itemID(keyword, "kw", "keyword"))
        #expect(item.payload[WorkflowPayload.valid] == "1")
        #expect(item.payload[WorkflowPayload.invalid] == nil)
        #expect(item.payload[WorkflowPayload.arg] == "buy milk")
        #expect(item.payload[WorkflowPayload.args] == #"["buy milk"]"#)
        #expect(item.payload[WorkflowPayload.objectUID] == "kw")
        #expect(item.payload[ActionRegistry.defaultActionPayloadKey] == WorkflowRunAction.actionID)
    }

    // MARK: - List Filter

    @Test func listFilterRequiresArgumentAndFiltersInFixedOrder() async throws {
        let placeholder = await search("lst")
        #expect(placeholder.map(\.title) == ["Pick a dessert"])
        #expect(placeholder.first?.subtitle == "Type to filter")
        #expect(placeholder.first?.payload[WorkflowPayload.invalid] == "1")
        #expect(placeholder.first?.payload[WorkflowPayload.autocomplete] == "lst ")

        let items = await search("lst b")
        #expect(items.map(\.title) == ["Blueberry muffin", "Banana bread"], "fixedorder: 목록 순서 그대로")
        #expect(items.map { $0.payload[WorkflowPayload.arg] } == ["blue", "banana"])
        #expect(items.map(\.id) == [itemID(list, "lf", "bb"), itemID(list, "lf", "list1")])
        #expect(items.map(\.subtitle) == [nil, "yellow"])
        #expect(items.allSatisfy { $0.payload[WorkflowPayload.valid] == "1" })

        #expect(await search("lst zzz").isEmpty)
    }

    // MARK: - LauncherViewModel (Tab 자동완성, 무효 항목의 ↩)

    @Test func tabFillsAutocompleteOfSelectedItem() async {
        let (viewModel, _) = makeViewModel()
        await setQueryAndWait(viewModel, "ech hi")
        #expect(viewModel.results.map(\.item.title) == ["hello hi", "invalid"])

        #expect(viewModel.handle(.autocomplete).isHandled)
        #expect(viewModel.query == "ech done")
        await TestSupport.waitUntil(timeout: .seconds(5), "자동완성 검색") { coordinator.pendingProviders == 0 }
        #expect(viewModel.results.map(\.item.title) == ["hello done", "invalid"])

        // 이미 자동완성 문자열과 같으면 ↓ 처럼 다음 줄로
        #expect(viewModel.handle(.autocomplete).isHandled)
        #expect(viewModel.query == "ech done")
        #expect(viewModel.selectedIndex == 1)
    }

    /// ⌃↩ 웹 검색(설정 기본 켬)이 워크플로의 ⌃ 연결·mods.ctrl 을 덮지 않는다. ⌃ 경로가 없는 워크플로 항목은 전처럼 안내만 한다 (웹으로 나가지 않는다).
    @Test func controlReturnPrefersWorkflowCtrlPathOverWebSearch() async throws {
        let registry = ActionRegistry.makeDefault()
        WorkflowActions.register(in: registry, engine: WorkflowEngine(store: store))
        let withWeb = SearchCoordinator(
            providers: [provider, WebSearchProvider(settings: settings)],
            usageStore: TestSupport.makeUsageStore(in: env.root), settings: settings
        )
        let viewModel = LauncherViewModel(coordinator: withWeb, registry: registry, settings: settings)
        #expect(settings.controlReturnWebSearch)

        viewModel.setQuery("ech hi")
        await TestSupport.waitUntil(timeout: .seconds(5), "\"ech hi\" 검색 완료") { withWeb.pendingProviders == 0 }
        #expect(viewModel.selectedResult?.id == itemID(echo, "sf", "a"))
        _ = viewModel.handle(.modifiersChanged(.control_))
        #expect(viewModel.selectedRowHint == RowHint(subtitle: "워크플로 실행 · ctrl", shortcut: "⌃↩"))
        _ = viewModel.handle(.modifiersChanged(.plain))
        #expect(viewModel.handle(.submit(.control_)).performed?.actionID == "workflow.run.ctrl")

        viewModel.setQuery("lst b")
        await TestSupport.waitUntil(timeout: .seconds(5), "\"lst b\" 검색 완료") { withWeb.pendingProviders == 0 }
        let effect = viewModel.handle(.submit(.control_))
        #expect(effect.performed == nil)
        #expect(viewModel.errorMessage == "⌃↩ 에 연결된 동작이 없습니다.")
    }

    /// autocomplete 가 없는 항목의 Tab 은 (Alfred 의 ⇥ 처럼) 선택 항목의 제목을 검색창에 채운다. 키워드는 남는다.
    @Test func tabWithoutAutocompleteFillsTitleKeepingKeyword() async {
        let (viewModel, _) = makeViewModel()
        await setQueryAndWait(viewModel, "lst b")
        #expect(viewModel.selectedIndex == 0)
        let title = viewModel.results.first?.item.title ?? ""
        #expect(!title.isEmpty)

        #expect(viewModel.handle(.autocomplete).isHandled)
        #expect(viewModel.query == "lst " + title)
    }

    @Test func returnOnInvalidItemFillsAutocompleteInsteadOfRunning() async {
        let (viewModel, _) = makeViewModel()
        await setQueryAndWait(viewModel, "ech hi")
        _ = viewModel.handle(.moveDown)
        #expect(viewModel.selectedResult?.item.title == "invalid")

        let effect = viewModel.handle(.submit(.plain))
        #expect(effect.isHandled)
        #expect(effect.performed == nil)
        #expect(viewModel.query == "ech auto")
        #expect(viewModel.errorMessage == nil)
        await TestSupport.waitUntil(timeout: .seconds(5), "자동완성 검색") { coordinator.pendingProviders == 0 }
    }

    /// 키워드만 친 상태의 안내 줄: ↩ 는 실행하지 않고 "rem " 을 채워 인자 입력으로 넘어간다. 이미 "rem " 이면 ↩ 는 아무 일도 하지 않는다.
    @Test func returnOnPlaceholderFillsKeywordAndSpace() async {
        let (viewModel, _) = makeViewModel()
        await setQueryAndWait(viewModel, "rem")
        let effect = viewModel.handle(.submit(.plain))
        #expect(effect.isHandled)
        #expect(effect.performed == nil)
        #expect(viewModel.query == "rem ")
        #expect(viewModel.errorMessage == nil)
        await TestSupport.waitUntil(timeout: .seconds(5), "\"rem \" 검색") { coordinator.pendingProviders == 0 }
        #expect(viewModel.results.map(\.item.id) == [itemID(keyword, "kw", "keyword")])

        let again = viewModel.handle(.submit(.plain))
        #expect(again.isHandled)
        #expect(again.performed == nil)
        #expect(viewModel.query == "rem ")
        // Tab 도 같은 문자열이면 ↓ 처럼 (줄이 하나라 제자리)
        #expect(viewModel.handle(.autocomplete).isHandled)
        #expect(viewModel.query == "rem ")
        #expect(coordinator.usageLedgerForTesting.stats(for: itemID(keyword, "kw", "keyword")) == nil, "안내 줄의 자동완성은 학습에 남기지 않는다")
    }

    @Test func returnOnValidItemPerformsWorkflowRun() async {
        let (viewModel, _) = makeViewModel()
        await setQueryAndWait(viewModel, "rem buy milk")
        let effect = viewModel.handle(.submit(.plain))
        // 실행(perform)은 컨트롤러가 맡는다. 여기서는 어떤 액션이 골라지는지만 본다.
        #expect(effect.performed?.actionID == WorkflowRunAction.actionID)
        #expect(effect.performed?.itemID == itemID(keyword, "kw", "keyword"))
    }

    // MARK: - 액션 레지스트리

    @Test func workflowItemsUseWorkflowActions() async throws {
        let (_, registry) = makeViewModel()
        let echoItems = await search("ech hi")
        let valid = try #require(echoItems.first)
        #expect(registry.defaultAction(for: valid)?.id == "workflow.run")
        #expect(registry.triggeredAction(for: valid, trigger: .command_)?.id == "workflow.run.cmd", "항목에 cmd mod 와 ⌘ 연결이 있다")
        #expect(registry.triggeredAction(for: valid, trigger: .option_) == nil)
        #expect(registry.action(for: valid, trigger: ActionTrigger(control: true))?.id == "workflow.run.ctrl", "ctrl mod 와 ⌃ 연결이 있다")
        #expect(registry.action(for: valid, trigger: ActionTrigger(shift: true))?.id == "workflow.run", "없는 조합은 기본 액션")
        #expect(registry.actions(for: valid).map(\.id).filter { $0.hasPrefix("workflow.") } == ["workflow.run", "workflow.run.cmd", "workflow.run.ctrl", "workflow.copy"])
        // → 액션 목록: ↩ 기본 액션이 첫 줄, 큰 글자(공용 LargeTypeAction 하나)는 맨 끝
        let ids = registry.actions(for: valid).map(\.id)
        #expect(ids.first == "workflow.run")
        #expect(ids.last == LargeTypeAction.actionID)
        #expect(ids.filter { $0 == LargeTypeAction.actionID || $0 == "workflow.largetype" }.count == 1)

        let keywordItems = await search("rem buy milk")
        let plain = try #require(keywordItems.first)
        #expect(registry.defaultAction(for: plain)?.id == "workflow.run")
        #expect(registry.triggeredAction(for: plain, trigger: .command_) == nil, "cmd mod 도 ⌘ 연결도 없다")
        #expect(registry.triggeredAction(for: plain, trigger: ActionTrigger(shift: true)) == nil)
    }

    @Test func largeTypeTextIsLargeTypeFieldThenArgThenTitle() async throws {
        // 스크립트 필터 항목: text.largetype 이 없으면 arg
        let echoItems = await search("ech hi")
        #expect(LargeTypeAction.text(for: try #require(echoItems.first)) == "hi")
        #expect(echoItems[1].payload[LargeTypePayload.text] == "invalid", "arg 가 비면 제목")

        // 키워드 항목: arg
        let keywordItems = await search("rem buy milk")
        #expect(LargeTypeAction.text(for: try #require(keywordItems.first)) == "buy milk")

        // 목록 필터 항목: arg
        let listItems = await search("lst b")
        #expect(listItems.map { $0.payload[LargeTypePayload.text] } == ["blue", "banana"])
    }

    @Test func invalidItemIsNotRunByPlainReturn() async throws {
        let (_, registry) = makeViewModel()
        let items = await search("ech hi")
        let invalid = items[1]
        let run = try #require(registry.actions.first { $0.id == WorkflowRunAction.actionID })
        #expect(!run.canHandle(invalid))
    }

    @Test func modifierWithoutPathDoesNotFallBackToPlainRun() async throws {
        let (viewModel, _) = makeViewModel()
        await setQueryAndWait(viewModel, "ech hi")
        #expect(viewModel.selectedResult?.id == itemID(echo, "sf", "a"))
        // ⌘ 는 mods 와 연결이 있어 실행된다
        #expect(viewModel.handle(.submit(.command_)).performed?.actionID == "workflow.run.cmd")
        // ⌥ 는 연결도 mods 도 없다: ↩ 기본 실행으로 떨어지지 않고 안내만 한다
        let effect = viewModel.handle(.submit(.option_))
        #expect(effect.isHandled)
        #expect(effect.performed == nil)
        #expect(viewModel.errorMessage == "⌥↩ 에 연결된 동작이 없습니다.")
    }

    @Test func invalidItemIgnoresModifierReturnToo() async throws {
        let (viewModel, _) = makeViewModel()
        await setQueryAndWait(viewModel, "ech hi")
        _ = viewModel.handle(.moveDown)
        #expect(viewModel.selectedResult?.item.payload[LauncherViewModel.invalidPayloadKey] == "1")
        let effect = viewModel.handle(.submit(.command_))
        #expect(effect.isHandled)
        #expect(effect.performed == nil, "무효 항목은 ⌘↩ 로도 대체 액션(복사)이 실행되지 않는다")
        #expect(viewModel.query == "ech hi", "자동완성 채우기는 ↩ 에서만")
    }

    @Test func largeTypeUsesLargeTypeTextOrArg() async throws {
        let items = await search("ech hi")
        let valid = try #require(items.first)
        // text.largetype 이 없으면 arg (Alfred 의 ⌘L 기본 동작)
        #expect(valid.payload[LargeTypePayload.text] == "hi")
        #expect(LargeTypeAction.text(for: valid) == "hi")
        let (viewModel, _) = makeViewModel()
        await setQueryAndWait(viewModel, "ech hi")
        let effect = viewModel.handle(.largeType)
        #expect(effect.performed?.actionID == LargeTypeAction.actionID)
        #expect(effect.performed?.itemID == valid.id)
    }

    @Test func modifierHoldHintShowsModsSubtitle() async throws {
        let (viewModel, _) = makeViewModel()
        await setQueryAndWait(viewModel, "ech hi")
        _ = viewModel.handle(.modifiersChanged(.command_))
        let hint = try #require(viewModel.selectedRowHint)
        #expect(hint.shortcut == "⌘↩")
        #expect(hint.subtitle.contains("cmd"), "mods.cmd.subtitle 이 힌트에 보인다: \(hint.subtitle)")
        #expect(!hint.subtitle.contains("⌘↩"), "단축키는 오른쪽 칸에만 한 번")
    }

    // MARK: - File Filter 질의

    @Test func fileFilterPredicateSplitsWordsAndAddsTypes() {
        let input = AlfredFileFilterInput(
            keyword: "ct",
            fields: [AlfredFileFilterField(field: "kMDItemDisplayName", value: "{query}", splitsWords: true, matchesWords: true)],
            types: ["com.apple.addressbook.person"]
        )
        let predicate = WorkflowFileSearch.predicate(for: input, query: "홍 길동")
        #expect(predicate.contains(#"kMDItemDisplayName == "홍*"cdw"#))
        #expect(predicate.contains(#"kMDItemDisplayName == "길동*"cdw"#))
        #expect(predicate.contains(#"kMDItemContentType == "com.apple.addressbook.person""#))
        #expect(predicate == #"((kMDItemDisplayName == "홍*"cdw && kMDItemDisplayName == "길동*"cdw)) && (kMDItemContentType == "com.apple.addressbook.person")"#)
    }

    @Test func fileFilterPredicateDefaultsAndOptions() {
        // 필드가 없으면 표시 이름 또는 파일 이름
        let defaults = WorkflowFileSearch.predicate(for: AlfredFileFilterInput(keyword: "f"), query: "rep")
        #expect(defaults == #"((kMDItemDisplayName == "rep*"cdw) || (kMDItemFSName == "rep*"cdw))"#)

        // 단어 시작이 아니면 *…*, 쪼개지 않으면 질의 전체, 부정, 따옴표 이스케이프, +UTI 는 트리 검색
        let input = AlfredFileFilterInput(
            keyword: "f",
            fields: [
                AlfredFileFilterField(field: "kMDItemFSName", value: "{query}", splitsWords: false, matchesWords: false),
                AlfredFileFilterField(field: "kMDItemKind", value: "Folder", splitsWords: true, matchesWords: true, isNegated: true),
            ],
            types: ["+public.image", "public.plain-text"]
        )
        let predicate = WorkflowFileSearch.predicate(for: input, query: #"a "b"#)
        // 고정값 필드(값에 {query} 가 없음)는 질의 필드와 OR 가 아니라 따로 AND 조건이다 (workflows-6)
        #expect(predicate == #"((kMDItemFSName == "*a \"b*"cd)) && !(kMDItemKind == "Folder*"cdw) && (kMDItemContentTypeTree == "public.image" || kMDItemContentType == "public.plain-text")"#)
    }

    // MARK: - payload 인코딩

    @Test func payloadJSONHelpers() {
        #expect(WorkflowPayload.encode(["b": "2", "a": "1"]) == #"{"a":"1","b":"2"}"#)
        #expect(WorkflowPayload.encode(["x", "y"]) == #"["x","y"]"#)
        #expect(WorkflowPayload.encode("not a container") == "")
        #expect(WorkflowPayload.decodeDictionary(#"{"a":"1"}"#) == ["a": "1"])
        #expect(WorkflowPayload.decodeDictionary(nil).isEmpty)
        #expect(WorkflowPayload.decodeDictionary("garbage").isEmpty)
        #expect(WorkflowPayload.decodeList(#"["x","y"]"#) == ["x", "y"])
        #expect(WorkflowPayload.decodeList("garbage") == nil)
        #expect(WorkflowPayload.decodeList(nil) == nil)
        #expect(WorkflowPayload.autocomplete == LauncherViewModel.autocompletePayloadKey)
        #expect(WorkflowPayload.invalid == LauncherViewModel.invalidPayloadKey)
    }
}
