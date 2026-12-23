import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Observation
import ToktokCore

/// 켜진 워크플로의 핫키 트리거를 전역 핫키로 등록하고, 눌리면 연결된 체인을 실행한다 (Alfred 의 Hotkey 트리거 대응).
///
/// 계약:
/// - 후보는 `WorkflowStore.hotkeyCandidates`, 계획은 ToktokCore 의 `HotkeyPlanner`: 같은 조합은 먼저 온 것만, 사용자가 끈 것 제외,
///   실행하지 않을 핫키(Alfred 창 열기)·fn 조합·⌘⌥⌃ 없는 일반 키 제외, 관련 앱 규칙(`relatedAppsMode`)상 지금 앞 앱에서
///   동작하지 않는 것 제외. macOS·표준 앱 단축키와 겹쳐도 등록은 하되 설정 창에 경고한다 (`plan`).
/// - 워크플로 목록·켜기·핫키 설정이 바뀌면 Observation 으로, 앞 앱이 바뀌면 `didActivateApplicationNotification` 으로 다시 계획한다.
///   Carbon 등록은 전부 풀었다 다시 하지 않고 (후보 ID, 조합) 이 바뀐 것만 풀고 등록한다.
/// - 눌림: 관련 앱 규칙이 맞을 때만 (계획이 이미 거르지만 알림보다 눌림이 먼저 올 때 대비).
///   인자는 종류에 따라 선택 텍스트(손쉬운 사용 API → 안 되면 ⌘C 합성 뒤 클립보드 복원. 핫키가 ⌘C 면 합성하지 않는다.
///   Finder 가 앞에 있으면 고른 파일들의 경로를 탭으로 이어서), 클립보드, 찾기 보드, 고정 텍스트, 없음.
///   - `action` 0 (워크플로로 전달): 연결된 체인을 실행한다.
///   - `action` 1 ("Show Alfred", workflows-8): 런처를 연다. 핫키가 입력 객체로 이어지면 그 객체를 띄우고(키워드가 있으면 "키워드 인자",
///     없으면 `WorkflowLauncherBridge.continueInLauncher`), 아니면 접두어(`argumenttext`)+인자로 연다. `leftcursor` 면 캐럿을 맨 앞에.
///   - "앞 앱을 변수로"(focusedappvariable)면 앞 앱 이름을 그 변수로 넘긴다.
/// - OS 가 등록을 거절한 후보는 `registrationFailures` 에 이유를 남긴다. OS 는 톡톡 안에서 이미 등록된 조합만 거절한다
///   (`eventHotKeyExistsErr`). 다른 앱(Alfred 등)이 같은 조합을 가져도 등록은 성공하므로 그런 충돌은 여기서 알 수 없다.
/// - 등록 자체는 손쉬운 사용 권한이 필요 없다. 선택 텍스트 인자만 권한이 있을 때 동작한다.
@MainActor
@Observable
final class WorkflowHotkeyController {
    static let shared = WorkflowHotkeyController(store: .shared, engine: .shared)

    /// 마지막 계획 (설정 창이 상태·충돌을 보여준다)
    private(set) var plan = HotkeyPlan()
    /// 후보 ID → OS 가 등록을 거절한 이유
    private(set) var registrationFailures: [String: String] = [:]
    private(set) var isRunning = false
    /// 마지막으로 눌린 핫키의 후보 ID (테스트·진단용)
    private(set) var lastPressedID: String?
    /// 설정 창이 핫키를 녹화하는 동안 true: 계획은 그대로 두고 Carbon 등록만 모두 푼다 (그 조합이 워크플로를 실행하는 대신
    /// 녹화 칸으로 가게). false 로 돌아오면 다시 등록한다. 바뀌면 Observation 이 다시 계획한다.
    var isSuspended = false

