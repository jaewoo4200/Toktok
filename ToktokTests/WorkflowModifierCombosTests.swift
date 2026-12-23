import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 수정키 조합·fn (workflows-10)과 파일 경로가 있는 워크플로 항목의 수정키 우선순위 (workflows-7)
@Suite("Workflow modifier combos")
@MainActor
final class WorkflowModifierCombosTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let registry: ActionRegistry
    private let workflow: InstalledWorkflow

    init() throws {
        let env = try WorkflowTestEnvironment()
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("mods"),
            name: "Mods Test",
            objects: [
                WorkflowPlist.scriptFilter("sf", keyword: "mods", script: "echo unused"),
                WorkflowPlist.script("cmdalt", "true"),
                WorkflowPlist.script("fn", "true"),
                WorkflowPlist.script("cmd", "true"),
            ],
            connections: ["sf": [
                WorkflowPlist.connection("cmdalt", modifiers: [.command, .option]),
                WorkflowPlist.connection("fn", modifiers: .function),
            ]]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.MODS", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.MODS"))
        store.setEnabled(true, for: workflow)
        let registry = ActionRegistry.makeDefault()
        WorkflowActions.register(in: registry, engine: WorkflowEngine(store: store))
        self.env = env
        self.store = store
        self.registry = registry
        self.workflow = workflow
    }

    deinit {
        env.cleanup()
    }

    private func item(path: String? = nil, mods: [String: Any]? = nil) -> SearchItem {
        var payload: [String: String] = [
            WorkflowPayload.workflowID: workflow.id,
            WorkflowPayload.objectUID: "sf",
            WorkflowPayload.arg: "a",
            WorkflowPayload.args: WorkflowPayload.encode(["a"]),
            WorkflowPayload.valid: "1",
            ActionRegistry.defaultActionPayloadKey: WorkflowRunAction.actionID,
        ]
        if let mods { payload[WorkflowPayload.mods] = WorkflowPayload.encode(mods) }
        return SearchItem(id: "wf:\(workflow.id):sf:x", title: "x", kind: .other, path: path, payload: payload)
    }

    @Test func everyCombinationHasAnExactTrigger() {
        #expect(WorkflowActions.modifierCombinations.count == 31)
        #expect(Array(WorkflowActions.modifierCombinations.prefix(5)) == [.command, .option, .control, .shift, .function], "한 개짜리가 먼저")
        let cmdAlt = ActionTrigger(command: true, option: true)
        #expect(registry.triggeredAction(for: item(), trigger: cmdAlt)?.id == "workflow.run.cmd+alt")
        #expect(registry.triggeredAction(for: item(), trigger: .command_) == nil, "⌘ 만 눌렀을 때는 ⌘⌥ 연결을 타지 않는다")
        #expect(registry.triggeredAction(for: item(), trigger: ActionTrigger(function: true))?.id == "workflow.run.fn")
        #expect(registry.triggeredAction(for: item(), trigger: ActionTrigger(option: true, function: true)) == nil)
    }

    @Test func modsKeyCombinationInItemPayloadIsHonored() {
        let withMods = item(mods: ["ctrl+shift": ["arg": ["c"], "subtitle": "⌃⇧ 부제"]])
        let trigger = ActionTrigger(control: true, shift: true)
        let action = registry.triggeredAction(for: withMods, trigger: trigger)
        #expect(action?.id == "workflow.run.ctrl+shift")
        #expect(action?.holdHint(for: withMods) == "⌃⇧ 부제")
        #expect(action?.shortcutHint == "⌃⇧↩")
    }

    @Test func workflowModifierWinsOverFileActionsForFileItems() throws {
        let file = env.scratch.appendingPathComponent("f.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        let fileItem = item(path: file.path, mods: ["cmd": ["arg": ["c"]]])
        #expect(registry.triggeredAction(for: fileItem, trigger: .command_)?.id == "workflow.run.cmd", "mods·연결이 있으면 워크플로가 먼저")
        #expect(registry.defaultAction(for: fileItem)?.id == WorkflowRunAction.actionID, "↩ 는 워크플로 실행")
        // 그 조합에 워크플로 경로가 없으면 파일 액션 (⌥ 경로 복사)
        #expect(registry.triggeredAction(for: fileItem, trigger: .option_)?.id == CopyPathAction().id)
        // → 액션 목록에 파일 액션도 보인다
        #expect(registry.actions(for: fileItem).contains { $0.id == RevealInFinderAction().id })
    }

    @Test func functionComboFallsBackWithoutFnForOtherItems() throws {
        let file = env.scratch.appendingPathComponent("plain.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        let plainFile = SearchItem(id: "file:x", title: "plain", kind: .file, path: file.path)
        let fnCommand = ActionTrigger(command: true, function: true)
        #expect(registry.triggeredAction(for: plainFile, trigger: fnCommand)?.id == RevealInFinderAction().id, "노트북 fn+⌘↩ 도 파일의 ⌘↩ (Finder 에서 보기)")
        #expect(registry.triggeredAction(for: item(), trigger: ActionTrigger(function: true))?.id == "workflow.run.fn", "fn 이 정의된 워크플로 항목은 fn 그대로")
        // 뷰 모델이 `.plain`·`.command_` 와 직접 비교하기 전에 쓰는 정규화도 같은 규칙
        #expect(registry.normalizedTrigger(ActionTrigger(function: true), for: plainFile) == .plain)
        #expect(registry.normalizedTrigger(fnCommand, for: plainFile) == .command_)
        #expect(registry.normalizedTrigger(ActionTrigger(function: true), for: item()) == ActionTrigger(function: true))
        #expect(registry.normalizedTrigger(ActionTrigger(function: true), for: nil) == .plain)
        #expect(registry.normalizedTrigger(.option_, for: plainFile) == .option_)
    }

    @Test func triggerReadsFunctionKeyButNotFromKeypad() {
        #expect(ActionTrigger(modifierFlags: [.function]).function)
        #expect(ActionTrigger(modifierFlags: [.function, .numericPad]).function, "노트북의 fn+↩ 는 키패드 엔터로 온다")
        #expect(ActionTrigger(modifierFlags: [.command, .option, .function]) == ActionTrigger(command: true, option: true, function: true))
        #expect(ActionTrigger(command: true, option: true, function: true).keyCapLabel == "⌥⌘fn")
        #expect(ActionTrigger([.control, .shift]).alfredModifiers == [.control, .shift])
    }
}
