import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 기본 검색의 워크플로 키워드 접두 안내 줄 (백로그 workflows-3): 키워드 일부('remi', 'batt')만 쳐도 그 글자로 시작하는 입력 객체가
/// 안내 줄로 뜨고, ↩/Tab 이 "키워드 " 를 채운다 (인자 없는 Keyword 는 ↩ 로 바로 실행). 키워드를 정확히 친 'na' 아래에도 nae·naf … 가 보인다.
/// 실제 WorkflowStore · SearchCoordinator · LauncherViewModel 로 확인한다. 학습 횟수는 주입한다 (앱의 실제 사용 기록을 읽지 않는다).
@Suite("WorkflowKeywordHints")
@MainActor
final class WorkflowKeywordHintTests {
    /// 주입하는 학습 횟수 (항목 ID → 횟수)
    final class UsageCounts {
        var counts: [String: Int] = [:]
    }

    static let remindDir = "user.workflow.HINT-REMIND"
    static let toolsDir = "user.workflow.HINT-TOOLS"
    static let batteryDir = "user.workflow.HINT-BATTERY"
    static let naverDir = "user.workflow.HINT-NAVER"
    static let daumDir = "user.workflow.HINT-DAUM"
    static let reservedDir = "user.workflow.HINT-RESERVED"
    /// Alpha Naver 의 세 글자 키워드 (모두 인자 필수 Keyword 입력). "na" 자신과 다섯 글자 "naiii" 가 따로 있다.
    static let naverShortKeywords = ["nab", "nac", "nad", "nae", "naf", "nag", "nah"]

    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let usage = UsageCounts()
    private let provider: WorkflowProvider
    private let settings: SettingsStore
    private let coordinator: SearchCoordinator
    private let remind: InstalledWorkflow
    private let tools: InstalledWorkflow
    private let battery: InstalledWorkflow
    private let naver: InstalledWorkflow
    private let daum: InstalledWorkflow
    private let reserved: InstalledWorkflow