    @ObservationIgnored private let store: WorkflowStore
    @ObservationIgnored private let engine: WorkflowEngine
    @ObservationIgnored private let registrar: HotkeyRegistrar
    @ObservationIgnored private let frontmostBundleID: @MainActor () -> String?
    @ObservationIgnored private let frontmostAppName: @MainActor () -> String?
    @ObservationIgnored private let bridge: WorkflowLauncherBridge
    /// 핫키 인자 값 (트리거, 앞 앱) → 값. 테스트는 가짜 (실제 클립보드·선택 텍스트에 닿지 않게).
    @ObservationIgnored private let resolveArgument: @MainActor (AlfredHotkeyTrigger, String?) async -> String
    @ObservationIgnored private let workspaceCenter: NotificationCenter
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private var registered: [UInt32: HotkeyPlanEntry] = [:]
    @ObservationIgnored private var nextID: UInt32 = 1
    /// 마지막으로 내보낸 계획·실패 (관찰 속성을 rebuild 안에서 읽지 않으려고 따로 둔다)
    @ObservationIgnored private var appliedPlan = HotkeyPlan()
    @ObservationIgnored private var appliedFailures: [String: String] = [:]

    /// 테스트는 임시 저장소, 가짜 registrar, 앞 앱 클로저, 별도 알림 센터를 넘긴다.
    init(
        store: WorkflowStore,
        engine: WorkflowEngine,
        registrar: HotkeyRegistrar? = nil,
        frontmostBundleID: @escaping @MainActor () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        frontmostAppName: @escaping @MainActor () -> String? = { NSWorkspace.shared.frontmostApplication?.localizedName },
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        bridge: WorkflowLauncherBridge? = nil,
        resolveArgument: (@MainActor (AlfredHotkeyTrigger, String?) async -> String)? = nil
    ) {
        self.resolveArgument = resolveArgument ?? { trigger, frontmost in await HotkeyArgumentResolver.resolve(trigger, frontmostBundleID: frontmost) }
        self.store = store
        self.engine = engine
        self.registrar = registrar ?? CarbonHotkeyRegistrar()
        self.frontmostBundleID = frontmostBundleID
        self.frontmostAppName = frontmostAppName
        self.bridge = bridge ?? .shared
        self.workspaceCenter = workspaceCenter
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        registrar.onPress = { [weak self] id in self?.handlePress(id) }
        activationObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.frontmostDidChange() }
        }
        refresh()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if let activationObserver {
            workspaceCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        unregisterAll()
        appliedPlan = HotkeyPlan()
        appliedFailures = [:]
        plan = HotkeyPlan()
        registrationFailures = [:]
    }

    /// 계획을 다시 세우고 Carbon 등록을 맞춘다. 읽은 저장소 값이 바뀌면 Observation 이 다시 부른다.
    func refresh() {
        guard isRunning else { return }
        withObservationTracking {
            rebuild()
        } onChange: {
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    /// 앞 앱이 바뀌었다: 관련 앱 규칙이 걸린 핫키를 다시 계획한다. 저장소 관찰은 `refresh` 가 이미 걸어 두었으므로
    /// 여기서는 다시 걸지 않는다 (걸면 앱을 바꿀 때마다 관찰이 하나씩 늘어난다).
    func frontmostDidChange() {
        guard isRunning else { return }
        rebuild()
    }

    /// 지금 등록된 조합들 (테스트·진단용)
    var registeredCombos: [HotkeyCombo] {
        registered.values.compactMap(\.candidate.trigger.combo)
    }

    private struct RegistrationKey: Hashable {
        let candidateID: String
        let combo: HotkeyCombo
    }

    private static func key(_ entry: HotkeyPlanEntry) -> RegistrationKey? {
        entry.candidate.trigger.combo.map { RegistrationKey(candidateID: entry.id, combo: $0) }
    }

    // 주의: 이 안에서 self 의 관찰 가능한 속성(plan 등)을 읽으면 자기 쓰기에 다시 깨어나 돈다. 저장소와 `isSuspended`(밖에서만 쓴다)만 읽는다.
    private func rebuild() {
        let newPlan = HotkeyPlanner.plan(store.hotkeyCandidates, frontmostBundleID: frontmostBundleID())
        // 녹화 중에는 계획만 세우고 등록은 모두 푼다. 등록 실패 기록은 그대로 둔다 (재개 때 같은 실패를 새 실패로 다시 알리지 않게).
        if isSuspended {
            let released = registered.count
            unregisterAll()
            if newPlan != appliedPlan {
                appliedPlan = newPlan
                plan = newPlan
            }
            if released > 0 { DebugLog.log("workflow hotkeys: released \(released) while a hotkey is being recorded") }
            return
        }
        let registrations = newPlan.registrations
        var wanted: [RegistrationKey: HotkeyPlanEntry] = [:]
        for entry in registrations {
            if let key = Self.key(entry) { wanted[key] = entry }
        }
        // 1) 계획에서 빠진 등록을 먼저 푼다 (같은 조합을 다른 후보가 이어받을 수 있게: 한 프로세스에서 같은 조합은 한 번만 등록된다)
        var released = 0
        for (id, entry) in registered {
            guard let key = Self.key(entry), let updated = wanted[key] else {
                registrar.unregister(id: id)
                registered[id] = nil
                released += 1
                continue
            }
            registered[id] = updated // 조합이 같으면 등록은 두고 인자 등 나머지 설정만 새 값으로
        }
        // 2) 새로 필요한 것만 등록한다
        let kept = Set(registered.values.compactMap(Self.key))
        var added = 0
        var failures: [String: String] = [:]
        for entry in registrations {
            guard let key = Self.key(entry), !kept.contains(key) else { continue }
            let id = nextID
            nextID &+= 1
            do {
                try registrar.register(key.combo, id: id)
                registered[id] = entry
                added += 1
            } catch {
                failures[entry.id] = error.localizedDescription
                if appliedFailures[entry.id] != error.localizedDescription {
                    DebugLog.log("workflow hotkeys: \(entry.candidate.workflowName) \(key.combo.displayString(keyString: entry.candidate.trigger.keyString)) failed: \(error.localizedDescription)")
                }
            }
        }
        let failuresChanged = failures != appliedFailures
        if newPlan != appliedPlan {
            appliedPlan = newPlan
            plan = newPlan
        }
        if failuresChanged {
            appliedFailures = failures
            registrationFailures = failures
        }
        // 앞 앱이 바뀔 때마다 불리므로 실제로 바뀐 것이 있을 때만 남긴다
        if released > 0 || added > 0 || failuresChanged {
            DebugLog.log("workflow hotkeys: registered \(registered.count) of \(newPlan.entries.count) candidates (+\(added) −\(released), \(newPlan.conflicts.count) with conflicts, \(failures.count) refused)")
        }
    }

    private func unregisterAll() {
        for id in registered.keys {
            registrar.unregister(id: id)
        }
        registered.removeAll()
    }

    // MARK: - 눌림

    private func handlePress(_ id: UInt32) {
        guard let entry = registered[id] else { return }
        let candidate = entry.candidate
        let trigger = candidate.trigger
        guard trigger.passesThroughToWorkflow || trigger.opensLauncher else {
            DebugLog.log("workflow hotkey \(candidate.workflowName): unknown action \(trigger.action) ignored")
            return
        }
        // 계획은 앞 앱 기준이지만 활성화 알림보다 눌림이 먼저 올 수 있다
        let frontmost = frontmostBundleID()
        guard trigger.isActive(frontmostBundleID: frontmost) else { return }
        guard let workflow = store.workflow(id: candidate.workflowID) else { return }
        lastPressedID = candidate.id
        DebugLog.log("workflow hotkey pressed: \(candidate.workflowName) \(trigger.displayString) argument=\(trigger.argumentKind) action=\(trigger.action)")
        var variables: [String: String] = [:]
        if trigger.setsFocusedAppVariable { variables[trigger.focusedAppVariableNameOrDefault] = frontmostAppName() ?? "" }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let arg = await self.resolveArgument(trigger, frontmost)
            // 고정 텍스트·없음 말고는 사용자의 선택·클립보드라 디버그 로그에 원문을 남기지 않는다
            let isSensitive = trigger.argumentKind != .text && trigger.argumentKind != .none
            if trigger.opensLauncher {
                self.openLauncher(candidate: candidate, trigger: trigger, workflow: workflow, argument: arg, variables: variables, sensitive: isSensitive)
            } else {
                self.engine.runHotkey(objectUID: candidate.objectUID, in: workflow, arg: arg, isSensitive: isSensitive, variables: variables)
            }
        }
    }

    /// "Show Alfred" 핫키: 이어지는 입력 객체가 있으면 그것을, 없으면 접두어 + 인자로 런처를 연다.
    private func openLauncher(candidate: HotkeyCandidate, trigger: AlfredHotkeyTrigger, workflow: InstalledWorkflow, argument: String, variables: [String: String], sensitive: Bool) {
        let info = workflow.workflow
        if let connection = info.connections(from: candidate.objectUID).first,
           let target = info.object(uid: connection.destinationUID), target.config.isInput {
            let value = trigger.argumentKind == .text ? trigger.argumentText : argument
            // 키워드가 있든 없든 이어지는 입력으로 보낸다: 앞 앱 변수가 그 객체의 실행·결과로 이어지고 커서 위치도 지킨다
            let request = WorkflowChainRequest(workflowID: workflow.id, objectUID: target.uid, arg: value, variables: variables, isSensitive: sensitive)
            if !bridge.continueInLauncher(request, caretAtStart: trigger.placesCursorLeft, sensitive: sensitive) {
                if let keyword = store.keywordBindings(of: workflow).first(where: { $0.objectUID == target.uid })?.keyword {
                    let withSpace = target.config.keywordInputTraits?.withSpace ?? true
                    bridge.open(query: keyword + (withSpace ? " " : "") + value, caretAtStart: trigger.placesCursorLeft, sensitive: sensitive)
                } else {
                    DebugLog.log("workflow hotkey \(candidate.workflowName): input object \(target.uid.prefix(8)) has no keyword and no chain handler")
                }
            }
            return
        }
        bridge.open(query: trigger.launcherText(argumentValue: argument), caretAtStart: trigger.placesCursorLeft, sensitive: sensitive)
    }
}

