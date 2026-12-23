import AppKit
import Observation
import ToktokCore

/// 전역 핫키가 여는 쪽 (런처). 테스트는 가짜를 넣는다.
@MainActor
protocol ClipboardViewerPresenting: AnyObject {
    var isVisible: Bool { get }
    /// 지금 검색창의 글자
    var currentQuery: String { get }
    /// 런처를 `query` 로 연다 (이미 보이면 질의만 바꾼다. nil 이면 평소처럼 연다)
    func show(source: LauncherController.Invocation, query: String?)
    func hide()
}

extension LauncherController: ClipboardViewerPresenting {}

/// 톡톡의 전역 핫키 하나 — 클립보드 뷰어 핫키(F-13, `ClipboardHotkeyController`), 런처 호출 핫키(clipboard-snippets-ui-22),
/// 스니펫 뷰어 핫키(clipboard-snippets-ui-10). 세 핫키가 이 한 구현을 쓰고, 핫키 값·눌림 처리·Carbon 서명만 다르게 주입한다 (`ToktokHotkeys`).
///
/// 계약:
/// - 주입한 `hotkey()` (설정)를 Observation 으로 따라가 등록·해제한다. 조합이 그대로면 다시 등록하지 않는다.
/// - 켜진 워크플로 핫키(`WorkflowHotkeyController.plan` 에서 지금 또는 맞는 앱에서 등록되는 것, `isArmed`)와 같은 조합이면 등록하지 않고
///   `status` 에 그 워크플로 이름을 남긴다. 워크플로 쪽이 이긴다 (워크플로 핫키는 사용자가 하나씩 켠 것이라).
///   이 핫키가 먼저 등록돼 있던 조합이면 OS 가 워크플로 쪽 등록을 이미 거절했을 수 있어, 풀고 나서 워크플로 핫키를 다시 맞추게 한다.
/// - 다른 톡톡 핫키와 같은 조합이면 같은 프로세스 안 중복이라 OS 가 나중 등록을 거절한다 (`eventHotKeyExistsErr` → `.failed`).
///   켜는 순서(OwnedFeatures)는 워크플로 → 클립보드 뷰어 → 런처 호출 → 스니펫 뷰어라 앞의 것이 이긴다. 설정 칸은 미리 경고한다.
/// - fn 조합·⌘⌥⌃ 없는 일반 키는 등록하지 않는다 (워크플로 핫키와 같은 규칙. 설정 창 녹화 칸이 먼저 거른다).
/// - OS 가 거절하면 `status` 에 이유. 다른 앱(Alfred 등)이 같은 조합을 가져도 OS 는 알려 주지 않으므로 그 경우는 등록된 것으로 보인다.
/// - 설정 창이 어느 핫키든 녹화하는 동안(`isSuspended`)은 등록을 잠시 푼다: 지금 핫키를 다시 누르면 런처가 뜨는 대신 녹화 칸이 받게.
/// - 눌림: `pressAction(보임, 지금 질의)` 이 정한 대로 숨기거나 연다 (`presenter`).
/// - 시작은 전역 입력을 맡은 인스턴스만 (`AppDelegate` → `OwnedFeatures`). 테스트 host 에서도 켜지 않는다. 종료 때 `stop`.
/// - Carbon 서명은 핫키마다 다르다 (`CarbonHotkeyRegistrar.clipboardSignature` 'TOKC', `.launcherSignature` 'TOKL', `.snippetViewerSignature` 'TOKS'):
///   핫키 ID 가 겹쳐도 서로의 눌림을 받지 않게.
@MainActor
@Observable
final class GlobalHotkeyController {
    enum Status: Equatable {
        /// 시작 전 (테스트 host, 전역 입력을 맡지 않은 인스턴스)
        case stopped
        /// 설정에서 껐다
        case off
        /// 설정 창에서 새 핫키를 녹화하는 동안 잠시 풀었다
        case suspended
        case registered(HotkeyCombo)
        /// 같은 조합의 켜진 워크플로 핫키가 있어 등록하지 않았다
        case workflowConflict(HotkeyCombo, workflowName: String)
        /// 등록할 수 없는 조합이거나 OS 가 거절했다
        case failed(HotkeyCombo, message: String)
    }

