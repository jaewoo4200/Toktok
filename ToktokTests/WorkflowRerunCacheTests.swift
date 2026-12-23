import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 스크립트 필터 출력의 rerun(workflows-11), uid 학습 정렬·skipknowledge·cache.seconds/loosereload(workflows-12).
/// 가짜 실행기·가짜 시계·붙잡아 두는 sleep 으로 시간에 기대지 않는다.
@Suite("WorkflowProvider rerun and cache")
@MainActor
final class WorkflowRerunCacheTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let world = FakeProviderWorld()
    private var counts: [String: Int] = [:]
    private var provider: WorkflowProvider!
    private let workflow: InstalledWorkflow

    init() throws {
        let env = try WorkflowTestEnvironment()
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("rerun"),
            name: "Rerun Test",
            objects: [
                WorkflowPlist.object("af", "alfred.workflow.input.scriptfilter", [
                    "keyword": "af",
                    "withspace": true,
                    "argumenttype": 1,
                    "script": "echo unused",
                    "scriptargtype": 1,
                    "type": 0,
                    "queuemode": 1,
                    "queuedelaymode": 0,
                    "alfredfiltersresults": true,
                ]),
                WorkflowPlist.object("sf", "alfred.workflow.input.scriptfilter", [
                    "keyword": "rr",
                    "withspace": true,
                    "argumenttype": 1,
                    "script": "echo unused",
                    "scriptargtype": 1,
                    "type": 0,
                    "queuemode": 1,
                    "queuedelaymode": 0,
                ]),
            ]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.RERUN", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.RERUN"))
        store.setEnabled(true, for: workflow)
        self.env = env
        self.store = store
        self.workflow = workflow
        provider = WorkflowProvider(store: store, usageCount: { [unowned self] in self.counts[$0] ?? 0 }, dependencies: world.dependencies)
    }

    deinit {
        env.cleanup()
    }

    private func query(_ text: String) -> ParsedQuery {
        ParsedQuery(raw: "rr \(text)", mode: .keyword("rr"), text: text)
    }

    private func search(_ text: String, finishing stdout: String? = nil) async -> [SearchItem] {
        let started = world.runner.started.count
        let task = Task { [provider] in await provider!.search(query(text), limit: 20) }
        if let stdout {
            await TestSupport.waitUntil("실행") { self.world.runner.started.count == started + 1 }
            world.runner.finish(text, stdout: stdout)
        }
        return await task.value
    }

    private func itemID(_ uid: String) -> String { "wf:\(workflow.id):sf:\(uid)" }

    // MARK: - rerun (workflows-11)

    @Test func rerunRefreshesSameQueryWithSessionVariables() async throws {
        world.holdsSleeps = true
        world.launcher.currentQuery = "rr x"
        let first = await search("x", finishing: #"{"rerun": 0.5, "variables": {"page": "2"}, "items": [{"title": "A"}]}"#)
        #expect(first.map(\.title) == ["A"])
        await TestSupport.waitUntil("rerun 타이머") { self.world.heldSleepCount == 1 }
        #expect(world.sleeps.last == .milliseconds(500))
        world.releaseSleeps()
        await TestSupport.waitUntil("다시 검색 요청") { self.world.launcher.refreshRequests == ["rr x"] }

        // 코디네이터가 같은 질의로 다시 부른다: 세션 변수가 환경으로 넘어간다
        let second = await search("x", finishing: #"{"items": [{"title": "B"}]}"#)
        #expect(second.map(\.title) == ["B"])
        #expect(world.runner.requests.last?.environment["page"] == "2")
        #expect(world.runner.requests.first?.environment["page"] == nil)
    }

    @Test func rerunStopsWhenQueryChangesOrLauncherHides() async throws {
        world.holdsSleeps = true
        world.launcher.currentQuery = "rr y"
        _ = await search("y", finishing: #"{"rerun": 9, "items": [{"title": "Y"}]}"#)
        await TestSupport.waitUntil("rerun 타이머") { self.world.heldSleepCount == 1 }
        #expect(world.sleeps.last == .milliseconds(5000), "rerun 은 5초까지")
        // 양성 신호: 풀어 준 rerun 타이머 작업이 끝까지 돌았다 (고정 시간을 기다리지 않는다). 그 뒤에 다시 검색 요청이 없는지 본다.
        let changedQueryTimer = try #require(provider.rerunTasks.values.first)
        world.launcher.currentQuery = "rr yz"
        world.releaseSleeps()
        await changedQueryTimer.value
        #expect(world.launcher.refreshRequests.isEmpty, "질의가 바뀌었으면 다시 검색하지 않는다")

        world.launcher.currentQuery = "rr y"
        _ = await search("y", finishing: #"{"rerun": 0.05, "items": [{"title": "Y"}]}"#)
        await TestSupport.waitUntil("rerun 타이머") { self.world.heldSleepCount == 1 }
        #expect(world.sleeps.last == .milliseconds(100), "rerun 은 0.1초부터")
        // 닫힘 처리가 작업 목록을 비우므로 닫기 전에 잡아 둔다
        let hiddenTimer = try #require(provider.rerunTasks.values.first)
        world.launcher.hide()
        world.releaseSleeps()
        await hiddenTimer.value
        #expect(world.launcher.refreshRequests.isEmpty, "런처가 닫히면 멈춘다")
    }

    @Test func sessionVariablesCarryToNextKeystrokeUntilLauncherHides() async throws {
        _ = await search("a", finishing: #"{"variables": {"page": "2"}, "items": [{"title": "A"}]}"#)
        _ = await search("ab", finishing: #"{"items": [{"title": "AB"}]}"#)
        #expect(world.runner.requests.last?.environment["page"] == "2", "같은 세션의 다음 실행에 넘긴다")
        world.launcher.hide()
        world.launcher.isLauncherVisible = true
        _ = await search("abc", finishing: #"{"items": [{"title": "ABC"}]}"#)
        #expect(world.runner.requests.last?.environment["page"] == nil, "런처를 닫으면 지운다")
    }

    // MARK: - uid 학습 (workflows-12)

    @Test func itemsWithUIDAreOrderedByLearnedSelections() async throws {
        counts[itemID("c")] = 5
        counts[itemID("b")] = 1
        counts[itemID("item0")] = 99 // uid 없는 항목의 위치 ID 는 학습에 쓰지 않는다
        let json = #"{"items": [{"title": "none"}, {"uid": "a", "title": "A"}, {"uid": "b", "title": "B"}, {"uid": "c", "title": "C"}]}"#
        let items = await search("u", finishing: json)
        #expect(items.map(\.title) == ["C", "B", "none", "A"])
    }

    @Test func skipKnowledgeKeepsScriptOrder() async throws {
        counts[itemID("c")] = 5
        let json = #"{"skipknowledge": true, "items": [{"uid": "a", "title": "A"}, {"uid": "c", "title": "C"}]}"#
        let items = await search("k", finishing: json)
        #expect(items.map(\.title) == ["A", "C"])
    }

    @Test func alfredFiltersResultsCacheKeepsLearnedOrderAndRerun() async throws {
        counts["wf:\(workflow.id):af:b"] = 3
        world.holdsSleeps = true
        world.launcher.currentQuery = "af a"
        let query = ParsedQuery(raw: "af a", mode: .keyword("af"), text: "a")
        let first = Task { [provider] in await provider!.search(query, limit: 20) }
        await TestSupport.waitUntil("실행") { self.world.runner.started.count == 1 }
        world.runner.finish("a", stdout: #"{"rerun": 1, "items": [{"uid": "a", "title": "Alpha"}, {"uid": "b", "title": "Able"}]}"#)
        #expect(await first.value.map(\.title) == ["Able", "Alpha"])
        await TestSupport.waitUntil("rerun 타이머") { self.world.heldSleepCount == 1 }
        // 60초 캐시를 쓰는 다음 키 입력도 학습 순서와 rerun 을 지킨다
        world.launcher.currentQuery = "af ab"
        let cached = await provider.search(ParsedQuery(raw: "af ab", mode: .keyword("af"), text: "ab"), limit: 20)
        #expect(cached.map(\.title) == ["Able"])
        #expect(world.runner.started.count == 1, "캐시를 쓴다")
        await TestSupport.waitUntil("캐시에서도 rerun") { self.world.heldSleepCount == 2 }
        world.releaseSleeps()
        await TestSupport.waitUntil("다시 검색 요청") { self.world.launcher.refreshRequests == ["af ab"] }
        // rerun 검색은 캐시를 쓰지 않고 스크립트를 다시 돌린다
        let rerun = Task { [provider] in await provider!.search(ParsedQuery(raw: "af ab", mode: .keyword("af"), text: "ab"), limit: 20) }
        await TestSupport.waitUntil("다시 실행") { self.world.runner.started.count == 2 }
        world.runner.finish("ab", stdout: #"{"items": [{"uid": "b", "title": "Able"}]}"#)
        #expect(await rerun.value.map(\.title) == ["Able"])
    }

    // MARK: - cache (workflows-12)

    @Test func cachedOutputIsReusedWhileFresh() async throws {
        _ = await search("c", finishing: #"{"cache": {"seconds": 30}, "items": [{"title": "C1"}]}"#)
        world.now = world.now.addingTimeInterval(10)
        #expect(await search("c").map(\.title) == ["C1"], "30초 안에는 스크립트를 다시 돌리지 않는다")
        #expect(world.runner.started == ["c"])
        world.now = world.now.addingTimeInterval(25)
        let fresh = await search("c", finishing: #"{"items": [{"title": "C2"}]}"#)
        #expect(fresh.map(\.title) == ["C2"])
        #expect(world.runner.started == ["c", "c"])
    }

    @Test func looseReloadShowsCacheFirstThenReplaces() async throws {
        _ = await search("l", finishing: #"{"cache": {"seconds": 60, "loosereload": true}, "items": [{"title": "Old"}]}"#)
        var partials: [[String]] = []
        let task = Task { [provider] in
            await provider!.search(query("l"), limit: 20) { partials.append($0.map(\.title)) }
        }
        await TestSupport.waitUntil("다시 실행") { self.world.runner.started.count == 2 }
        #expect(partials.first == ["Old"], "캐시를 먼저 보인다")
        world.runner.finish("l", stdout: #"{"items": [{"title": "New"}]}"#)
        #expect(await task.value.map(\.title) == ["New"])
    }
}