/// 핫키 실행 로그 문구. 인자는 클립보드·선택 텍스트(암호 관리자가 복사한 암호 포함)일 수 있어 원문 대신 길이만 남긴다.
enum WorkflowHotkeyLog {
    static func run(workflowName: String, objectUID: String, arg: String, connectionCount: Int) -> String {
        "workflow hotkey \(workflowName) from \(objectUID.prefix(8)) argLength=\(arg.count) → \(connectionCount) connections"
    }
}

/// 핫키 인자 종류별 실제 값
@MainActor
enum HotkeyArgumentResolver {
    static let finderBundleID = "com.apple.finder"

    /// - Parameter frontmostBundleID: 앞 앱. Finder 면 "선택" 인자는 고른 파일들의 경로다 (탭으로 잇는다, Alfred 의 Selection in macOS).
    static func resolve(
        _ trigger: AlfredHotkeyTrigger,
        frontmostBundleID: String? = nil,
        finderSelection: @MainActor () async -> [String] = { await HotkeyArgumentResolver.finderSelectionPaths() }
    ) async -> String {
        if trigger.argumentKind == .selection, frontmostBundleID == finderBundleID {
            let paths = await finderSelection()
            if !paths.isEmpty { return paths.joined(separator: "\t") }
        }
        switch trigger.argumentKind {
        case .none:
            return ""
        case .text:
            return trigger.argumentText
        case .clipboard:
            return NSPasteboard.general.string(forType: .string) ?? ""
        case .findPasteboard:
            return NSPasteboard(name: .find).string(forType: .string) ?? ""
        case .selection:
            return await SelectedTextCapture.capture(allowsCopyFallback: trigger.combo?.allowsSynthesizedCopy ?? true) ?? ""
        }
    }

