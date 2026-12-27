import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 스크립트 필터의 Run Behaviour (workflows-5 Queue Mode, workflows-4 실행 중 안내 줄).
/// 가짜 실행기로 실행이 끝나는 시점을 테스트가 정한다 (시간에 기대지 않는다).
@Suite("WorkflowProvider queue mode")
@MainActor
final class WorkflowQueueModeTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let world = FakeProviderWorld()
    private let provider: WorkflowProvider
    private let workflow: InstalledWorkflow

    private static func filter(_ uid: String, keyword: String, queueMode: Int, delayMode: Int = 0, running: String = "Loading...") -> [String: Any] {
        WorkflowPlist.object(uid, "alfred.workflow.input.scriptfilter", [
            "keyword": keyword,
            "withspace": true,
            "argumenttype": 1,
            "title": "Search {query}",
            "subtext": "",
            "runningsubtext": running,
            "script": "echo unused",
            "scriptargtype": 1,
            "type": 0,
            "escaping": 102,
            "queuemode": queueMode,
            "queuedelaymode": delayMode,
            "queuedelaycustom": 3,
            "queuedelayimmediatelyinitially": false,
        ])
    }

    init() throws {
        let env = try WorkflowTestEnvironment()
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("queue"),
            name: "Queue Test",
            objects: [
                Self.filter("wait", keyword: "qwait", queueMode: 1),
                Self.filter("term", keyword: "qterm", queueMode: 2),
                Self.filter("delay", keyword: "qdelay", queueMode: 1, delayMode: 2, running: ""),
            ]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.QUEUE", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.QUEUE"))
        store.setEnabled(true, for: workflow)
        self.env = env
        self.store = store
        self.workflow = workflow
        provider = WorkflowProvider(store: store, usageCount: { _ in 0 }, dependencies: world.dependencies)
    }

    deinit {
        env.cleanup()
    }

    private func query(_ keyword: String, _ text: String) -> ParsedQuery {
        ParsedQuery(raw: "\(keyword) \(text)", mode: .keyword(keyword), text: text)
    }

    /// 검색 하나를 시작하고 중간 결과를 모은다
    private final class SearchProbe {
        var partials: [[SearchItem]] = []
        var task: Task<[SearchItem], Never>?
    }

    private func start(_ keyword: String, _ text: String) -> SearchProbe {
        let probe = SearchProbe()
        let query = query(keyword, text)
        probe.task = Task { [provider] in
            await provider.search(query, limit: 10) { probe.partials.append($0) }
        }
        return probe
    }

    @Test func waitForPreviousKeepsRunningScriptAndRerunsWithLatestInput() async throws {
        let first = start("qwait", "a")
        await TestSupport.waitUntil("a 실행") { world.runner.started == ["a"] }
        // 사용자가 더 친다: 코디네이터가 앞 검색을 취소한다
        first.task?.cancel()
        let second = start("qwait", "ab")
        let third: SearchProbe
        await TestSupport.waitUntil("ab 의 안내 줄") { !second.partials.isEmpty }
        second.task?.cancel()
        third = start("qwait", "abc")
        await TestSupport.waitUntil("abc 의 안내 줄") { !third.partials.isEmpty }
        #expect(world.runner.cancelled.isEmpty, "실행 중인 스크립트를 죽이지 않는다")
        #expect(world.runner.started == ["a"], "앞 실행이 끝날 때까지 새로 띄우지 않는다")

        world.runner.finish("a", titles: ["A1"])
        // 앞 실행의 결과는 기다리는 검색에 중간 결과로 보이고, 대기는 최신 입력 하나만 돈다 (ab 는 건너뜀)
        await TestSupport.waitUntil("abc 실행") { world.runner.started == ["a", "abc"] }
        #expect(third.partials.last?.map(\.title) == ["A1"])
        world.runner.finish("abc", titles: ["ABC1", "ABC2"])
        let final = try #require(await third.task?.value)
        #expect(final.map(\.title) == ["ABC1", "ABC2"])
        #expect(await first.task?.value == [])
        #expect(await second.task?.value == [])
    }

    @Test func sameInputJoinsRunningScript() async throws {
        let first = start("qwait", "x")
        await TestSupport.waitUntil("x 실행") { world.runner.started == ["x"] }
        first.task?.cancel()
        let again = start("qwait", "x")
        await TestSupport.waitUntil("안내 줄") { !again.partials.isEmpty }
        world.runner.finish("x", titles: ["X"])
        #expect(try #require(await again.task?.value).map(\.title) == ["X"])
        #expect(world.runner.started == ["x"], "같은 입력이면 다시 띄우지 않는다")
    }

    @Test func terminatePreviousKillsRunningScript() async throws {
        let first = start("qterm", "a")
        await TestSupport.waitUntil("a 실행") { world.runner.started == ["a"] }
        first.task?.cancel()
        await TestSupport.waitUntil("a 취소") { world.runner.cancelled == ["a"] }
        let second = start("qterm", "ab")
        await TestSupport.waitUntil("ab 실행") { world.runner.started == ["a", "ab"] }
        world.runner.finish("ab", titles: ["AB"])
        #expect(try #require(await second.task?.value).map(\.title) == ["AB"])
    }

    @Test func runningLineShowsPlaceholderTitleAndRunningSubtext() async throws {
        let probe = start("qwait", "rain")
        await TestSupport.waitUntil("안내 줄") { !probe.partials.isEmpty }
        let line = try #require(probe.partials.first?.first)
        #expect(line.title == "Search rain")
        #expect(line.subtitle == "Loading...")
        #expect(line.payload[WorkflowPayload.valid] == "0", "실행 중 안내 줄은 ↩ 로 실행하지 않는다")
        // 안내 줄은 실행보다 먼저 나온다: 시작하기 전에 끝내면 그 신호가 사라져 영원히 기다린다
        await TestSupport.waitUntil("rain 실행") { world.runner.started == ["rain"] }
        world.runner.finish("rain", titles: ["R"])
        #expect(try #require(await probe.task?.value).map(\.title) == ["R"])
    }

    @Test func runningLineFallsBackWhenRunningSubtextIsEmpty() async throws {
        let probe = start("qdelay", "z")
        await TestSupport.waitUntil("안내 줄") { !probe.partials.isEmpty }
        #expect(probe.partials.first?.first?.subtitle == WorkflowProvider.defaultRunningSubtitle)
        await TestSupport.waitUntil("z 실행") { world.runner.started == ["z"] }
        #expect(world.sleeps == [.milliseconds(300)], "사용자 지정 지연 3 = 300 ms")
        world.runner.finish("z", titles: ["Z"])
        _ = await probe.task?.value
    }

    @Test func previousResultsOfSameBindingStayInsteadOfRunningLine() async throws {
        let first = start("qwait", "a")
        await TestSupport.waitUntil("a 실행") { world.runner.started == ["a"] }
        world.runner.finish("a", titles: ["A1", "A2"])
        let shown = try #require(await first.task?.value)
        world.launcher.visibleItems = shown

        let second = start("qwait", "ab")
        await TestSupport.waitUntil("중간 결과") { !second.partials.isEmpty }
        #expect(second.partials.first?.map(\.title) == ["A1", "A2"], "같은 바인딩의 이전 결과가 보이면 그대로 둔다 (깜빡임 없음)")
        await TestSupport.waitUntil("ab 실행") { world.runner.started == ["a", "ab"] }
        world.runner.finish("ab", titles: ["AB"])
        #expect(try #require(await second.task?.value).map(\.title) == ["AB"])
    }
}