    /// 눌렀을 때 할 일
    enum PressAction: Equatable {
        case hide
        /// 런처를 연다. query 가 있으면 그 글자로, nil 이면 평소처럼 (마지막 입력 되살리기 포함)
        case open(query: String?)
    }

    /// 설정 창 경고 문구와 로그에 쓰는 이름 ("클립보드 뷰어 핫키" …)
    @ObservationIgnored let name: String
    private(set) var status: Status = .stopped
    /// 설정 창의 녹화 칸이 키를 받는 동안 true. 바뀌면 등록을 풀고 다시 한다 (`setRecording` 이 다른 핫키와 함께 바꾼다).
    var isSuspended = false

    /// 런처 (AppDelegate 가 넣는다)
    @ObservationIgnored weak var presenter: ClipboardViewerPresenting?
    @ObservationIgnored private(set) var isRunning = false
    /// 처리한 눌림 수 (테스트·진단용)
    @ObservationIgnored private(set) var pressCount = 0
    /// 등록을 다시 맞춘 횟수 (테스트·진단용: 관계없는 설정 변경이 Observation 으로 깨우지 않는지 본다)
    @ObservationIgnored private(set) var rebuildCount = 0

    @ObservationIgnored private let source: LauncherController.Invocation
    @ObservationIgnored private let hotkey: @MainActor () -> HotkeyCombo?
    @ObservationIgnored private let pressAction: @MainActor (_ isVisible: Bool, _ query: String) -> PressAction
    @ObservationIgnored private let registrar: HotkeyRegistrar
    @ObservationIgnored private let workflowPlan: @MainActor () -> HotkeyPlan
    /// 워크플로 충돌로 등록을 푼 뒤 워크플로 핫키를 다시 맞춘다 (같은 프로세스의 중복이라 거절됐던 등록을 다시 시도)
    @ObservationIgnored private let retryWorkflowHotkeys: @MainActor () -> Void
    /// 녹화하는 동안 다른 전역 핫키(워크플로·다른 톡톡 핫키)도 잠시 푼다
    @ObservationIgnored private let suspendOtherHotkeys: @MainActor (Bool) -> Void
    /// 설정 칸 경고용: 다른 톡톡 핫키들의 (이름, 조합)
    @ObservationIgnored private let otherHotkeys: @MainActor () -> [(name: String, combo: HotkeyCombo)]
    @ObservationIgnored private var registeredCombo: HotkeyCombo?
    @ObservationIgnored private var registeredID: UInt32?
    @ObservationIgnored private var nextID: UInt32 = 1
    /// 마지막으로 내보낸 상태 (관찰 속성 `status` 를 rebuild 안에서 읽지 않으려고 따로 둔다)
    @ObservationIgnored private var appliedStatus: Status = .stopped

    /// 테스트는 가짜 registrar·고정한 워크플로 계획·기록하는 클로저를 넘긴다.
    init(
        name: String,
        source: LauncherController.Invocation,
        registrar: HotkeyRegistrar,
        hotkey: @escaping @MainActor () -> HotkeyCombo?,
        pressAction: @escaping @MainActor (_ isVisible: Bool, _ query: String) -> PressAction,
        workflowPlan: @escaping @MainActor () -> HotkeyPlan = { WorkflowHotkeyController.shared.plan },
        retryWorkflowHotkeys: @escaping @MainActor () -> Void = { WorkflowHotkeyController.shared.frontmostDidChange() },
        suspendOtherHotkeys: @escaping @MainActor (Bool) -> Void = { ToktokHotkeys.setRecording($0) },
        otherHotkeys: @escaping @MainActor () -> [(name: String, combo: HotkeyCombo)] = { [] }
    ) {
        self.name = name
        self.source = source
        self.registrar = registrar
        self.hotkey = hotkey
        self.pressAction = pressAction
        self.workflowPlan = workflowPlan
        self.retryWorkflowHotkeys = retryWorkflowHotkeys
        self.suspendOtherHotkeys = suspendOtherHotkeys
        self.otherHotkeys = otherHotkeys
    }

    /// 설정 창 녹화 칸이 녹화를 시작·끝낼 때: 이 핫키와 다른 전역 핫키의 등록을 함께 풀고 다시 한다
    /// (녹화 중 누른 조합이 런처를 열거나 워크플로를 실행하지 않고 녹화 칸으로 오게).
    func setRecording(_ recording: Bool) {
        isSuspended = recording
        suspendOtherHotkeys(recording)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        registrar.onPress = { [weak self] id in self?.handlePress(id) }
        refresh()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        unregisterCurrent()
        appliedStatus = .stopped
        status = .stopped
    }