    /// Finder 에서 고른 항목들의 POSIX 경로 (Apple Events 권한이 필요하다. 거부·시간 초과·실패·없음이면 빈 배열).
    /// 읽기는 Universal Actions 와 같은 `FinderAutomation.selection()` 하나를 쓴다: 이벤트 한 번, 메인 스레드 밖, 3초 제한,
    /// 이름에 줄바꿈이 든 파일도 한 경로로.
    static func finderSelectionPaths() async -> [String] {
        if case .paths(let paths) = await FinderAutomation.selection() { return paths }
        return []
    }
}

/// 앞 앱에서 선택된 텍스트. 손쉬운 사용 API(포커스 요소의 AXSelectedText)로 먼저 읽고, 안 되면 ⌘C 를 합성해 클립보드로 받은 뒤
/// 원래 클립보드를 되돌린다. 권한이 없으면 nil.
///
/// - 손쉬운 사용 API 가 선택이 비었다고 확실히 알려 주면(선택 텍스트 "" 이고 선택 범위 길이 0) ⌘C 를 보내지 않고 "" 를 돌려준다:
///   선택이 없으면 ⌘C 는 보드를 바꾸지 않아 늦은 복원 감시만 켜지고, 그 감시가 같은 눌림의 출력이나 사용자의 복사를 되돌릴 수 있다.
///   속성을 읽지 못하거나 둘이 어긋나면(앱이 선택 속성을 제대로 주지 않음) 예전처럼 ⌘C 로 받는다.
///
/// ⌘C 합성 경로의 약속:
/// - 한 번에 하나만: 앞 캡처(늦은 복원 감시 포함)가 끝난 뒤 다음 캡처가 클립보드 스냅샷을 찍는다. 그래서 연달아 눌러도
///   두 번째 캡처가 첫 ⌘C 의 결과나 첫 복원을 자기 결과로 받지 않는다.
/// - `timeout` 안에 클립보드가 바뀌지 않으면 nil 을 돌려주되 스냅샷은 버리지 않는다: `lateRestoreWindow` 동안 지켜보다가
///   한 번만 바뀌면(`changeCount == before + 1`, 늦게 처리된 우리 ⌘C) 원래 내용을 되돌린다. 두 번 이상 바뀌었으면
///   사용자가 따로 복사했을 수 있어 건드리지 않는다.
/// - 톡톡 자신이 그 보드에 쓰면(스니펫 임시 쓰기·복원, 클립보드 기록 다시 쓰기·붙여넣기, 워크플로 Copy to Clipboard) 감시를 먼저 멈춘다
///   (`cancelLateRestore(on:)`, `ClipboardHistory.noteSelfWrite` 가 부른다): 그 쓰기도 '한 번 바뀜'이라 늦은 ⌘C 와 구별되지 않는다.
/// - 되돌린 직후 클립보드 기록에 자기 쓰기라고 알린다(`noteSelfWrite`): 안 그러면 되돌린 원래 내용이 앞 앱 출처의 새 항목으로 기록된다.
@MainActor
enum SelectedTextCapture {
    /// 마지막으로 시작한 ⌘C 캡처가 늦은 복원 감시까지 끝나면 끝나는 작업 (다음 캡처가 기다린다)
    private static var queueTail: Task<Void, Never>?
    /// 진행 중인 늦은 복원 감시 (지켜보는 보드 이름과 함께)
    private static var lateWatch: (board: NSPasteboard.Name, id: Int, task: Task<Void, Never>)?
    private static var lateWatchCount = 0

