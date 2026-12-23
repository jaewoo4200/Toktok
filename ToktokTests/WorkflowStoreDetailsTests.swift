import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 워크플로 핫키 조합 지정(workflows-9)과 폴더 감시(leftovers-10). 임시 폴더와 전용 UserDefaults 만 쓴다.
@Suite("WorkflowStore hotkey overrides and folder watching")
@MainActor
final class WorkflowStoreDetailsTests {
    private let env: WorkflowTestEnvironment

    init() throws {
        env = try WorkflowTestEnvironment()
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("keys"),
            name: "Keys",
            objects: [
                WorkflowPlist.hotkey("unset", keyCode: 0, modifiers: [], keyString: ""),
                WorkflowPlist.hotkey("set", keyCode: 40, modifiers: [.command, .option], keyString: "K"),
            ]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.KEYS", info: info))
    }

    deinit {
        env.cleanup()
    }

    private func candidate(_ store: WorkflowStore, _ uid: String) throws -> HotkeyCandidate {
        try #require(store.hotkeyCandidates.first { $0.objectUID == uid })
    }

    // MARK: - workflows-9

    @Test func userAssignedComboIsUsedAndPersistedWithoutTouchingPlist() throws {
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.KEYS"))
        store.setEnabled(true, for: workflow)
        let unset = try candidate(store, "unset")
        #expect(unset.trigger.combo == nil, "Alfred 에서 키를 정하지 않은 핫키")

        let combo = HotkeyCombo(keyCode: 0, modifiers: [.control, .option]) // ⌃⌥A (키 코드 0 도 키다)
        store.setHotkeyOverride(combo, id: unset.id, trigger: unset.trigger)
        #expect(try candidate(store, "unset").trigger.combo == combo)
        #expect(try candidate(store, "unset").trigger.displayString == "⌃⌥A")

        // 다시 읽어도 남는다, plist 는 그대로
        let reopened = env.makeStore()
        #expect(try candidate(reopened, "unset").trigger.combo == combo)
        let plist = try String(contentsOf: env.alfredFolder.appendingPathComponent("user.workflow.KEYS/info.plist"), encoding: .utf8)
        #expect(!plist.contains("262144"), "info.plist 를 고치지 않는다")
    }