    init() throws {
        let env = try WorkflowTestEnvironment()
        try env.write(Self.remindFixture(env))
        try env.write(Self.toolsFixture(env))
        try env.write(Self.batteryFixture(env))
        try env.write(Self.naverFixture(env))
        try env.write(Self.daumFixture(env), to: .toktok)
        try env.write(Self.reservedFixture(env))
        let store = env.makeStore()
        func installed(_ id: String) throws -> InstalledWorkflow { try #require(store.workflow(id: id)) }
        remind = try installed("alfred:\(Self.remindDir)")
        tools = try installed("alfred:\(Self.toolsDir)")
        battery = try installed("alfred:\(Self.batteryDir)")
        naver = try installed("alfred:\(Self.naverDir)")
        daum = try installed("toktok:\(Self.daumDir)")
        reserved = try installed("alfred:\(Self.reservedDir)")
        for workflow in [remind, tools, battery, naver, daum, reserved] {
            store.setEnabled(true, for: workflow)
        }
        let usage = self.usage
        provider = WorkflowProvider(store: store, usageCount: { usage.counts[$0] ?? 0 }, dependencies: .live(bridge: WorkflowLauncherBridge()))
        settings = TestSupport.makeSettings()
        coordinator = SearchCoordinator(providers: [provider], usageStore: TestSupport.makeUsageStore(in: env.root), settings: settings)
        self.env = env
        self.store = store
    }

    deinit {
        env.cleanup()
    }

    // MARK: - 픽스처

    /// 객체 config 의 키 몇 개를 바꾼다 (withspace, runningsubtext …)
    private static func with(_ object: [String: Any], _ changes: [String: Any]) -> [String: Any] {
        var object = object
        var config = object["config"] as? [String: Any] ?? [:]
        for (key, value) in changes { config[key] = value }
        object["config"] = config
        return object
    }

    private static func remindFixture(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        WorkflowFixture(dirName: remindDir, info: WorkflowPlist.workflow(
            bundleID: env.bundleID("hint-remind"),
            name: "Reminders",
            objects: [WorkflowPlist.keyword("kw", keyword: "remind", argument: 0, text: "Remind me {query}", subtext: "Set a reminder")]
        ))
    }

    /// 인자 없는 Keyword(lockn), 공백 없이 붙는 인자 선택 Keyword(wsx), 키워드가 사용자 설정 변수인 스크립트 필터({var:kw} → varkey), 목록 필터(dess), 파일 필터(fnd)
    private static func toolsFixture(_ env: WorkflowTestEnvironment) throws -> WorkflowFixture {
        WorkflowFixture(dirName: toolsDir, info: WorkflowPlist.workflow(
            bundleID: env.bundleID("hint-tools"),
            name: "Tools",
            objects: [
                WorkflowPlist.keyword("lk", keyword: "lockn", argument: 2, text: "Lock now", subtext: ""),
                with(WorkflowPlist.keyword("ws", keyword: "wsx", argument: 1, text: "No space", subtext: "ns"), ["withspace": false]),
                with(WorkflowPlist.scriptFilter("vk", keyword: "{var:kw}", argument: 1, script: "echo '{\"items\":[]}'", title: "Var {query}", subtext: ""),
                     ["runningsubtext": "Loading"]),
                try WorkflowPlist.listFilter("ds", keyword: "dess", argument: 0, title: "Pick a dessert", subtext: "", items: [["title": "Pie", "arg": "pie"]], fixedOrder: true),
                WorkflowPlist.object("ff", "alfred.workflow.input.filefilter", [
                    "keyword": "fnd", "withspace": true, "argumenttype": 0, "title": "Find files", "subtext": "in Documents",
                    "fields": [[String: Any]](), "scopes": [String](), "types": [String](),
                ]),
            ],
            userConfiguration: [WorkflowPlist.textField("kw", default: "varkey")]
        ), files: ["lk.png": WorkflowFixtures.iconPNG]) // lockn 객체에만 아이콘. 워크플로 icon.png 는 없다.
    }

    /// 인자 없는 스크립트 필터, 제목·부제 없음 (안내 줄 제목은 워크플로 이름)
    private static func batteryFixture(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        WorkflowFixture(dirName: batteryDir, info: WorkflowPlist.workflow(
            bundleID: env.bundleID("hint-battery"),
            name: "Battery",
            objects: [WorkflowPlist.scriptFilter("sf", keyword: "battery", argument: 2, script: #"printf '%s' '{"items":[{"title":"Full"}]}'"#, title: "", subtext: "")]
        ))
    }

    private static func naverFixture(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        let keywords = ["na"] + naverShortKeywords + ["naiii"]
        return WorkflowFixture(dirName: naverDir, info: WorkflowPlist.workflow(
            bundleID: env.bundleID("hint-naver"),
            name: "Alpha Naver",
            objects: keywords.map { WorkflowPlist.keyword($0, keyword: $0, argument: 0, text: "Naver \($0) {query}", subtext: "") }
        ))
    }

    /// 다른 워크플로의 세 글자 키워드 "naa": 글자순으로는 앞이지만 워크플로 이름(Beta)순으로 Alpha Naver 의 세 글자 키워드 뒤
    private static func daumFixture(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        WorkflowFixture(dirName: daumDir, info: WorkflowPlist.workflow(
            bundleID: env.bundleID("hint-daum"),
            name: "Beta Daum",
            objects: [WorkflowPlist.keyword("naa", keyword: "naa", argument: 0, text: "Daum {query}", subtext: "daum search")]
        ))
    }

    /// 예약어(open/find/in)와 같은 키워드, 공백 든 키워드, 예약어로 시작하지만 다른 키워드(findx), withspace 가 꺼진 예약어 키워드(open, r5)
    private static func reservedFixture(_ env: WorkflowTestEnvironment) -> WorkflowFixture {
        WorkflowFixture(dirName: reservedDir, info: WorkflowPlist.workflow(
            bundleID: env.bundleID("hint-reserved"),
            name: "Reserved",
            objects: ["find", "open", "in", "my kw", "findx"].enumerated().map { index, keyword in
                WorkflowPlist.keyword("r\(index)", keyword: keyword, argument: 0, text: "Reserved \(keyword)", subtext: "")
            } + [with(WorkflowPlist.keyword("r5", keyword: "open", argument: 0, text: "Open without space", subtext: ""), ["withspace": false])]
        ))
    }

    // MARK: - 도우미

    private func hintID(_ workflow: InstalledWorkflow, _ object: String) -> String {
        "wf:\(workflow.id):\(object):\(WorkflowProvider.hintUID)"
    }

    private func itemID(_ workflow: InstalledWorkflow, _ object: String, _ uid: String) -> String {
        "wf:\(workflow.id):\(object):\(uid)"
    }

    /// 프로바이더에 기본 검색 질의를 직접 넘긴다 (코디네이터의 키워드 판정 없이)
    private func hints(_ raw: String) -> [SearchItem] {
        provider.hintItems(for: QueryParser.parse(raw))
    }

    @discardableResult
    private func search(_ text: String) async -> [SearchItem] {
        coordinator.search(text)
        await TestSupport.waitUntil(timeout: .seconds(5), "\"\(text)\" 검색 완료") { coordinator.pendingProviders == 0 }
        return coordinator.results.map(\.item)
    }

    private func makeViewModel() -> LauncherViewModel {
        let registry = ActionRegistry.makeDefault()
        WorkflowActions.register(in: registry, engine: WorkflowEngine(store: store))
        return LauncherViewModel(coordinator: coordinator, registry: registry, settings: settings)
    }

    private func setQueryAndWait(_ viewModel: LauncherViewModel, _ text: String) async {
        viewModel.setQuery(text)
        await TestSupport.waitUntil(timeout: .seconds(5), "\"\(text)\" 검색 완료") { coordinator.pendingProviders == 0 }
    }

    // MARK: - 안내 줄 내용

    @Test func partialKeywordShowsHintRow() async throws {
        let items = await search("remi")
        #expect(coordinator.query.mode == .default)
        let hint = try #require(items.first)
        #expect(items.count == 1)
        #expect(hint.id == hintID(remind, "kw"))
        #expect(hint.title == "Remind me …", "{query} 는 … 로")
        #expect(hint.subtitle == "remind · Set a reminder", "키워드가 부제에 보인다")
        #expect(hint.kind == .other)
        #expect(hint.matchKeys == ["remind"], "랭커가 키워드 접두로 매긴다")
        #expect(hint.kindPriority == WorkflowProvider.hintKindPriority)
        #expect(WorkflowProvider.hintUID != "hint", "스크립트·목록 필터 항목 uid 와 겹치지 않는 형태")
        #expect(hint.payload[WorkflowPayload.autocomplete] == "remind ")
        #expect(hint.payload[WorkflowPayload.invalid] == "1", "인자가 필요하면 ↩ 는 실행하지 않고 자동완성")
        #expect(hint.payload[WorkflowPayload.valid] == "0")
        #expect(hint.payload[WorkflowPayload.hint] == "1")
        #expect(WorkflowProvider.isHint(hint))
        #expect(hint.payload[WorkflowPayload.workflowID] == remind.id)
        #expect(hint.payload[WorkflowPayload.objectUID] == "kw")
        #expect(!coordinator.isKeywordItem(hint), "보통 항목이라 랭킹·질의별 학습을 거친다")
    }

    @Test func hintMatchIgnoresCase() {
        #expect(hints("REMI").map(\.id) == [hintID(remind, "kw")])
        #expect(hints("Remin").first?.payload[WorkflowPayload.autocomplete] == "remind ")
    }

    @Test func titleFallsBackToWorkflowNameAndSubtitleToRunningSubtitleOrName() throws {
        // 제목·부제가 모두 비면 제목은 워크플로 이름, 부제는 키워드만
        let battery = try #require(hints("batt").first)
        #expect(battery.title == "Battery")
        #expect(battery.subtitle == "battery")
        // 부제가 비면 실행 중 부제(runningsubtext)
        let variable = try #require(hints("vark").first)
        #expect(variable.title == "Var …")
        #expect(variable.subtitle == "varkey · Loading")
        // 그것도 없으면 워크플로 이름
        let dessert = try #require(hints("des").first)
        #expect(dessert.title == "Pick a dessert")
        #expect(dessert.subtitle == "dess · Tools")
        #expect(dessert.payload[WorkflowPayload.autocomplete] == "dess ")
        #expect(dessert.payload[WorkflowPayload.invalid] == "1")
    }

    /// 파일 필터: 안내 줄은 무효 + "fnd ", 키워드만 친 상태의 인자 대기 줄도 "fnd " (빈 입력이라 mdfind 를 부르지 않는다)
    @Test func fileFilterHintAndKeywordPlaceholderAutocomplete() async throws {
        let hint = try #require(hints("fn").first)
        #expect(hint.id == hintID(tools, "ff"))
        #expect(hint.title == "Find files")
        #expect(hint.subtitle == "fnd · in Documents")
        #expect(hint.payload[WorkflowPayload.invalid] == "1")
        #expect(hint.payload[WorkflowPayload.autocomplete] == "fnd ")

        let items = await search("fnd")
        #expect(coordinator.query.mode == .keyword("fnd"))
        let placeholder = try #require(items.first)
        #expect(items.count == 1)
        #expect(placeholder.id == itemID(tools, "ff", "placeholder"))
        #expect(placeholder.title == "Find files")
        #expect(placeholder.payload[WorkflowPayload.invalid] == "1")
        #expect(placeholder.payload[WorkflowPayload.autocomplete] == "fnd ")
    }

    /// 인자 없는 Keyword 입력은 ↩ 로 바로 실행할 수 있다 (빈 인자). Tab 은 여전히 키워드를 채운다.
    @Test func noArgumentKeywordHintRunsDirectly() async throws {
        let hint = try #require(hints("lock").first)
        #expect(hint.id == hintID(tools, "lk"))
        #expect(hint.title == "Lock now")
        #expect(hint.payload[WorkflowPayload.valid] == "1")
        #expect(hint.payload[WorkflowPayload.invalid] == nil)
        #expect(hint.payload[WorkflowPayload.args] == "[]")
        #expect(hint.payload[WorkflowPayload.autocomplete] == "lockn ")

        let viewModel = makeViewModel()
        await setQueryAndWait(viewModel, "lock")
        #expect(viewModel.selectedResult?.id == hint.id)
        let effect = viewModel.handle(.submit(.plain))
        #expect(effect.performed?.actionID == WorkflowRunAction.actionID)
        #expect(effect.performed?.itemID == hint.id)
    }

    /// 스크립트 필터는 인자 없음이어도 결과를 보여 줘야 하므로 ↩ 가 키워드를 채운다. 채우면 스크립트가 돌아 결과가 뜬다.
    @Test func scriptFilterHintAutocompletesThenRunsFilter() async throws {
        let hint = try #require(hints("batt").first)
        #expect(hint.id == hintID(battery, "sf"))
        #expect(hint.payload[WorkflowPayload.invalid] == "1")
        #expect(hint.payload[WorkflowPayload.autocomplete] == "battery ")

        let viewModel = makeViewModel()
        await setQueryAndWait(viewModel, "batt")
        let effect = viewModel.handle(.submit(.plain))
        #expect(effect.performed == nil)
        #expect(viewModel.query == "battery ")
        await TestSupport.waitUntil(timeout: .seconds(5), "\"battery \" 검색") { coordinator.pendingProviders == 0 }
        #expect(coordinator.query.mode == .keyword("battery"))
        #expect(viewModel.results.map(\.item.title) == ["Full"])
    }

    /// 아이콘은 입력 객체의 `<uid>.png`, 없으면 워크플로 아이콘 (Tools 는 icon.png 가 없어 기본 기호)
    @Test func hintUsesObjectIconThenWorkflowIcon() throws {
        let lock = try #require(hints("lock").first)
        if case .imageData = lock.icon {} else {
            Issue.record("객체 아이콘 lk.png 를 써야 한다: \(lock.icon)")
        }
        #expect(hints("ws").first?.icon == .systemSymbol("shippingbox"))
    }

    /// 없던 객체 아이콘은 캐시해 두고(키 입력마다 디스크를 보지 않게), 워크플로 목록을 다시 읽으면 비워 새 그림을 읽는다
    @Test func missingIconCacheIsClearedOnReload() throws {
        #expect(hints("ws").first?.icon == .systemSymbol("shippingbox"))
        try WorkflowFixtures.iconPNG.write(to: tools.folder.appendingPathComponent("ws.png"))
        #expect(hints("ws").first?.icon == .systemSymbol("shippingbox"), "다시 읽기 전에는 '없음' 캐시")
        store.reload()
        if case .imageData = hints("ws").first?.icon {} else {
            Issue.record("다시 읽은 뒤에는 새 ws.png 를 써야 한다: \(String(describing: hints("ws").first?.icon))")
        }
    }

    // MARK: - 내지 않는 경우

    @Test func singleCharacterShowsNoHints() async {
        #expect(hints("r").isEmpty)
        #expect(hints("n").isEmpty)
        #expect(await search("r").isEmpty, "코디네이터도 한 글자 질의에는 부르지 않는다")
    }

    @Test func queryWithWhitespaceShowsNoHints() {
        #expect(hints("remi x").isEmpty)
        #expect(hints("remi ").isEmpty, "끝에 공백을 치면 토큰이 끝난 것")
        #expect(hints(" remi").isEmpty, "파일 모드")
    }

    @Test func exactKeywordIsNotHintedButLongerOnesAre() {
        #expect(hints("remind").isEmpty, "키워드를 정확히 쳤으면 키워드 모드 결과가 따로 나온다")
        #expect(hints("remin").map(\.id) == [hintID(remind, "kw")])
        #expect(hints("reminds").isEmpty)
    }

    /// 예약어와 같은 키워드("find " 는 파일 검색이 된다)와 공백 든 키워드는 채워 줘도 닿지 못하므로 안내 줄을 내지 않는다.
    /// withspace 가 꺼진 예약어 키워드는 공백 없이 "open" 을 채워 키워드 모드로 닿으므로 남긴다.
    @Test func reservedAndSpacedKeywordsAreNotHinted() throws {
        #expect(hints("fin").map(\.id) == [hintID(reserved, "r4")], "findx 만 (find 는 예약어)")
        #expect(hints("fi").map(\.id) == [hintID(reserved, "r4")])
        #expect(hints("my").isEmpty, "공백 든 키워드 \"my kw\"")
        #expect(QueryParser.parse("find ", keywords: coordinator.allKeywords).mode == .files, "채워 줬다면 파일 검색이 됐을 것")

        // open: withspace 켜진 r1 은 빠지고, 꺼진 r5 만 "open" (공백 없음) 으로
        #expect(hints("op").map(\.id) == [hintID(reserved, "r5")])
        let open = try #require(hints("ope").first)
        #expect(open.payload[WorkflowPayload.autocomplete] == "open")
        #expect(QueryParser.parse("open", keywords: coordinator.allKeywords).mode == .keyword("open"), "공백 없이 채우면 키워드에 닿는다")
    }

    @Test func disabledWorkflowHasNoHints() {
        store.setEnabled(false, for: remind)
        #expect(hints("remi").isEmpty)
    }

    // MARK: - 키워드 치환, withspace

    @Test func variableKeywordIsSubstituted() throws {
        let hint = try #require(hints("vark").first)
        #expect(hint.id == hintID(tools, "vk"))
        #expect(hint.matchKeys == ["varkey"])
        #expect(hint.payload[WorkflowPayload.autocomplete] == "varkey ")
        #expect(hints("{var").isEmpty, "치환 전 원문으로는 맞지 않는다")

        store.setVariable("kw", value: "vkk", for: tools)
        #expect(hints("vark").isEmpty)
        #expect(hints("vk").first?.payload[WorkflowPayload.autocomplete] == "vkk ")
    }

    @Test func withSpaceOffAutocompletesWithoutSpace() {
        #expect(hints("ws").first?.payload[WorkflowPayload.autocomplete] == "wsx")
    }

    /// 인자 선택 Keyword 의 안내 줄도 무효: ↩ 는 실행하지 않고 "wsx" 를 채운다 (채운 뒤의 키워드 항목은 빈 인자로 실행할 수 있다)
    @Test func optionalArgumentKeywordHintAutocompletesOnReturn() async throws {
        let hint = try #require(hints("ws").first)
        #expect(hint.id == hintID(tools, "ws"))
        #expect(hint.payload[WorkflowPayload.invalid] == "1")
        #expect(hint.payload[WorkflowPayload.valid] == "0")

        let viewModel = makeViewModel()
        await setQueryAndWait(viewModel, "ws")
        #expect(viewModel.selectedResult?.id == hint.id)
        let effect = viewModel.handle(.submit(.plain))
        #expect(effect.isHandled)
        #expect(effect.performed == nil)
        #expect(viewModel.query == "wsx")
        await TestSupport.waitUntil(timeout: .seconds(5), "\"wsx\" 검색") { coordinator.pendingProviders == 0 }
        #expect(coordinator.query.mode == .keyword("wsx"))
        let keywordItem = try #require(viewModel.results.first?.item)
        #expect(keywordItem.id == itemID(tools, "ws", "keyword"))
        #expect(keywordItem.payload[WorkflowPayload.valid] == "1", "인자 선택이라 빈 인자로 실행할 수 있다")
    }

    // MARK: - 상한과 선별 순서

    @Test func hintsAreCappedAndPickedByUsageThenLengthThenName() {
        // 후보 9개: Alpha Naver 의 세 글자 7개 + naiii, Beta Daum 의 naa ("na" 자신은 빠진다)
        let short = Self.naverShortKeywords.map { hintID(naver, $0) }
        #expect(hints("na").count == WorkflowProvider.hintLimit)
        // 학습이 없으면 짧은 키워드 → 같은 길이는 워크플로 이름순 (naa 는 글자순으로 앞이어도 Beta 라 뒤). 다섯 글자 naiii 가 잘린다.
        #expect(hints("na").map(\.id) == short + [hintID(daum, "naa")])

        // 학습 횟수가 많은 것이 먼저 들어온다 (긴 키워드라도). 그만큼 맨 뒤(nah)가 잘린다.
        usage.counts[hintID(naver, "naiii")] = 3
        usage.counts[hintID(daum, "naa")] = 1
        #expect(hints("na").map(\.id) == [hintID(naver, "naiii"), hintID(daum, "naa")] + short.dropLast())

        // 후보가 상한 아래면 모두
        #expect(hints("nai").map(\.id) == [hintID(naver, "naiii")])
    }

    /// ↩ 로 고른 안내 줄은 학습 횟수가 늘어 다음에 같은 접두에서 상한 안에 들어온다 (코디네이터와 같은 UsageStore 를 주입한 실제 경로)
    @Test func choosingCutHintBringsItWithinLimitNextTime() async throws {
        let directory = env.root.appendingPathComponent("learning", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let usageStore = TestSupport.makeUsageStore(in: directory)
        let provider = WorkflowProvider(store: store, usageCount: { usageStore.stats(for: $0)?.count ?? 0 }, dependencies: .live(bridge: WorkflowLauncherBridge()))
        let coordinator = SearchCoordinator(providers: [provider], usageStore: usageStore, settings: settings)
        let registry = ActionRegistry.makeDefault()
        WorkflowActions.register(in: registry, engine: WorkflowEngine(store: store))
        let viewModel = LauncherViewModel(coordinator: coordinator, registry: registry, settings: settings)
        func type(_ text: String) async -> [String] {
            viewModel.setQuery(text)
            await TestSupport.waitUntil(timeout: .seconds(5), "\"\(text)\" 검색 완료") { coordinator.pendingProviders == 0 }
            return viewModel.results.map(\.item.id)
        }
        let naiii = hintID(naver, "naiii")

        // 후보 9개 중 다섯 글자 naiii 는 처음에 잘린다
        #expect(!(await type("na")).contains(naiii))
        // 'nai' 에서 naiii 안내 줄을 ↩ 로 고른다 (자동완성, 학습 1회)
        #expect(await type("nai") == [naiii])
        #expect(viewModel.handle(.submit(.plain)).performed == nil)
        #expect(viewModel.query == "naiii ")
        #expect(usageStore.stats(for: naiii)?.count == 1)
        await TestSupport.waitUntil(timeout: .seconds(5), "\"naiii \" 검색") { coordinator.pendingProviders == 0 }

        // 다시 'na': naiii 가 상한 안에 들고, 대신 학습 없는 것 중 맨 뒤(Beta Daum 의 naa)가 잘린다
        let again = await type("na")
        #expect(again.contains(naiii))
        #expect(!again.contains(hintID(daum, "naa")))
        #expect(again.count == 1 + WorkflowProvider.hintLimit)
    }

    /// 실제 코디네이터 순서. 보장되는 것은 같은 접두로 맞은 앱(100) 아래뿐이다 (이름이 아주 길어도).
    /// 이 사례에서는 환경설정 패널(90) 아래, 접두로 맞은 파일(40) 위다 — 패널은 이름이 아주 길면, 파일은 아래처럼 정확히 일치하면 안내 줄을 넘는다.
    @Test func hintRanksBelowSamePrefixApps() async {
        let app = SearchItem(id: "app:reminders", title: "Reminders Pro Suite Deluxe Edition", kind: .application, path: "/Applications/Reminders Pro Suite Deluxe Edition.app", kindPriority: 100)
        let pane = SearchItem(id: "pane:reminder", title: "Reminder Settings", kind: .preferencePane, path: "/System/Library/PreferencePanes/Reminder.prefPane", kindPriority: 90)
        let file = SearchItem(id: "file:remix", title: "remix.mp3", kind: .file, path: "/tmp/toktok-tests/remix.mp3", kindPriority: 40)
        let others = FakeProvider(id: "others") { query in query.mode == .default ? [file, pane, app] : [] }
        let coordinator = SearchCoordinator(providers: [others, provider], usageStore: TestSupport.makeUsageStore(in: env.root), settings: settings)
        coordinator.search("remi")
        await TestSupport.waitUntil(timeout: .seconds(5), "\"remi\" 검색 완료") { coordinator.pendingProviders == 0 }
        #expect(coordinator.results.map(\.id) == [app.id, pane.id, hintID(remind, "kw"), file.id])

        // 경계: 이름이 질의와 정확히 같은 파일(정확 일치 1.0 + 파일 0.10)은 접두 일치 안내 줄(최대 0.95 + 0.15)보다 위다
        let exactFile = SearchItem(id: "file:remi", title: "remi", kind: .file, path: "/tmp/toktok-tests/remi", kindPriority: 40)
        let exactOthers = FakeProvider(id: "exact") { query in query.mode == .default ? [exactFile] : [] }
        let exactCoordinator = SearchCoordinator(providers: [exactOthers, provider], usageStore: TestSupport.makeUsageStore(in: env.root), settings: settings)
        exactCoordinator.search("remi")
        await TestSupport.waitUntil(timeout: .seconds(5), "\"remi\" 검색 완료") { exactCoordinator.pendingProviders == 0 }
        #expect(exactCoordinator.results.map(\.id) == [exactFile.id, hintID(remind, "kw")])
    }

    // MARK: - 키워드를 정확히 친 경우

    /// "na" 는 키워드 모드: na 자신의 결과(키워드 항목)가 맨 위, 같은 글자로 시작하는 다른 키워드의 안내 줄이 그 아래에 보통 항목으로 온다.
    @Test func bareKeywordShowsOtherKeywordHintsBelowItsOwnResult() async throws {
        let items = await search("na")
        #expect(coordinator.query.mode == .keyword("na"))
        let first = try #require(items.first)
        #expect(first.id == itemID(naver, "na", "keyword"))
        #expect(first.payload[WorkflowPayload.autocomplete] == "na ", "na 자신의 안내 줄은 ↩/Tab 이 \"na \" 로")
        #expect(coordinator.isKeywordItem(first))

        let rest = Array(items.dropFirst())
        #expect(rest.count == WorkflowProvider.hintLimit)
        #expect(Set(rest.map(\.id)) == Set(Self.naverShortKeywords.map { hintID(naver, $0) } + [hintID(daum, "naa")]))
        #expect(rest.allSatisfy { WorkflowProvider.isHint($0) && !coordinator.isKeywordItem($0) })
        #expect(!items.contains { $0.id == hintID(naver, "na") }, "na 자신의 안내 줄은 없다")

        // 키워드 뒤에 공백을 치면 인자 입력: 다른 키워드 안내 줄은 사라진다
        let withSpace = await search("na ")
        #expect(withSpace.map(\.id) == [itemID(naver, "na", "keyword")])
    }

    /// 다른 키워드 프로바이더는 키워드만 친 질의에서 여전히 키워드 질의만 받는다 (보통 질의는 `searchesBareKeywordAsPlainQuery` 로 고른 것만).
    @Test func onlyOptedInKeywordProvidersGetBareKeywordAsPlainQuery() async {
        let plain = FakeKeywordProvider(id: "plainKeyword", keywords: ["kk"], bare: false)
        let bare = FakeKeywordProvider(id: "bareKeyword", keywords: ["kk"], bare: true)
        let coordinator = SearchCoordinator(providers: [plain, bare], usageStore: TestSupport.makeUsageStore(in: env.root), settings: settings)
        coordinator.search("kk")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(plain.received.map(\.mode) == [.keyword("kk")])
        #expect(Set(bare.received.map(\.mode)) == [.keyword("kk"), .default])
        #expect(bare.received.first { $0.mode == .default }?.text == "kk")

        coordinator.search("kk x")
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(bare.received.last?.mode == .keyword("kk"), "인자가 있으면 키워드 질의만")
        #expect(bare.received.count == 3)
    }

    // MARK: - ↩ / Tab

    @Test func returnOnHintFillsKeywordAndRecordsLearning() async throws {
        let viewModel = makeViewModel()
        await setQueryAndWait(viewModel, "remi")
        let hint = try #require(viewModel.selectedResult?.item)
        #expect(hint.id == hintID(remind, "kw"))

        let effect = viewModel.handle(.submit(.plain))
        #expect(effect.isHandled)
        #expect(effect.performed == nil)
        #expect(viewModel.query == "remind ")
        // 학습은 고른 시점의 질의("remi")로 남는다: 다음에 같은 접두에서 위로 온다
        let stats = try #require(coordinator.usageLedgerForTesting.stats(for: hint.id))
        #expect(stats.count == 1)
        #expect(stats.queryHits["remi"] == 1)

        await TestSupport.waitUntil(timeout: .seconds(5), "\"remind \" 검색") { coordinator.pendingProviders == 0 }
        #expect(coordinator.query.mode == .keyword("remind"))
        #expect(viewModel.results.map(\.item.id) == [itemID(remind, "kw", "keyword")])
    }

    @Test func tabOnHintFillsKeywordWithoutLearning() async {
        let viewModel = makeViewModel()
        await setQueryAndWait(viewModel, "remi")
        #expect(viewModel.handle(.autocomplete).isHandled)
        #expect(viewModel.query == "remind ")
        #expect(coordinator.usageLedgerForTesting.stats(for: hintID(remind, "kw")) == nil)
        await TestSupport.waitUntil(timeout: .seconds(5), "\"remind \" 검색") { coordinator.pendingProviders == 0 }
    }
}

/// 키워드 프로바이더 흉내: 기본 검색에도 응답하고, `bare` 면 키워드만 친 질의의 보통 질의도 받는다.
private final class FakeKeywordProvider: FakeProvider, KeywordSearchProvider {
    let keywords: Set<String>
    let bare: Bool

    init(id: String, keywords: Set<String>, bare: Bool) {
        self.keywords = keywords
        self.bare = bare
        super.init(id: id, minimumLength: 0) { _ in [] }
    }

    var respondsOutsideKeywordMode: Bool { true }
    var searchesBareKeywordAsPlainQuery: Bool { bare }
}