    /// 손쉬운 사용 API 로 읽은 선택
    enum Selection: Equatable {
        case text(String)
        /// 선택이 비었다 (선택 텍스트 "" 이고 선택 범위 길이 0)
        case empty
        /// 선택 속성을 읽지 못했거나 믿을 수 없다 (⌘C 로 받는다)
        case unavailable
    }

    /// 선택 텍스트·선택 범위 길이(읽지 못했으면 nil)로 판정한다. 빈 선택은 둘이 함께 비었다고 할 때만 믿는다.
    nonisolated static func selection(text: String?, rangeLength: Int?) -> Selection {
        guard let text else { return .unavailable }
        if !text.isEmpty { return .text(text) }
        return rangeLength == 0 ? .empty : .unavailable
    }

    /// 테스트는 권한·선택 읽기·보드·⌘C·자기 쓰기 알림 가짜를 넘긴다.
    static func capture(
        allowsCopyFallback: Bool = true,
        isTrusted: @MainActor () -> Bool = { AccessibilityPermission.isTrusted },
        readSelection: @MainActor () -> Selection = { SelectedTextCapture.focusedSelection() },
        pasteboard: NSPasteboard = .general,
        sendCopy: @escaping @MainActor () -> Bool = { SelectedTextCapture.postCommandC() },
        noteSelfWrite: @escaping @MainActor () -> Void = { ClipboardHistory.shared.noteSelfWrite() }
    ) async -> String? {
        guard isTrusted() else {
            DebugLog.log("hotkey selection: accessibility permission missing")
            return nil
        }
        switch readSelection() {
        case .text(let text):
            return text
        case .empty:
            DebugLog.log("hotkey selection: AX reports an empty selection, no ⌘C")
            return ""
        case .unavailable:
            break
        }
        guard allowsCopyFallback else {
            // ⌘C 핫키: 합성한 ⌘C 가 같은 핫키를 다시 누를 수 있어 손쉬운 사용 API 결과만 쓴다
            DebugLog.log("hotkey selection: no AX selection, ⌘C fallback skipped for a ⌘C hotkey")
            return nil
        }
        return await copySelection(pasteboard: pasteboard, sendCopy: sendCopy, noteSelfWrite: noteSelfWrite)
    }

