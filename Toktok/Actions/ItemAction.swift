import AppKit
import ToktokCore

/// 액션의 분류 (SPEC F-40). 액션 목록의 묶음과 드래그 휠(F-30)의 그룹에 쓴다.
enum ActionCategory: String, CaseIterable, Sendable {
    /// 열기, 보기, 복사, 전화 등 대상에 적용하는 일반 동작 (F-06, F-33)
    case action
    /// 압축, 이름 바꾸기 등 파일 도구 (F-32)
    case tool
    /// 형식 변환 (F-31)
    case convert
}

/// 결과 항목에 적용하는 동작 (SPEC F-06, F-40 액션 엔진). 검색창의 Enter / 수정키+Enter / → 액션 목록이 모두 같은 레지스트리를 쓴다.
/// 파일에 적용하는 액션은 `FileAction` 으로 구현하면 ItemAction 이 자동으로 따라온다 (FileAction.swift).
@MainActor
protocol ItemAction: AnyObject {
    var id: String { get }
    var title: String { get }
    /// SF Symbol 이름
    var symbol: String { get }
    /// 단축키 표시용 (예: "⌘↩"). nil 이면 표시 안 함.
    var shortcutHint: String? { get }
    var category: ActionCategory { get }
    func canHandle(_ item: SearchItem) -> Bool
    func perform(_ item: SearchItem) async throws
    /// 수정키를 누르고 있을 때 선택된 줄의 부제에 액션 이름 뒤에 덧붙일 설명 (예: 경로 복사 → 전체 경로). nil 이면 이름만.
    func holdHint(for item: SearchItem) -> String?
    /// 실행에 성공하면 그 항목을 고른 것으로 학습에 남기는지 (기본 true). 기록 지우기처럼 항목을 없애는 액션은 false.
    var recordsUsage: Bool { get }
    /// 검색창에서 실행할 때 시작하자마자 런처를 닫는지 (기본 false). 오래 기다릴 수 있는 액션(다른 앱 자동화)은 true:
    /// 결과를 기다리는 동안 런처가 열려 있지 않고, 실패는 알림으로 보인다 (`LauncherController.perform`).
    func closesLauncherBeforeRunning(_ item: SearchItem) -> Bool
}

extension ItemAction {
    var category: ActionCategory { .action }
    func holdHint(for item: SearchItem) -> String? { nil }
    var recordsUsage: Bool { true }
    func closesLauncherBeforeRunning(_ item: SearchItem) -> Bool { false }
}

/// 키 조합 → 액션 매핑에 쓰는 수정키 집합
struct ActionTrigger: Hashable {
    var command = false
    var option = false
    var control = false
    var shift = false
    /// fn (Globe). 워크플로 mods 의 "fn" 조합에 쓴다 (workflows-10)
    var function = false

    static let plain = ActionTrigger()

    /// fn 을 뺀 같은 조합
    var removingFunction: ActionTrigger {
        var copy = self
        copy.function = false
        return copy
    }
    static let command_ = ActionTrigger(command: true)
    static let option_ = ActionTrigger(option: true)
    static let control_ = ActionTrigger(control: true)

    /// 키캡 표기 (⌃⌥⇧⌘ 순서). plain 은 빈 문자열.
    var keyCapLabel: String {
        var label = ""
        if control { label += "⌃" }
        if option { label += "⌥" }
        if shift { label += "⇧" }
        if command { label += "⌘" }
        if function { label += "fn" }
        return label
    }
}

enum ActionError: LocalizedError {
    case noPath
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noPath: return "경로가 없는 항목입니다."
        case .failed(let s): return s
        }
    }
}

/// 액션 레지스트리 (SPEC F-40). 검색창(F-06)과 드래그 휠(F-30)이 같은 인스턴스를 쓴다.
///
/// 규칙:
/// - 같은 수정키 조합에 여러 액션을 등록할 수 있다 (⌘↩: 파일은 Finder 에서 보기, 연락처는 문자). 항목을 처리할 수 있는 첫 번째가 실행된다.
/// - 항목의 기본 액션(↩): `payload["defaultAction"]` 에 적힌 액션 → plain 트리거에 등록된 액션 → 적용 가능한 첫 액션 순.
@MainActor
final class ActionRegistry {
    /// 항목 payload 에서 기본 액션 ID 를 읽는 키 (예: `sms 홍길동` 의 연락처 항목은 "sms")
    static let defaultActionPayloadKey = "defaultAction"

    private(set) var actions: [ItemAction] = []
    /// Enter 와 조합되는 수정키별 액션 ID 들 (등록 순)
    private(set) var triggerMap: [ActionTrigger: [String]] = [:]

    /// - Parameter first: 그 조합에서 먼저 물어볼 액션으로 넣는다 (워크플로 수정키 실행이 같은 항목의 파일 액션보다 먼저, workflows-7)
    func register(_ action: ItemAction, trigger: ActionTrigger? = nil, first: Bool = false) {
        actions.append(action)
        guard let trigger else { return }
        if first {
            triggerMap[trigger, default: []].insert(action.id, at: 0)
        } else {
            triggerMap[trigger, default: []].append(action.id)
        }
    }

    /// 항목에 적용 가능한 액션들. → 액션 목록의 순서: ↩ 기본 액션이 맨 앞, 그 다음 등록 순서, 큰 글자는 맨 끝.
    /// 변환 메뉴처럼 입력에 따라 펼쳐지는 액션은 먼저 펼친다 (ActionMenus.swift).
    /// (여섯 기능이 각자 등록 순서를 정했으므로 등록 순서만으로는 첫 줄이 ↩ 와 다를 수 있다.)
    func actions(for item: SearchItem) -> [ItemAction] {
        var applicable = applicableActions(for: item)
        if let url = item.url { applicable = Self.expand(applicable, for: [url]) }
        let primary = defaultAction(for: item)
        var ordered: [ItemAction] = []
        if let primary { ordered.append(primary) }
        ordered += applicable.filter { $0 !== primary && $0.id != LargeTypeAction.actionID }
        ordered += applicable.filter { $0 !== primary && $0.id == LargeTypeAction.actionID }
        return ordered
    }