    @Test func clearingAndRestoringPlistCombo() throws {
        let store = env.makeStore()
        store.setEnabled(true, for: try #require(store.workflow(id: "alfred:user.workflow.KEYS")))
        let set = try candidate(store, "set")
        let plistCombo = try #require(set.trigger.combo)
        store.setHotkeyOverride(nil, id: set.id, trigger: set.trigger)
        #expect(try candidate(store, "set").trigger.combo == nil, "지우기 = 키 없음")
        #expect(store.hasHotkeyOverride(id: set.id))
        store.setHotkeyOverride(plistCombo, id: set.id, trigger: set.trigger)
        #expect(!store.hasHotkeyOverride(id: set.id), "plist 와 같은 조합이면 덮어쓰기를 지운다")
        #expect(try candidate(store, "set").trigger.combo == plistCombo)
    }

    @Test func controllerRegistersUserAssignedCombo() async throws {
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.KEYS"))
        let registrar = FakeHotkeyRegistrar()
        let controller = WorkflowHotkeyController(
            store: store, engine: WorkflowEngine(store: store), registrar: registrar,
            frontmostBundleID: { nil }, workspaceCenter: NotificationCenter()
        )
        controller.start()
        defer { controller.stop() }
        store.setEnabled(true, for: workflow)
        let unset = try candidate(store, "unset")
        let combo = HotkeyCombo(keyCode: 11, modifiers: [.command, .shift])
        store.setHotkeyOverride(combo, id: unset.id, trigger: unset.trigger)
        await TestSupport.waitUntil("새 조합 등록") { registrar.combos.contains(combo) }
    }

    // MARK: - leftovers-10

    @Test(arguments: [
        ("/w/user.workflow.A", true),
        ("/w/user.workflow.A/info.plist", true),
        ("/w/user.workflow.A/cache/x.json", false),
        ("/w/user.workflow.A/icon.png", false),
        ("/private/w/user.workflow.A/info.plist", true),
        ("/elsewhere/info.plist", false),
        ("/resolved/user.workflow.B/info.plist", true),
    ])
    func relevantChanges(path: String, expected: Bool) {
        #expect(WorkflowFolderWatcher.isRelevant(path, rootPaths: ["/w", "/resolved"]) == expected)
    }

    @Test func watchablePathClimbsAtMostTwoLevelsAndAvoidsBroadFolders() throws {
        let base = env.root.standardizedFileURL
        let tree = base.appendingPathComponent("tree", isDirectory: true)
        let home = base.appendingPathComponent("home/user", isDirectory: true)
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library"), withIntermediateDirectories: true)
        let watch = { (url: URL) in WorkflowFolderWatcher.watchablePath(for: url, home: home) }
        #expect(watch(tree) == tree.path, "있는 뿌리는 그대로")
        #expect(watch(tree.appendingPathComponent("a")) == tree.path, "한 단계 위")
        #expect(watch(tree.appendingPathComponent("a/b")) == tree.path, "두 단계 위")
        #expect(watch(tree.appendingPathComponent("a/b/c")) == nil, "세 단계 넘게 없으면 걸지 않는다 (다음 reload 때 다시)")
        #expect(watch(home.appendingPathComponent("Library")) == home.appendingPathComponent("Library").path, "홈 아래의 있는 폴더는 된다")
        #expect(watch(home.appendingPathComponent("Workflows")) == nil, "올라가 닿은 곳이 홈이면 걸지 않는다")
        #expect(watch(home) == nil)
        #expect(watch(base.appendingPathComponent("home")) == nil, "홈의 조상도")
        #expect(watch(base) == nil)
        #expect(watch(URL(fileURLWithPath: "/")) == nil)
        #expect(watch(URL(fileURLWithPath: "/Volumes/toktok-no-such-disk-\(env.token)")) == nil, "/Volumes 로 올라가면 걸지 않는다")
        #expect(WorkflowFolderWatcher.watchablePaths(for: [tree.appendingPathComponent("a"), tree, tree.appendingPathComponent("a/b/c")], home: home) == [tree.path], "겹치면 하나, 못 거는 것은 뺀다")
    }

    @Test func watcherPicksUpInstallFolderCreatedLater() async throws {
        let later = env.root.appendingPathComponent("Later Workflows", isDirectory: true)
        let store = WorkflowStore(defaults: env.defaults, toktokWorkflowsFolder: later, alfredWorkflowsFolder: env.alfredFolder)
        store.startWatchingFolders(debounce: .milliseconds(100))
        defer { store.stopWatchingFolders() }
        #expect(store.workflows.count == 1)
        // 설치 폴더가 나중에 생기고 그 안에 워크플로가 생겨도 따라간다 (없던 뿌리는 부모를 본다)
        try FileManager.default.createDirectory(at: later, withIntermediateDirectories: true)
        try WorkflowFixture(dirName: "toktok.later", info: WorkflowPlist.workflow(bundleID: env.bundleID("later"), name: "Later", objects: [])).write(into: later)
        await TestSupport.waitUntil(timeout: .seconds(8), "나중에 생긴 폴더의 워크플로") { store.workflows.contains { $0.name == "Later" } }
    }

    @Test func storeReloadsWhenWorkflowIsAddedOrChanged() async throws {
        let store = env.makeStore()
        store.startWatchingFolders(debounce: .milliseconds(100))
        defer { store.stopWatchingFolders() }
        #expect(store.isWatchingFolders)
        #expect(store.workflows.count == 1)
        try env.write(WorkflowFixture(dirName: "user.workflow.NEW", info: WorkflowPlist.workflow(bundleID: env.bundleID("new"), name: "New One", objects: [])))
        await TestSupport.waitUntil(timeout: .seconds(8), "새 워크플로 읽기") { store.workflows.count == 2 }

        let renamed = WorkflowPlist.workflow(bundleID: env.bundleID("new"), name: "Renamed", objects: [])
        try WorkflowPlist.data(renamed).write(to: env.alfredFolder.appendingPathComponent("user.workflow.NEW/info.plist"))
        await TestSupport.waitUntil(timeout: .seconds(8), "info.plist 변경 반영") { store.workflows.contains { $0.name == "Renamed" } }
    }
}