    /// 포커스 요소의 선택 텍스트와 선택 범위
    static func focusedSelection() -> Selection {
        let system = AXUIElementCreateSystemWide()
        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .unavailable }
        let element = unsafeBitCast(focused, to: AXUIElement.self)
        var value: AnyObject?
        let text = AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success ? value as? String : nil
        var rangeLength: Int?
        var rangeValue: AnyObject?
        if text?.isEmpty == true,
           AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
           let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(unsafeBitCast(rangeValue, to: AXValue.self), .cfRange, &range) { rangeLength = range.length }
        }
        return selection(text: text, rangeLength: rangeLength)
    }

    /// 톡톡이 `pasteboard` 에 직접 쓸 때 부른다 (`ClipboardHistory.noteSelfWrite`, 워크플로 Copy to Clipboard): 그 보드를 지켜보는
    /// 늦은 복원 감시를 멈춰, 톡톡의 쓰기를 늦게 처리된 ⌘C 로 오인해 원래 내용으로 되돌리지 않게 한다. 감시가 없으면 아무 일도 하지 않는다.
    static func cancelLateRestore(on pasteboard: NSPasteboard) {
        guard let watch = lateWatch, watch.board == pasteboard.name else { return }
        lateWatch = nil
        watch.task.cancel()
        DebugLog.log("hotkey selection: Toktok wrote the clipboard, stopped watching for a late ⌘C")
    }

    /// ⌘C 를 보내 선택을 클립보드로 받고 원래 클립보드를 되돌린다. 테스트는 이름 붙은 보드와 가짜 `sendCopy` 를 넘긴다.
    /// `sendCopy` 가 false 면(이벤트를 만들지 못함) 보드를 건드리지 않고 nil.
    static func copySelection(
        pasteboard: NSPasteboard = .general,
        sendCopy: @escaping @MainActor () -> Bool = { SelectedTextCapture.postCommandC() },
        timeout: Duration = .milliseconds(300),
        lateRestoreWindow: Duration = .milliseconds(1500),
        noteSelfWrite: @escaping @MainActor () -> Void = { ClipboardHistory.shared.noteSelfWrite() }
    ) async -> String? {
        let previous = queueTail
        let capture = Task { @MainActor () -> (text: String?, lateRestore: Task<Void, Never>?) in
            await previous?.value
            return await performCopy(
                pasteboard: pasteboard, sendCopy: sendCopy, timeout: timeout,
                lateRestoreWindow: lateRestoreWindow, noteSelfWrite: noteSelfWrite
            )
        }
        queueTail = Task { @MainActor in
            await capture.value.lateRestore?.value
        }
        return await capture.value.text
    }

    private static func performCopy(
        pasteboard: NSPasteboard,
        sendCopy: @MainActor () -> Bool,
        timeout: Duration,
        lateRestoreWindow: Duration,
        noteSelfWrite: @escaping @MainActor () -> Void
    ) async -> (text: String?, lateRestore: Task<Void, Never>?) {
        let saved = PasteboardSnapshot(pasteboard)
        let before = pasteboard.changeCount
        guard sendCopy() else { return (nil, nil) }
        let deadline = ContinuousClock.now + timeout
        while pasteboard.changeCount == before, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        if pasteboard.changeCount != before {
            let text = pasteboard.string(forType: .string)
            saved.restore(to: pasteboard)
            noteSelfWrite()
            return (text, nil)
        }
        // 앞 앱이 아직 ⌘C 를 처리하지 못했다 (바쁘거나 멈춤). 늦게 처리되면 원래 내용을 되돌린다.
        DebugLog.log("hotkey selection: ⌘C produced no clipboard change in time, watching for a late copy")
        lateWatchCount += 1
        let id = lateWatchCount
        let lateRestore = Task { @MainActor in
            defer { if lateWatch?.id == id { lateWatch = nil } }
            let end = ContinuousClock.now + lateRestoreWindow
            while ContinuousClock.now < end {
                try? await Task.sleep(for: .milliseconds(50))
                // 톡톡이 보드에 썼다 (`cancelLateRestore`): 그 변화는 우리 ⌘C 가 아니다
                guard !Task.isCancelled else { return }
                let count = pasteboard.changeCount
                guard count != before else { continue }
                // 결론을 냈으니 감시를 내린다 (아래 복원 뒤의 자기 쓰기 알림이 이 감시를 '톡톡의 쓰기로 취소'하지 않게)
                if lateWatch?.id == id { lateWatch = nil }
                if count == before + 1 {
                    saved.restore(to: pasteboard)
                    noteSelfWrite()
                    DebugLog.log("hotkey selection: late ⌘C result replaced the clipboard, restored the original")
                } else {
                    DebugLog.log("hotkey selection: clipboard changed \(count - before) times after ⌘C, left as is")
                }
                return
            }
        }
        lateWatch = (pasteboard.name, id, lateRestore)
        return (nil, lateRestore)
    }

    /// 실제 ⌘C (HID 탭)
    static func postCommandC() -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}