    /// 설정·워크플로 계획·녹화 상태를 다시 보고 등록을 맞춘다. 읽은 값이 바뀌면 Observation 이 다시 부른다.
    func refresh() {
        guard isRunning else { return }
        withObservationTracking {
            rebuild()
        } onChange: {
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    /// 지금 등록된 조합 (테스트·진단용)
    var registeredHotkey: HotkeyCombo? { registeredCombo }

    /// 설정 창에 보일 등록 실패 문구 (OS 가 거절했거나 등록할 수 없는 조합. 없으면 nil).
    /// 워크플로 충돌은 등록 상태와 무관하게 `warnings(for:)` 가 알린다.
    var failureText: String? {
        guard case .failed(_, let message) = status else { return nil }
        return "핫키를 등록하지 못했습니다: \(message)"
    }

    /// 설정 창 경고: 이 조합이 켜진 워크플로 핫키·다른 톡톡 핫키·macOS·표준 앱 단축키와 겹치는지 (`HotkeyRecorderRules.warnings`)
    func warnings(for combo: HotkeyCombo) -> [String] {
        HotkeyRecorderRules.warnings(for: combo, workflowPlan: workflowPlan(), hotkeyName: name, otherHotkeys: otherHotkeys())
    }

    // MARK: - 판단 (순수)

    /// OS 에 묻기 전의 판단: 끔, 녹화 중, 등록할 수 없는 조합, 워크플로 충돌, 아니면 등록.
    nonisolated static func desiredStatus(hotkey: HotkeyCombo?, suspended: Bool, workflowPlan: HotkeyPlan) -> Status {
        guard let hotkey else { return .off }
        if suspended { return .suspended }
        if hotkey.usesFunctionModifier {
            return .failed(hotkey, message: CarbonHotkeyRegistrar.RegistrationError.functionModifier.errorDescription ?? "")
        }
        if hotkey.requiresModifierToRegister {
            return .failed(hotkey, message: CarbonHotkeyRegistrar.RegistrationError.needsModifier.errorDescription ?? "")
        }
        if let workflowName = conflictingWorkflowName(for: hotkey, in: workflowPlan) {
            return .workflowConflict(hotkey, workflowName: workflowName)
        }
        return .registered(hotkey)
    }

    /// 같은 조합을 쓰는 켜진 워크플로 핫키의 이름 (지금 등록됐거나 맞는 앱이 앞에 오면 등록되는 것)
    nonisolated static func conflictingWorkflowName(for hotkey: HotkeyCombo, in plan: HotkeyPlan) -> String? {
        plan.entries.first { $0.isArmed && $0.candidate.trigger.combo == hotkey }?.candidate.workflowName
    }

    /// 키워드 뷰어(클립보드·스니펫) 핫키의 눌림: 보이는 런처가 이미 그 뷰어(질의 첫 낱말이 그 키워드)면 숨기고,
    /// 아니면 첫 키워드 + 공백으로 연다. `keywords` 는 다듬은 값 (비지 않아야 한다).
    nonisolated static func viewerPressAction(isVisible: Bool, query: String, keywords: [String]) -> PressAction {
        if isVisible, isKeywordQuery(query, keywords: keywords) { return .hide }
        return .open(query: (keywords.first ?? "") + " ")
    }

    /// 질의가 그 키워드 모드인지 — 런처와 같은 `QueryParser` 로 판정한다 ("clip", "clip 회의" → 예, "clipx" → 아니오,
    /// " clip"(앞 공백 = 파일 검색)·"open clip" → 아니오)
    nonisolated static func isKeywordQuery(_ query: String, keywords: [String]) -> Bool {
        guard let keyword = QueryParser.parse(query, keywords: Set(keywords)).keyword else { return false }
        return keywords.contains(keyword)
    }

    // MARK: - 등록

    // 주의: 이 안에서 self 의 관찰 속성 `status` 를 읽으면 자기 쓰기에 다시 깨어나 돈다. 설정·계획·`isSuspended` 만 읽는다.
    private func rebuild() {
        rebuildCount += 1
        let desired = Self.desiredStatus(hotkey: hotkey(), suspended: isSuspended, workflowPlan: workflowPlan())
        var newStatus = desired
        if case .registered(let combo) = desired {
            if registeredCombo != combo {
                unregisterCurrent()
                let id = nextID
                nextID &+= 1
                do {
                    try registrar.register(combo, id: id)
                    registeredID = id
                    registeredCombo = combo
                } catch {
                    newStatus = .failed(combo, message: error.localizedDescription)
                }
            }
        } else {
            let released = unregisterCurrent()
            if released, case .workflowConflict = desired {
                // 관찰 콜백 안에서 남의 등록을 건드리지 않도록 한 번 건너가서
                Task { @MainActor [retryWorkflowHotkeys] in retryWorkflowHotkeys() }
            }
        }
        guard newStatus != appliedStatus else { return }
        appliedStatus = newStatus
        status = newStatus
        DebugLog.log("\(name): \(newStatus)")
    }

    /// 등록을 풀었으면 true
    @discardableResult
    private func unregisterCurrent() -> Bool {
        guard let id = registeredID else { return false }
        registrar.unregister(id: id)
        registeredID = nil
        registeredCombo = nil
        return true
    }

    private func handlePress(_ id: UInt32) {
        guard id == registeredID else { return }
        pressCount += 1
        guard let presenter else { return }
        switch pressAction(presenter.isVisible, presenter.currentQuery) {
        case .hide:
            DebugLog.log("\(name) pressed: visible → hide")
            presenter.hide()
        case .open(let query):
            DebugLog.log("\(name) pressed: open \"\(query ?? "")\"")
            presenter.show(source: source, query: query)
        }
    }
}

/// 클립보드 뷰어 전용 전역 핫키 (F-13, Alfred 의 Clipboard History 뷰어 핫키 대응). 한 번 누르면 런처가 뷰어 키워드로 열린다.
/// 설정 `ClipboardSettings.viewerHotkey`, 열 때의 키워드 `ClipboardSettings.keywords`.
typealias ClipboardHotkeyController = GlobalHotkeyController

extension GlobalHotkeyController {
    /// 클립보드 뷰어 핫키 (ClipboardSettingsSection·AppDelegate 가 쓴다)
    static let shared = GlobalHotkeyController(settings: ClipboardHistory.shared.settings)

    /// 클립보드 뷰어 핫키. 테스트는 별도 설정, 가짜 registrar, 고정한 워크플로 계획을 넘긴다.
    convenience init(
        settings: ClipboardSettings,
        registrar: HotkeyRegistrar? = nil,
        workflowPlan: @escaping @MainActor () -> HotkeyPlan = { WorkflowHotkeyController.shared.plan },
        retryWorkflowHotkeys: @escaping @MainActor () -> Void = { WorkflowHotkeyController.shared.frontmostDidChange() },
        suspendWorkflowHotkeys: @escaping @MainActor (Bool) -> Void = { ToktokHotkeys.setRecording($0) }
    ) {
        self.init(
            name: "클립보드 뷰어 핫키",
            source: .clipboardHotkey,
            registrar: registrar ?? CarbonHotkeyRegistrar(signature: CarbonHotkeyRegistrar.clipboardSignature),
            hotkey: { settings.viewerHotkey },
            pressAction: { isVisible, query in
                GlobalHotkeyController.pressAction(isVisible: isVisible, query: query, keywords: settings.keywords)
            },
            workflowPlan: workflowPlan,
            retryWorkflowHotkeys: retryWorkflowHotkeys,
            suspendOtherHotkeys: suspendWorkflowHotkeys,
            otherHotkeys: { ToktokHotkeys.activeCombos(excluding: .clipboardViewer) }
        )
    }

    /// 클립보드 뷰어 핫키의 눌림: 보이는 런처가 이미 뷰어(질의 첫 낱말이 뷰어 키워드)면 숨기고, 아니면 첫 키워드 + 공백으로 연다.
    nonisolated static func pressAction(isVisible: Bool, query: String, keywords: [String]) -> PressAction {
        viewerPressAction(isVisible: isVisible, query: query, keywords: ClipboardSettings.normalizedKeywords(keywords))
    }

    /// 질의가 뷰어 키워드 모드인지 (`isKeywordQuery`)
    nonisolated static func isViewerQuery(_ query: String, keywords: [String]) -> Bool {
        isKeywordQuery(query, keywords: keywords)
    }
}
