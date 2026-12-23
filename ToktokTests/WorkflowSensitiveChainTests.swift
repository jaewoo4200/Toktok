import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 민감 표식이 체인 가운데 고리(엔진 → 런처 통로 → 프로바이더)를 지나 결과 항목까지 가는지:
/// 엔진이 `{clipboard}` 를 치환한 값으로 입력 객체에 이어 가면 `WorkflowChainRequest.isSensitive` → `beginChain` →
/// `ActiveChain.isSensitive` → 그 객체의 결과 항목 payload `wf.sensitive` = "1". 평소 흐름의 항목에는 표식이 없다.
/// 보드는 테스트 전용 이름 붙은 보드, 런처 통로는 따로 만든 것, 프로바이더는 가짜 의존성(FakeProviderWorld)을 쓴다.
@Suite("Workflow sensitive chain")
@MainActor
final class WorkflowSensitiveChainTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let world = FakeProviderWorld()
    private let provider: WorkflowProvider
    private let engine: WorkflowEngine
    private let bridge = WorkflowLauncherBridge()
    /// 이어서 연 런처 세션 (민감 표식을 받았는지)
    private let presenter = FakeLauncherPresenter()
    private let board: NSPasteboard
    private let workflow: InstalledWorkflow

    init() throws {
        let env = try WorkflowTestEnvironment()
        let items: [[String: Any]] = [
            ["title": "Groceries", "arg": "groceries"],
            ["title": "Work", "arg": "work"],
        ]
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("sensitive-chain"),
            name: "Sensitive Chain Test",
            objects: [
                // 클립보드를 읽어 인자로 넘긴다 → 그 뒤의 값은 민감하다
                WorkflowPlist.argument("fromclip", argument: "{clipboard}", variables: [:]),
                // 입력 그대로 넘긴다 → 평소 흐름
                WorkflowPlist.argument("plain", argument: "{query}", variables: [:]),
                // 키워드 없는 목록: 엔진이 런처에서 이어서 연다 (⤷)
                try WorkflowPlist.listFilter("lists", keyword: "", argument: 1, title: "Pick a list", subtext: "", items: items, fixedOrder: true),
                // 키워드가 있는 다른 목록: 이어진 객체가 아니므로 표식이 붙지 않아야 한다
                try WorkflowPlist.listFilter("other", keyword: "olist", argument: 1, title: "Other list", subtext: "", items: items, fixedOrder: true),
            ],
            connections: [
                "fromclip": [WorkflowPlist.connection("lists")],
                "plain": [WorkflowPlist.connection("lists")],
            ]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.SENSITIVECHAIN", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.SENSITIVECHAIN"))
        store.setEnabled(true, for: workflow)
        let board = ClipboardFixture.makePasteboard()
        self.env = env
        self.store = store
        self.workflow = workflow
        self.board = board
        provider = WorkflowProvider(store: store, usageCount: { _ in 0 }, dependencies: world.dependencies)
        engine = WorkflowEngine(
            store: store, bridge: bridge, pasteboard: board, notify: { _, _ in }, sendPasteKeystroke: {}
        )
        // 실제 앱에서 런처 통로의 처리기는 프로바이더가 단다 (LiveWorkflowLauncherLink 가 통로에 넘긴다).
        // 여기서는 프로바이더가 가짜 런처에 단 처리기로 엔진의 통로를 잇는다.
        let launcher = world.launcher
        bridge.chainHandler = { request in launcher.chainHandler?(request) }
        bridge.attach(presenter: presenter, coordinator: nil)
    }

    deinit {
        board.releaseGlobally()
        env.cleanup()
    }

    /// `start` 객체에서 시작해 체인을 끝까지 돌린다 (연결 없이 그 객체로 들어가는 가짜 출발점)
    private func runChain(from start: String, arg: String) async throws {
        var info = workflow.workflow
        info.connections["⟨test⟩"] = [AlfredConnection(destinationUID: start)]
        let patched = InstalledWorkflow(id: workflow.id, folder: workflow.folder, source: workflow.source, workflow: info, iconPath: nil)
        try await engine.runChain(from: "⟨test⟩", in: patched, arg: [arg])
    }

    private func searchChained(_ text: String) async -> [SearchItem] {
        await provider.search(ParsedQuery(raw: "⤷ \(text)", mode: .keyword(WorkflowProvider.chainKeyword), text: text), limit: 10)
    }

    @Test func chainFromClipboardMarksContinuedItemsSensitive() async throws {
        board.clearContents()
        board.setString("gro", forType: .string)

        try await runChain(from: "fromclip", arg: "무시되는 입력")

        let chain = try #require(provider.activeChain, "엔진이 입력 객체로 이어 갔다")
        #expect(chain.objectUID == "lists")
        #expect(chain.isSensitive, "{clipboard} 를 치환한 뒤의 흐름은 민감하다")
        #expect(presenter.sensitiveSessions == 1, "이어서 연 런처 세션도 민감하다: 입력 기록에 남기지 않는다")
        let items = await searchChained("gro")
        #expect(items.map(\.title) == ["Groceries"])
        #expect(!items.isEmpty && items.allSatisfy { $0.payload[WorkflowPayload.sensitive] == "1" }, "이어진 객체의 결과 항목에 민감 표식")
    }

    @Test func plainChainLeavesItemsUnmarked() async throws {
        try await runChain(from: "plain", arg: "wor")

        let chain = try #require(provider.activeChain, "엔진이 입력 객체로 이어 갔다")
        #expect(chain.objectUID == "lists")
        #expect(!chain.isSensitive)
        #expect(presenter.shownQueries.count == 1, "양성 신호: 런처를 이어서 열었다")
        #expect(presenter.sensitiveSessions == 0)
        let items = await searchChained("wor")
        #expect(items.map(\.title) == ["Work"], "양성 신호: 이어진 객체의 결과가 나왔다")
        #expect(items.allSatisfy { $0.payload[WorkflowPayload.sensitive] == nil }, "평소 흐름의 항목에는 표식이 없다")
    }

    @Test func sensitiveMarkStaysWithTheContinuedObjectOnly() async throws {
        board.clearContents()
        board.setString("gro", forType: .string)
        try await runChain(from: "fromclip", arg: "")
        #expect(provider.activeChain?.isSensitive == true)

        // 같은 워크플로의 다른 입력 객체를 키워드로 연 결과에는 표식이 없다
        let other = await provider.search(ParsedQuery(raw: "olist gro", mode: .keyword("olist"), text: "gro"), limit: 10)
        #expect(other.map(\.title) == ["Groceries"], "양성 신호: 키워드로 연 목록의 결과가 나왔다")
        #expect(other.allSatisfy { $0.payload[WorkflowPayload.sensitive] == nil })

        // 런처가 닫히면 이어진 흐름(과 그 민감 표식)이 끝난다
        world.launcher.hide()
        #expect(provider.activeChain == nil)
        #expect(await searchChained("gro").isEmpty, "닫힌 뒤에는 ⤷ 로 이어진 객체가 없다")
    }
}