// MARK: - Carbon 등록

/// 전역 핫키 등록 추상화. 테스트는 가짜를 넣는다.
@MainActor
protocol HotkeyRegistrar: AnyObject {
    /// 눌림 알림 (등록 때 준 id). 메인 액터에서 불린다.
    var onPress: ((UInt32) -> Void)? { get set }
    /// 등록. 실패하면 던진다 (톡톡 안에서 이미 등록된 조합, 등록하면 안 되는 조합 등).
    /// 다른 프로세스(Alfred, 함께 떠 있는 다른 톡톡)가 같은 조합을 가져도 OS 는 알려 주지 않으므로 그 경우는 성공한다.
    func register(_ combo: HotkeyCombo, id: UInt32) throws
    func unregister(id: UInt32)
}

/// Carbon `RegisterEventHotKey`. 핸들러는 앱 이벤트 타깃에 registrar 마다 한 번 설치한다. 메뉴 막대 앱(창 없음)에서도 동작한다.
///
/// 여러 registrar(워크플로 핫키, 클립보드 뷰어 핫키)가 한 프로세스에 함께 있을 수 있다. 핫키 ID 는 registrar 마다 1 부터 매기므로
/// 서명(`signature`)으로 자기 핫키만 받고, 남의 서명이면 `eventNotHandledErr` 로 다음 핸들러에 넘긴다
/// (나중에 설치한 핸들러가 먼저 불리므로, 같은 서명이면 뒤에 만든 registrar 가 앞 registrar 의 눌림을 가로챈다).
@MainActor
final class CarbonHotkeyRegistrar: HotkeyRegistrar {
    /// 워크플로 핫키의 서명 ('TOKH')
    static let workflowSignature: OSType = 0x544F_4B48
    /// 클립보드 뷰어 핫키의 서명 ('TOKC')
    static let clipboardSignature: OSType = 0x544F_4B43

