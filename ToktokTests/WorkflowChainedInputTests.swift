import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 액션 뒤에 이어진 입력 객체를 런처에서 이어서 연다 (workflows-17, 프로바이더 쪽): 엔진의 요청을 받아 검색창 글자를 돌려주고,
/// 그 객체의 결과에 앞 객체까지의 세션 변수를 이어 준다. 키워드가 없는 객체는 표식 키워드(⤷)로 연다.
@Suite("Workflow chained input")
@MainActor
final class WorkflowChainedInputTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let world = FakeProviderWorld()
    private let provider: WorkflowProvider
    private let workflow: InstalledWorkflow

    init() throws {
        let env = try WorkflowTestEnvironment()
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("chain"),
            name: "Chain Test",
            objects: [
                try WorkflowPlist.listFilter("lists", keyword: "", argument: 1, title: "Pick a list", subtext: "", items: [
                    ["title": "Groceries", "arg": "groceries"],
                    ["title": "Work", "arg": "work"],
                ], fixedOrder: true),
                WorkflowPlist.scriptFilter("sf", keyword: "todo", script: "echo unused"),
            ]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.CHAIN", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.CHAIN"))
        store.setEnabled(true, for: workflow)
        self.env = env
        self.store = store
        self.workflow = workflow
        provider = WorkflowProvider(store: store, usageCount: { _ in 0 }, dependencies: world.dependencies)
    }

    deinit {
        env.cleanup()
    }

    private func request(_ object: String, arg: String) -> WorkflowChainRequest {
        WorkflowChainRequest(workflowID: workflow.id, objectUID: object, arg: arg, variables: ["task": "milk"])
    }

    @Test func keywordlessInputOpensWithMarkerKeywordAndCarriesVariables() async throws {
        #expect(!provider.keywords.contains(WorkflowProvider.chainKeyword))
        let text = try #require(world.launcher.chainHandler?(request("lists", arg: "")))
        #expect(text == "⤷ ")
        #expect(provider.keywords.contains(WorkflowProvider.chainKeyword), "이어진 동안만 표식 키워드를 등록한다")

        let items = await provider.search(ParsedQuery(raw: "⤷ gro", mode: .keyword("⤷"), text: "gro"), limit: 10)
        let item = try #require(items.first)
        #expect(item.title == "Groceries")
        #expect(WorkflowPayload.decodeDictionary(item.payload[WorkflowPayload.variables])["task"] == "milk", "앞 객체의 변수가 이어진다")

        world.launcher.hide()
        #expect(!provider.keywords.contains(WorkflowProvider.chainKeyword), "런처가 닫히면 끝난다")
        #expect(await provider.search(ParsedQuery(raw: "⤷ gro", mode: .keyword("⤷"), text: "gro"), limit: 10).isEmpty)
    }

    @Test func keywordedInputOpensWithItsKeywordAndPassesVariablesToScript() async throws {
        let text = try #require(world.launcher.chainHandler?(request("sf", arg: "buy")))
        #expect(text == "todo buy")
        let task = Task { [provider] in await provider.search(ParsedQuery(raw: "todo buy", mode: .keyword("todo"), text: "buy"), limit: 10) }
        await TestSupport.waitUntil("실행") { self.world.runner.started == ["buy"] }
        #expect(world.runner.requests.first?.environment["task"] == "milk")
        world.runner.finish("buy", titles: ["Buy"])
        let item = try #require(await task.value.first)
        #expect(WorkflowPayload.decodeDictionary(item.payload[WorkflowPayload.variables])["task"] == "milk")
    }

    @Test func disabledOrUnknownObjectIsRefused() {
        #expect(world.launcher.chainHandler?(request("nope", arg: "")) == nil)
        store.setEnabled(false, for: workflow)
        #expect(world.launcher.chainHandler?(request("lists", arg: "")) == nil)
    }
}
