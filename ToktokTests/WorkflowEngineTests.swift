import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// WorkflowEngine: 연결 그래프를 따라 객체를 실행한다. 스크립트가 출력 파일($OUT)에 남긴 줄로 실행 순서와 값을 확인한다.
/// 클립보드·알림·URL 열기처럼 사용자 환경을 건드리는 객체는 실행하지 않는다.
@Suite("WorkflowEngine")
@MainActor
final class WorkflowEngineTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let engine: WorkflowEngine
    private let echo: InstalledWorkflow
    private let keyword: InstalledWorkflow
    private let utilities: InstalledWorkflow
    private let hotkey: InstalledWorkflow
    private let output: URL

    init() throws {
        let env = try WorkflowTestEnvironment()
        try env.write(WorkflowFixtures.echo(env))
        try env.write(WorkflowFixtures.keyword(env))
        try env.write(WorkflowFixtures.utilities(env))
        try env.write(WorkflowFixtures.hotkey(env), to: .toktok)
        let store = env.makeStore()
        let echo = try #require(store.workflow(id: "alfred:\(WorkflowFixtures.echoDir)"))
        let keyword = try #require(store.workflow(id: "alfred:\(WorkflowFixtures.keywordDir)"))
        let utilities = try #require(store.workflow(id: "alfred:\(WorkflowFixtures.utilitiesDir)"))
        let hotkey = try #require(store.workflow(id: "toktok:\(WorkflowFixtures.hotkeyDir)"))
        let output = env.outputFile()
        for workflow in [echo, keyword, utilities, hotkey] {
            store.setEnabled(true, for: workflow)
            store.setVariable("OUT", value: output.path, for: workflow)
        }
        self.env = env
        self.store = store
        self.echo = echo
        self.keyword = keyword
        self.utilities = utilities
        self.hotkey = hotkey
        self.output = output
        engine = WorkflowEngine(store: store)
    }

    deinit {
        env.cleanup()
    }

    private var lines: [String]? { env.lines(of: output) }

    /// WorkflowProvider 가 만드는 것과 같은 payload 의 결과 항목
    private func item(
        _ workflow: InstalledWorkflow,
        object: String,
        args: [String],
        valid: Bool = true,
        mods: [String: Any]? = nil
    ) -> SearchItem {
        var payload: [String: String] = [
            WorkflowPayload.workflowID: workflow.id,
            WorkflowPayload.objectUID: object,
            WorkflowPayload.arg: args.joined(separator: "\t"),
            WorkflowPayload.args: WorkflowPayload.encode(args),
            WorkflowPayload.valid: valid ? "1" : "0",
            ActionRegistry.defaultActionPayloadKey: WorkflowRunAction.actionID,
        ]
        if !valid { payload[WorkflowPayload.invalid] = "1" }
        if let mods { payload[WorkflowPayload.mods] = WorkflowPayload.encode(mods) }
        return SearchItem(id: "wf:\(workflow.id):\(object):test", title: "test", kind: .other, payload: payload)
    }

    private let cmdMod: [String: Any] = ["cmd": ["arg": ["cmd-hi"], "subtitle": "cmd"]]

    // MARK: - 실행 계획

    @Test func planIsDepthFirstInConnectionOrder() {
        #expect(WorkflowEngine.plan(from: "sf", in: echo.workflow) == ["run1", "argvars", "cond", "branch1", "branch2", "else"])
        #expect(WorkflowEngine.plan(from: "run1", in: echo.workflow) == ["argvars", "cond", "branch1", "branch2", "else"])
        #expect(WorkflowEngine.plan(from: "else", in: echo.workflow).isEmpty)
        #expect(WorkflowEngine.plan(from: "nope", in: echo.workflow).isEmpty)
    }

    @Test func planFollowsOnlyConnectionsOfTheGivenModifiers() {
        #expect(!WorkflowEngine.plan(from: "sf", in: echo.workflow).contains("clip"))
        #expect(WorkflowEngine.plan(from: "sf", in: echo.workflow, modifiers: .command) == ["clip"])
        #expect(WorkflowEngine.plan(from: "sf", in: echo.workflow, modifiers: .option).isEmpty)
        #expect(WorkflowEngine.plan(from: "sf", in: echo.workflow, modifiers: [.command, .option]).isEmpty)
    }

    @Test func planVisitsEachObjectOnce() {
        #expect(WorkflowEngine.plan(from: "cyk", in: utilities.workflow) == ["j1", "j2"])
        #expect(WorkflowEngine.plan(from: "hk", in: hotkey.workflow) == ["sys", "after"])
    }

    // MARK: - 체인 실행

    /// 조건 분기: 맞는 조건의 가지만, 아무 조건도 맞지 않으면 else 가지만 실행한다.
    /// else 출력은 sourceoutputuid 가 없는 연결이다 (ToktokCore 의 AlfredWorkflow.connections(from:) 규칙과 같다).
    @Test(arguments: [
        ("yes", "branch1"),
        ("regex", "branch2"),
        ("no", "else"),
    ])
    func runChainFollowsConditionalBranch(arg: String, branch: String) async throws {
        try await engine.runChain(from: "sf", in: echo, arg: [arg])
        #expect(lines == ["\(arg)|v", branch])
    }

    @Test func runChainWithEmptyArgTakesElseBranch() async throws {
        try await engine.runChain(from: "sf", in: echo, arg: [""])
        #expect(lines == ["|v", "else"])
    }

    @Test func runChainPassesSessionVariablesToScripts() async throws {
        // 세션 변수는 워크플로 변수보다 우선한다
        try await engine.runChain(from: "sf", in: echo, arg: ["no"], variables: ["OUT_SUFFIX": "session"])
        #expect(lines == ["no|session", "else"])
    }

    @Test func argAndVarsSetsArgumentAndVariableForNextScript() async throws {
        try await engine.runChain(from: "avk", in: utilities, arg: ["q"])
        #expect(lines == ["q-x|v-q"])
    }

    @Test func scriptJSONOutputSetsArgAndVariables() async throws {
        try await engine.runChain(from: "jsk", in: utilities, arg: ["ignored"])
        #expect(lines == ["from-json|jv"])
    }

    @Test func delayUtilityDelaysTheChain() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        try await engine.runChain(from: "dlk", in: utilities, arg: ["d"])
        let elapsed = clock.now - started
        #expect(elapsed >= .milliseconds(150), "0.2초 지연 (걸린 시간 \(elapsed))")
        #expect(lines == ["delayed:d"])
    }

    @Test func filterUtilityStopsTheChainWhenItDoesNotMatch() async throws {
        try await engine.runChain(from: "flk", in: utilities, arg: ["nope"])
        #expect(lines == nil, "필터에 걸리면 다음 스크립트가 돌지 않는다")

        try await engine.runChain(from: "flk", in: utilities, arg: ["pass"])
        #expect(lines == ["filtered:pass"])
    }

    /// 스크립트 오류는 로그용 문구를 따로 가진 WorkflowFailure 로 던진다 (리뷰 G 3·4·6)
    @Test func failingScriptThrows() async {
        await #expect(throws: WorkflowFailure.self) {
            try await self.engine.runChain(from: "errk", in: self.utilities, arg: ["x"])
        }
    }

    @Test func cyclicChainStops() async throws {
        // j1 → j2 → j1 … 는 깊이 제한에서 멈춘다
        try await engine.runChain(from: "cyk", in: utilities, arg: ["x"])
    }

    @Test func unsupportedObjectStopsItsBranch() async throws {
        try await engine.runChain(from: "hk", in: hotkey, arg: ["x"])
        #expect(lines == nil)
    }

    @Test func keywordChainWritesArgument() async throws {
        try await engine.runChain(from: "kw", in: keyword, arg: ["buy milk"])
        #expect(lines == ["buy milk"])
    }

    // MARK: - 수정키 경로

    @Test func hasPathForCommandModOrCommandConnection() {
        // 항목 mod + ⌘ 연결
        let withMod = item(echo, object: "sf", args: ["hi"], mods: cmdMod)
        #expect(engine.hasPath(for: withMod, modifiers: .command))
        #expect(!engine.hasPath(for: withMod, modifiers: .shift))
        #expect(engine.hasPath(for: withMod, modifiers: []), "↩ 연결")

        // mod 없이 ⌘ 연결만
        let connectionOnly = item(echo, object: "sf", args: ["hi"])
        #expect(engine.hasPath(for: connectionOnly, modifiers: .command))
        #expect(!engine.hasPath(for: connectionOnly, modifiers: .option))

        // ⌘ 연결 없이 mod 만
        let modOnly = item(keyword, object: "kw", args: ["x"], mods: cmdMod)
        #expect(engine.hasPath(for: modOnly, modifiers: .command))
        #expect(!engine.hasPath(for: modOnly, modifiers: .shift))

        // 둘 다 없음
        let neither = item(keyword, object: "kw", args: ["x"])
        #expect(!engine.hasPath(for: neither, modifiers: .command))

        // 워크플로 항목이 아님 / 없는 워크플로
        #expect(!engine.hasPath(for: TestSupport.fileItem("abc"), modifiers: []))
        var unknown = neither
        unknown.payload[WorkflowPayload.workflowID] = "alfred:missing"
        #expect(!engine.hasPath(for: unknown, modifiers: []))
    }

    @Test func modifierSubtitleUsesModThenConnectionSubtext() {
        let withMod = item(echo, object: "sf", args: ["hi"], mods: cmdMod)
        #expect(engine.modifierSubtitle(for: withMod, modifiers: .command) == "cmd")
        #expect(engine.modifierSubtitle(for: withMod, modifiers: .shift) == nil)

        // mod 가 없으면 연결의 modifiersubtext
        let connectionOnly = item(echo, object: "sf", args: ["hi"])
        #expect(engine.modifierSubtitle(for: connectionOnly, modifiers: .command) == "Copy")
        #expect(engine.modifierSubtitle(for: item(keyword, object: "kw", args: ["x"]), modifiers: .command) == nil)
    }

    // MARK: - 결과 항목 실행

    @Test func runRejectsInvalidItem() {
        let invalid = item(echo, object: "sf", args: ["hi"], valid: false)
        #expect(throws: ActionError.self) { try self.engine.run(item: invalid, modifiers: []) }
    }

    @Test func runRejectsItemOfDisabledWorkflow() {
        store.setEnabled(false, for: keyword)
        #expect(throws: ActionError.self) { try self.engine.run(item: self.item(self.keyword, object: "kw", args: ["x"]), modifiers: []) }
    }

    @Test func runRejectsNonWorkflowItem() {
        #expect(throws: ActionError.self) { try self.engine.run(item: TestSupport.fileItem("abc"), modifiers: []) }
    }

    @Test func runRejectsModifierWithoutPath() {
        // ⇧ 에는 연결도 mod 도 없다
        #expect(throws: ActionError.self) { try self.engine.run(item: self.item(self.echo, object: "sf", args: ["hi"]), modifiers: .shift) }
    }

    @Test func runModValidFalseRejects() {
        let mods: [String: Any] = ["cmd": ["valid": false, "subtitle": "no"]]
        #expect(throws: ActionError.self) { try self.engine.run(item: self.item(self.echo, object: "sf", args: ["hi"], mods: mods), modifiers: .command) }
    }

    @Test func runWithoutConnectionsIsQuietForPlainReturn() throws {
        // 연결이 없는 입력(보여주기만 하는 워크플로)은 ↩ 해도 오류가 아니다
        try engine.run(item: item(utilities, object: "avs", args: ["x"]), modifiers: [])
    }

    @Test func runExecutesChainInBackground() async throws {
        try engine.run(item: item(echo, object: "sf", args: ["no"]), modifiers: [])
        await TestSupport.waitUntil(timeout: .seconds(5), "체인 완료") { (self.lines?.count ?? 0) >= 2 }
        #expect(lines == ["no|v", "else"])
    }

    @Test func runUsesItemVariables() async throws {
        var withVariables = item(echo, object: "sf", args: ["no"])
        withVariables.payload[WorkflowPayload.variables] = WorkflowPayload.encode(["OUT_SUFFIX": "item"])
        try engine.run(item: withVariables, modifiers: [])
        await TestSupport.waitUntil(timeout: .seconds(5), "체인 완료") { (self.lines?.count ?? 0) >= 2 }
        #expect(lines == ["no|item", "else"])
    }

    // MARK: - 액션 연결

    @Test func workflowActionsAreRegisteredWithTriggers() {
        let registry = ActionRegistry.makeDefault()
        WorkflowActions.register(in: registry, engine: engine)
        let ids = registry.actions.map(\.id)
        for id in ["workflow.run", "workflow.run.cmd", "workflow.run.alt", "workflow.run.ctrl", "workflow.run.shift", "workflow.copy", "workflow.quicklook"] {
            #expect(ids.contains(id), "\(id) 등록")
        }
        #expect(!ids.contains("workflow.largetype"), "큰 글자는 공용 LargeTypeAction 하나로 합쳤다")
        #expect(ids.filter { $0 == LargeTypeAction.actionID }.count == 1)
        #expect(registry.triggerMap[.plain]?.contains("workflow.run") == true)
        #expect(registry.triggerMap[.command_]?.contains("workflow.run.cmd") == true)
        #expect(registry.triggerMap[.option_]?.contains("workflow.run.alt") == true)
        #expect(registry.triggerMap[ActionTrigger(control: true)]?.contains("workflow.run.ctrl") == true)
        #expect(registry.triggerMap[ActionTrigger(shift: true)]?.contains("workflow.run.shift") == true)
        #expect(!ids.contains("workflow.largetype"), "큰 글자는 공용 LargeTypeAction 하나만 (중복 '크게 보기' 방지)")

        let withMod = item(echo, object: "sf", args: ["hi"], mods: cmdMod)
        #expect(registry.triggeredAction(for: withMod, trigger: .command_)?.id == "workflow.run.cmd")
        #expect(registry.triggeredAction(for: withMod, trigger: ActionTrigger(shift: true)) == nil)
        #expect(registry.triggeredAction(for: item(keyword, object: "kw", args: ["x"]), trigger: .command_) == nil)
    }
}