    var onPress: ((UInt32) -> Void)?
    /// 이 registrar 가 등록한 핫키의 서명. 다른 Carbon 핫키 사용자·다른 registrar 와 구별한다.
    let signature: OSType
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?

    init(signature: OSType = CarbonHotkeyRegistrar.workflowSignature) {
        self.signature = signature
    }

    enum RegistrationError: LocalizedError, Equatable {
        /// `RegisterEventHotKey` 가 거절했다. `eventHotKeyExistsErr` 는 같은 프로세스(톡톡) 안의 중복만 뜻한다.
        case osStatus(OSStatus)
        /// ⌘·⌥·⌃ 없이 일반 키만 쓰는 조합 (계획을 거치지 않은 호출자 대비)
        case needsModifier
        /// fn 조합 (Carbon 비트가 없어 fn 없는 조합으로 등록돼 버린다)
        case functionModifier

        var errorDescription: String? {
            switch self {
            case .osStatus(let status):
                status == OSStatus(eventHotKeyExistsErr) ? "이 조합은 톡톡 안에서 이미 등록돼 있습니다" : "등록 실패 (OSStatus \(status))"
            case .needsModifier:
                "⌘·⌥·⌃ 없이 일반 키만 쓰는 핫키는 모든 앱의 입력을 가로채므로 등록하지 않습니다"
            case .functionModifier:
                "fn 키 조합은 전역 핫키로 등록할 수 없습니다"
            }
        }
    }

    func register(_ combo: HotkeyCombo, id: UInt32) throws {
        guard !combo.usesFunctionModifier else { throw RegistrationError.functionModifier }
        guard !combo.requiresModifierToRegister else { throw RegistrationError.needsModifier }
        installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: signature, id: id)
        let status = RegisterEventHotKey(
            UInt32(combo.keyCode), Self.carbonModifiers(combo.modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref
        )
        guard status == noErr, let ref else { throw RegistrationError.osStatus(status) }
        refs[id] = ref
    }

    func unregister(id: UInt32) {
        guard let ref = refs.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(ref)
    }

    /// 이 서명의 registrar 가 받을 눌림인지 (ID 는 registrar 마다 1 부터라 서명으로만 가른다)
    nonisolated static func handles(_ hotKeyID: EventHotKeyID, signature: OSType) -> Bool {
        hotKeyID.signature == signature
    }

    /// NSEvent 비트(AlfredModifiers) → Carbon 수정키 비트
    static func carbonModifiers(_ modifiers: AlfredModifiers) -> UInt32 {
        var result: UInt32 = 0
        if modifiers.contains(.command) { result |= UInt32(cmdKey) }
        if modifiers.contains(.shift) { result |= UInt32(shiftKey) }
        if modifiers.contains(.option) { result |= UInt32(optionKey) }
        if modifiers.contains(.control) { result |= UInt32(controlKey) }
        return result
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
            )
            guard status == noErr else { return OSStatus(eventNotHandledErr) }
            let registrar = Unmanaged<CarbonHotkeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
            // Carbon 이벤트 핸들러는 메인 스레드에서 불린다
            return MainActor.assumeIsolated {
                // 다른 registrar 의 핫키는 다음 핸들러로 넘긴다
                guard CarbonHotkeyRegistrar.handles(hotKeyID, signature: registrar.signature) else { return OSStatus(eventNotHandledErr) }
                registrar.onPress?(hotKeyID.id)
                return noErr
            }
        }, 1, &eventType, userData, &handlerRef)
    }
}
