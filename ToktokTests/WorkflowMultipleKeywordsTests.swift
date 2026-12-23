import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 입력 객체 하나에 키워드 여러 개 ('first||second', workflows-16): 아무 키워드로나 부르고, 스크립트의 alfred_workflow_keyword 는 실제로 친 키워드다.
@Suite("Workflow multiple keywords")
@MainActor
final class WorkflowMultipleKeywordsTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let world = FakeProviderWorld()
    private let provider: WorkflowProvider
    private let workflow: InstalledWorkflow

    init() throws {
        let env = try WorkflowTestEnvironment()
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("multi"),
            name: "Multi Keyword",
            objects: [
                WorkflowPlist.object("sf", "alfred.workflow.input.scriptfilter", [
                    "keyword": "mfirst || msecond",
                    "withspace": true,
                    "argumenttype": 1,
                    "script": "echo unused",
                    "scriptargtype": 1,
                    "type": 0,
                    "queuemode": 1,
                    "queuedelaymode": 0,
                ]),
                WorkflowPlist.keyword("kw", keyword: "{var:keys}", argument: 1, text: "Var {query}", subtext: ""),
                WorkflowPlist.keyword("twin", keyword: "qzone||qztwo", argument: 1, text: "Twin", subtext: ""),
            ],
            userConfiguration: [WorkflowPlist.textField("keys", default: "vone||vtwo")]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.MULTI", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.MULTI"))
        store.setEnabled(true, for: workflow)
        self.env = env
        self.store = store
        self.workflow = workflow
        provider = WorkflowProvider(store: store, usageCount: { _ in 0 }, dependencies: world.dependencies)
    }

    deinit {
        env.cleanup()
    }

    @Test func everyKeywordIsRegisteredIncludingVariableValues() {
        #expect(store.enabledKeywords.isSuperset(of: ["mfirst", "msecond", "vone", "vtwo"]))
        #expect(!store.enabledKeywords.contains("mfirst || msecond"))
        #expect(store.bindings(for: "vtwo").map(\.object.uid) == ["kw"])
    }

    @Test func scriptSeesTheKeywordThatWasTyped() async throws {
        let task = Task { [provider] in
            await provider.search(ParsedQuery(raw: "msecond hi", mode: .keyword("msecond"), text: "hi"), limit: 10)
        }
        await TestSupport.waitUntil("실행") { world.runner.started == ["hi"] }
        #expect(world.runner.requests.first?.environment["alfred_workflow_keyword"] == "msecond")
        world.runner.finish("hi", titles: ["H"])
        #expect(await task.value.map(\.title) == ["H"])
    }

    @Test func hintRowsOfOneObjectHaveDistinctIDs() async throws {
        let hints = await provider.search(ParsedQuery(raw: "qz", mode: .default, text: "qz"), limit: 10)
            .filter { $0.payload[WorkflowPayload.objectUID] == "twin" }
        #expect(hints.count == 2, "키워드마다 안내 줄")
        #expect(Set(hints.map(\.id)).count == 2, "항목 ID 가 겹치지 않는다")
        #expect(hints.contains { $0.id.hasSuffix(":⟨hint⟩") }, "첫 키워드는 예전 ID (학습이 이어진다)")
    }

    @Test func autocompleteUsesTypedKeyword() async throws {
        let items = await provider.search(ParsedQuery(raw: "vtwo", mode: .keyword("vtwo"), text: ""), limit: 10)
        #expect(items.first?.payload[WorkflowPayload.autocomplete] == "vtwo ")
    }
}