    /// 항목을 처리할 수 있는 액션들 (등록 순서 그대로)
    private func applicableActions(for item: SearchItem) -> [ItemAction] {
        actions.filter { $0.canHandle(item) }
    }

    /// 수정키 조합에 등록된 액션 중 항목을 처리할 수 있는 첫 번째. 없으면 nil.
    func triggeredAction(for item: SearchItem, trigger: ActionTrigger) -> ItemAction? {
        for id in triggerMap[trigger] ?? [] {
            if let action = actions.first(where: { $0.id == id }), action.canHandle(item) { return action }
        }
        // fn 은 워크플로 mods 에 fn 조합이 정의된 항목에서만 뜻이 있다: 그 밖에는 fn 을 뺀 조합으로 (노트북의 fn+⌘↩ = ⌘↩)
        if trigger.function {
            return triggeredAction(for: item, trigger: trigger.removingFunction)
        }
        return nil
    }

    /// 눌린 조합을 항목에 맞게 고른다: fn 은 그 조합에 정확히 매인 액션(워크플로 mods 의 fn)이 그 항목을 처리할 때만 남기고,
    /// 그 밖에는 fn 을 뺀 조합으로 본다. 그래야 `.plain`·`.command_` 와 직접 비교하는 자리(탐색 폴더 들어가기, 자동완성, 연락처 카드)가
    /// 노트북의 fn+↩ 에서도 ↩ 와 같게 동작한다.
    func normalizedTrigger(_ trigger: ActionTrigger, for item: SearchItem?) -> ActionTrigger {
        guard trigger.function else { return trigger }
        if let item, hasExactAction(for: item, trigger: trigger) { return trigger }
        return trigger.removingFunction
    }

    /// 대체 조합을 찾지 않고, 정확히 그 조합에 등록된 액션이 항목을 처리하는지
    private func hasExactAction(for item: SearchItem, trigger: ActionTrigger) -> Bool {
        (triggerMap[trigger] ?? []).contains { id in actions.contains { $0.id == id && $0.canHandle(item) } }
    }

    /// 항목의 기본 액션 (↩)
    func defaultAction(for item: SearchItem) -> ItemAction? {
        if let id = item.payload[Self.defaultActionPayloadKey],
           let action = actions.first(where: { $0.id == id }), action.canHandle(item) {
            return action
        }
        // 큰 글자는 모든 항목에 적용되므로 ↩ 의 대체 액션으로는 고르지 않는다 (⌘L·액션 목록으로만)
        return triggeredAction(for: item, trigger: .plain) ?? applicableActions(for: item).first { $0.id != LargeTypeAction.actionID }
    }

    /// 수정키 조합으로 결정되는 액션. 그 조합에 맞는 게 없으면 기본 액션.
    func action(for item: SearchItem, trigger: ActionTrigger) -> ItemAction? {
        if trigger != .plain, let action = triggeredAction(for: item, trigger: trigger) {
            return action
        }
        return defaultAction(for: item)
    }

    /// 파일 URL 들에 적용 가능한 파일 액션 (드래그 휠 F-30 용). category 를 주면 그 분류만.
    func fileActions(for urls: [URL], category: ActionCategory? = nil) -> [FileAction] {
        let applicable = actions.filter { action in
            guard let file = action as? FileAction else { return false }
            return (category == nil || file.category == category) && file.canHandle(urls)
        }
        return Self.expand(applicable, for: urls).compactMap { $0 as? FileAction }
    }

    static func makeDefault() -> ActionRegistry {
        let r = ActionRegistry()
        // 파일 (F-06)
        r.register(OpenAction(), trigger: .plain)
        r.register(RevealInFinderAction(), trigger: .command_)
        r.register(CopyPathAction(), trigger: .option_)
        r.register(OpenInTerminalAction(), trigger: .control_)
        r.register(MoveToTrashAction())
        // 다음으로 열기·파일 복사·정보 가져오기·메일로 보내기 (alfred-4, features-11), 앱의 최근 문서 (results-nav-17)
        FileExtraActions.register(in: r)
        RecentDocumentsActions.register(in: r)
        // 연락처 (F-07): ↩ 카드, ⌘↩ 문자, ⌥↩ 번호 복사. 전화 걸기는 카드(설정)·액션 목록·`call` 키워드로.
        r.register(ShowContactCardAction(), trigger: .plain)
        r.register(CallAction())
        r.register(SendMessageAction(), trigger: .command_)
        r.register(CopyPhoneNumberAction(), trigger: .option_)
        r.register(ShowInContactsAction())
        // 웹 검색 (F-09)
        r.register(OpenURLAction())
        r.register(CopyURLAction(), trigger: .option_)
        // Caffeinate (F-08)
        r.register(CaffeinateAction())
        // 톡톡 설정 (SettingsProvider)
        r.register(OpenSettingsAction())
        // 클립보드 기록 (F-13)
        r.registerClipboardActions()
        // 계산기·시스템 명령·사전·북마크·스니펫·터미널·큰 글자 (FeatureActions.swift)
        FeatureActions.register(in: r)
        IntegrationActions.register(in: r)
        ConversionActions.register(in: r)
        return r
    }
}
