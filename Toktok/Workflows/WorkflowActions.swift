import AppKit
import ToktokCore

/// 워크플로 결과 항목의 액션들. `ActionRegistry.makeDefault()` 뒤에 `WorkflowActions.register(in:)` 으로 붙인다 (AppDelegate).
@MainActor
enum WorkflowActions {
    static func register(in registry: ActionRegistry, engine: WorkflowEngine = .shared) {
        registry.register(WorkflowRunAction(engine: engine), trigger: .plain)
        // 수정키 조합마다 (⌘ ⌥ ⌃ ⇧ fn 과 그 조합 전부. 정확히 그 조합을 눌렀을 때만, workflows-10)
        for modifiers in modifierCombinations {
            let trigger = ActionTrigger(modifiers)
            // 파일 경로가 있는 워크플로 항목(File Filter, type:file)도 그 조합의 연결·mods 가 파일 액션(⌘ Finder 에서 보기 등)보다 먼저
            registry.register(WorkflowModifierAction(modifiers: modifiers, hint: trigger.keyCapLabel + "↩", engine: engine), trigger: trigger, first: true)
        }
        registry.register(WorkflowCopyTextAction())
        // 큰 글자는 공용 LargeTypeAction(⌘L)이 맡는다. WorkflowProvider 가 text.largetype(없으면 arg)을 payload["largeType"] 에 싣는다.
        registry.register(WorkflowQuickLookAction())
    }

    static func isWorkflowItem(_ item: SearchItem) -> Bool {
        item.payload[WorkflowPayload.workflowID] != nil
    }

    /// ⌘ ⌥ ⌃ ⇧ fn 의 빈 것이 아닌 모든 조합. 적게 누르는 조합이 먼저, 같은 수면 ⌘ ⌥ ⌃ ⇧ fn 순 (→ 액션 목록의 순서)
    static let modifierCombinations: [AlfredModifiers] = {
        let single: [AlfredModifiers] = [.command, .option, .control, .shift, .function]
        let masks = (1..<(1 << single.count)).sorted { lhs, rhs in
            lhs.nonzeroBitCount == rhs.nonzeroBitCount ? lhs < rhs : lhs.nonzeroBitCount < rhs.nonzeroBitCount
        }
        return masks.map { mask in
            var combo = AlfredModifiers()
            for (index, modifier) in single.enumerated() where mask & (1 << index) != 0 { combo.insert(modifier) }
            return combo
        }
    }()
}

extension ActionTrigger {
    /// 워크플로 연결·mods 의 수정키 → 런처의 키 조합
    init(_ modifiers: AlfredModifiers) {
        self.init(
            command: modifiers.contains(.command),
            option: modifiers.contains(.option),
            control: modifiers.contains(.control),
            shift: modifiers.contains(.shift),
            function: modifiers.contains(.function)
        )
    }

    /// 런처의 키 조합 → 워크플로 수정키
    var alfredModifiers: AlfredModifiers {
        var result = AlfredModifiers()
        if command { result.insert(.command) }
        if option { result.insert(.option) }
        if control { result.insert(.control) }
        if shift { result.insert(.shift) }
        if function { result.insert(.function) }
        return result
    }
}

/// ↩: 출발 객체의 수정키 없는 연결을 따라 실행
@MainActor
final class WorkflowRunAction: ItemAction {
    static let actionID = "workflow.run"

    let id = WorkflowRunAction.actionID
    let title = "워크플로 실행"
    let symbol = "play.fill"
    let shortcutHint: String? = "↩"
    private let engine: WorkflowEngine

    init(engine: WorkflowEngine) {
        self.engine = engine
    }

    func canHandle(_ item: SearchItem) -> Bool {
        WorkflowActions.isWorkflowItem(item) && item.payload[WorkflowPayload.valid] != "0"
    }

    func perform(_ item: SearchItem) async throws {
        try engine.run(item: item, modifiers: [])
    }
}

/// ⌘↩ / ⌥↩ / ⌃↩ / ⇧↩: 그 수정키의 연결(또는 항목 mods)로 실행. 해당 경로가 있는 항목에만 나타난다.
/// 수정키를 누르고 있을 때의 힌트는 항목 mods 의 subtitle(없으면 연결의 modifiersubtext)이다 (Alfred 와 같다).
@MainActor
final class WorkflowModifierAction: ItemAction {
    let id: String
    let title = "워크플로 실행"
    let symbol = "play"
    let shortcutHint: String?
    private let modifiers: AlfredModifiers
    private let engine: WorkflowEngine

    init(modifiers: AlfredModifiers, hint: String, engine: WorkflowEngine) {
        self.modifiers = modifiers
        self.shortcutHint = hint
        self.id = "workflow.run.\(modifiers.modsKey)"
        self.engine = engine
    }

    func canHandle(_ item: SearchItem) -> Bool {
        WorkflowActions.isWorkflowItem(item) && engine.isValid(item, modifiers: modifiers) && engine.hasPath(for: item, modifiers: modifiers)
    }

    func perform(_ item: SearchItem) async throws {
        try engine.run(item: item, modifiers: modifiers)
    }

    func holdHint(for item: SearchItem) -> String? {
        engine.modifierSubtitle(for: item, modifiers: modifiers)
    }
}

/// 항목의 복사 텍스트(`text.copy`, 없으면 arg)를 클립보드에
@MainActor
final class WorkflowCopyTextAction: ItemAction {
    let id = "workflow.copy"
    let title = "복사"
    let symbol = "doc.on.doc"
    let shortcutHint: String? = nil

    func canHandle(_ item: SearchItem) -> Bool {
        WorkflowActions.isWorkflowItem(item) && !(Self.text(of: item).isEmpty)
    }

    func perform(_ item: SearchItem) async throws {
        Pasteboard.copy(Self.text(of: item))
    }

    static func text(of item: SearchItem) -> String {
        item.payload[WorkflowPayload.copyText] ?? item.payload[WorkflowPayload.arg] ?? ""
    }
}

/// quicklookurl 을 브라우저(또는 파일이면 기본 앱)로 열기
@MainActor
final class WorkflowQuickLookAction: ItemAction {
    let id = "workflow.quicklook"
    let title = "미리보기 링크 열기"
    let symbol = "eye"
    let shortcutHint: String? = nil

    func canHandle(_ item: SearchItem) -> Bool {
        url(of: item) != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let url = url(of: item), NSWorkspace.shared.open(url) else { throw ActionError.failed("열 수 없습니다") }
    }

    private func url(of item: SearchItem) -> URL? {
        guard let raw = item.payload[WorkflowPayload.quickLookURL], !raw.isEmpty else { return nil }
        if raw.hasPrefix("/") || raw.hasPrefix("~") { return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath) }
        return URL(string: raw)
    }
}
