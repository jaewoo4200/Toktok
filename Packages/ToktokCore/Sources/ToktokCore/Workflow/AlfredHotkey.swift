import Foundation

// 워크플로 핫키 트리거의 순수 로직: 조합 표현, 키 코드 이름, macOS 단축키 표, 등록 계획(중복·시스템 충돌 판정).
// 실제 등록(Carbon RegisterEventHotKey)과 실행은 앱 계층(Toktok/Workflows/WorkflowHotkeys.swift)이 맡는다.

/// 핫키 조합: 가상 키 코드 + 수정키 (⌘⌥⌃⇧fn 만). Alfred 의 `hotkey`/`hotmod` 값을 그대로 담는다.
public struct HotkeyCombo: Sendable, Hashable {
    public var keyCode: Int
    public var modifiers: AlfredModifiers

    public init(keyCode: Int, modifiers: AlfredModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection([.command, .option, .control, .shift, .function])
    }

    /// "⌥⌘K" 처럼 표시. `keyString`(Alfred 의 hotstring)이 있으면 그것을, 없으면 키 코드 표의 이름을 쓴다. 한 글자 키는 대문자로.
    public func displayString(keyString: String = "") -> String {
        let key: String
        if keyString.isEmpty {
            key = KeyCodeNames.name(for: keyCode) ?? "key\(keyCode)"
        } else {
            key = keyString.count == 1 ? keyString.uppercased() : keyString
        }
        return modifiers.symbols + key
    }

    /// fn 은 Carbon 핫키로 등록할 수 없다
    public var usesFunctionModifier: Bool { modifiers.contains(.function) }

    /// 수정키 없이 단독으로 등록해도 되는 키: F1–F20 과 Help. 글자 입력·편집·이동에 쓰이지 않는다.
    public static let standaloneKeyCodes: Set<Int> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, // F1–F12
        105, 107, 113, 106, 64, 79, 80, 90, // F13–F20
        114, // Help
    ]

    /// ⌘·⌥·⌃ 가 하나도 없는(수정키 없음 또는 ⇧ 만) 일반 키. 전역 핫키로 등록하면 모든 앱에서 그 키 입력을 가로채므로 등록하지 않는다.
    /// F1–F20·Help 는 단독으로 써도 된다 (`standaloneKeyCodes`).
    public var requiresModifierToRegister: Bool {
        modifiers.intersection([.command, .option, .control]).isEmpty && !Self.standaloneKeyCodes.contains(keyCode)
    }

    /// 핫키를 누른 뒤 선택 텍스트를 ⌘C 합성으로 가져와도 되는지. 핫키 자신이 ⌘C 면 합성한 ⌘C 가 그 핫키를 다시 누를 수 있어 안 된다
    /// (그때는 손쉬운 사용 API 로 읽은 선택만 쓴다).
    public var allowsSynthesizedCopy: Bool {
        self != HotkeyCombo(keyCode: 8, modifiers: .command)
    }
}

/// 가상 키 코드(ANSI 미국 배열 기준) → 표시 이름. Carbon `kVK_*` 값과 같다.
public enum KeyCodeNames {
    public static func name(for keyCode: Int) -> String? {
        table[keyCode]
    }

    private static let table: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E",
        15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-",
        28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K",
        41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`", 51: "⌫", 53: "⎋",
        65: "Keypad .", 67: "Keypad *", 69: "Keypad +", 71: "Clear", 75: "Keypad /", 76: "Keypad ↩", 78: "Keypad -", 81: "Keypad =",
        82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2", 85: "Keypad 3", 86: "Keypad 4", 87: "Keypad 5", 88: "Keypad 6",
        89: "Keypad 7", 91: "Keypad 8", 92: "Keypad 9",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11", 105: "F13", 107: "F14", 109: "F10",
        111: "F12", 113: "F15", 114: "Help", 115: "Home", 116: "Page Up", 117: "⌦", 118: "F4", 119: "End", 120: "F2",
        121: "Page Down", 122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
}

/// macOS 가 전역으로 쓰거나 거의 모든 앱이 쓰는 단축키. 같은 조합의 워크플로 핫키는 동작하지 않거나 그 앱의 기능을 가로채므로 설정 창에 경고한다.
public struct SystemShortcut: Sendable, Equatable, Hashable {
    public enum Kind: Sendable, Equatable, Hashable {
        /// macOS 전역 (Spotlight, 앱 전환, 스크린샷 …): 시스템이 먼저 가로채 핫키가 오지 않을 수 있다
        case system
        /// 대부분의 앱이 쓰는 표준 단축키 (⌘Q, ⌘C …): 핫키가 이기므로 그 앱의 기능을 못 쓰게 된다
        case application
    }

    public var combo: HotkeyCombo
    public var name: String
    public var kind: Kind

    public init(combo: HotkeyCombo, name: String, kind: Kind) {
        self.combo = combo
        self.name = name
        self.kind = kind
    }
}

public enum SystemShortcuts {
    public static func conflict(with combo: HotkeyCombo) -> SystemShortcut? {
        all.first { $0.combo == combo }
    }

    /// 기본 단축키 기준 (시스템 설정에서 바꿨으면 다를 수 있다). 키 코드는 ANSI 미국 배열.
    public static let all: [SystemShortcut] = {
        func s(_ keyCode: Int, _ modifiers: AlfredModifiers, _ name: String) -> SystemShortcut {
            SystemShortcut(combo: HotkeyCombo(keyCode: keyCode, modifiers: modifiers), name: name, kind: .system)
        }
        func a(_ keyCode: Int, _ modifiers: AlfredModifiers, _ name: String) -> SystemShortcut {
            SystemShortcut(combo: HotkeyCombo(keyCode: keyCode, modifiers: modifiers), name: name, kind: .application)
        }
        return [
            s(49, .command, "Spotlight"),
            s(49, [.command, .option], "Finder 검색 윈도우"),
            s(49, .control, "입력 소스 전환"),
            s(49, [.control, .option], "입력 메뉴"),
            s(49, [.control, .command], "이모지와 기호"),
            s(48, .command, "앱 전환기"),
            s(48, [.command, .shift], "앱 전환기"),
            s(20, [.command, .shift], "스크린샷 (전체 화면)"),
            s(21, [.command, .shift], "스크린샷 (선택 영역)"),
            s(23, [.command, .shift], "스크린샷 도구"),
            s(12, [.control, .command], "화면 잠금"),
            s(53, [.command, .option], "강제 종료"),
            s(126, .control, "Mission Control"),
            s(125, .control, "응용 프로그램 윈도우"),
            s(123, .control, "왼쪽 Space 로 이동"),
            s(124, .control, "오른쪽 Space 로 이동"),
            s(2, [.command, .option], "Dock 가리기"),
            s(3, [.control, .command], "전체 화면"),
            s(103, [], "데스크탑 보기 (F11)"),
            a(12, .command, "종료"),
            a(13, .command, "닫기"),
            a(13, [.command, .shift], "모두 닫기"),
            a(4, .command, "가리기"),
            a(4, [.command, .option], "다른 앱 가리기"),
            a(46, .command, "최소화"),
            a(45, .command, "새로 만들기"),
            a(45, [.command, .shift], "새 윈도우"),
            a(31, .command, "열기"),
            a(1, .command, "저장"),
            a(1, [.command, .shift], "별도 저장"),
            a(35, .command, "프린트"),
            a(6, .command, "실행 취소"),
            a(6, [.command, .shift], "실행 복귀"),
            a(7, .command, "오려두기"),
            a(8, .command, "복사"),
            a(9, .command, "붙여넣기"),
            a(9, [.command, .option, .shift], "서식 없이 붙여넣기"),
            a(0, .command, "전체 선택"),
            a(3, .command, "찾기"),
            a(17, .command, "새 탭"),
            a(17, [.command, .shift], "닫은 탭 다시 열기"),
            a(15, .command, "다시 로드"),
            a(37, .command, "주소 막대"),
            a(43, .command, "설정"),
        ]
    }()
}

/// 등록 후보: 켜진 워크플로의 핫키 객체 하나
public struct HotkeyCandidate: Sendable, Equatable, Identifiable {
    public var workflowID: String
    public var workflowName: String
    public var objectUID: String
    public var trigger: AlfredHotkeyTrigger
    /// 사용자가 설정 창에서 끄지 않았는지
    public var isEnabled: Bool

    public init(workflowID: String, workflowName: String, objectUID: String, trigger: AlfredHotkeyTrigger, isEnabled: Bool = true) {
        self.workflowID = workflowID
        self.workflowName = workflowName
        self.objectUID = objectUID
        self.trigger = trigger
        self.isEnabled = isEnabled
    }

    /// 설정 저장 키이기도 한 식별자 ("<워크플로 ID>#<객체 uid>")
    public var id: String { Self.id(workflowID: workflowID, objectUID: objectUID) }

    public static func id(workflowID: String, objectUID: String) -> String {
        "\(workflowID)#\(objectUID)"
    }
}

/// 후보 하나의 계획 결과
public enum HotkeyStatus: Sendable, Equatable {
    /// 등록한다
    case registered
    /// 사용자가 껐다
    case disabled
    /// 키가 비어 있다 (Alfred 에서 아직 안 정했다)
    case unconfigured
    /// 등록하지 않는 핫키 (fn 조합, ⌘·⌥·⌃ 없는 일반 키, 모르는 `action` 값 등). 이유 문구를 담는다.
    case unsupported(String)
    /// 먼저 등록된 같은 조합이 있다 (그쪽만 동작)
    case duplicate(candidateID: String, workflowName: String)
    /// 관련 앱 규칙(`relatedAppsMode`)상 지금 앞 앱에서는 동작하지 않아 등록하지 않는다. 앞 앱이 바뀌면 다시 계획한다.
    case inactiveInFrontmostApp
}

public struct HotkeyPlanEntry: Sendable, Equatable, Identifiable {
    public var candidate: HotkeyCandidate
    public var status: HotkeyStatus
    /// macOS 나 표준 앱 단축키와 겹치면 그 단축키 (경고용. 등록은 그대로 한다)
    public var systemConflict: SystemShortcut?
    /// 같은 조합을 쓰는 다른 후보들의 워크플로 이름 (켜졌고 톡톡이 실행할 수 있는 것만. 앞 앱과 무관)
    public var sharedWith: [String]
    /// `sharedWith` 가운데 관련 앱 범위까지 겹쳐 같은 앱에서 함께 눌릴 수 있는 것 (실제 중복. 경고용).
    /// `sharedWith` 는 있는데 이것이 비면 앱별로 나눠 쓰는 것이라 충돌이 아니다.
    public var overlappingWith: [String]

    public init(candidate: HotkeyCandidate, status: HotkeyStatus, systemConflict: SystemShortcut? = nil, sharedWith: [String] = [], overlappingWith: [String] = []) {
        self.candidate = candidate
        self.status = status
        self.systemConflict = systemConflict
        self.sharedWith = sharedWith
        self.overlappingWith = overlappingWith
    }

    public var id: String { candidate.id }
    public var isRegistered: Bool { status == .registered }
    /// 지금 등록됐거나, 관련 앱 규칙에 맞는 앱이 앞에 오면 등록되는 핫키 (설정 창의 "등록됨" 개수).
    /// "이 앱들에서만" 인데 앱이 비어 어디서도 동작하지 않는 것은 빠진다.
    public var isArmed: Bool {
        status == .registered || status == .inactiveInFrontmostApp && candidate.trigger.isActiveAnywhere
    }
    /// 같은 조합을 관련 앱으로 나눠 쓴다 (충돌 아님)
    public var isSplitByApp: Bool { !sharedWith.isEmpty && overlappingWith.isEmpty }
    public var hasConflict: Bool { systemConflict != nil || !overlappingWith.isEmpty }
}

public struct HotkeyPlan: Sendable, Equatable {
    public var entries: [HotkeyPlanEntry]

    public init(entries: [HotkeyPlanEntry] = []) {
        self.entries = entries
    }

    public var registrations: [HotkeyPlanEntry] { entries.filter(\.isRegistered) }
    public var conflicts: [HotkeyPlanEntry] { entries.filter(\.hasConflict) }

    public func entry(id: String) -> HotkeyPlanEntry? {
        entries.first { $0.id == id }
    }

    public func entries(workflowID: String) -> [HotkeyPlanEntry] {
        entries.filter { $0.candidate.workflowID == workflowID }
    }
}

/// 등록 계획. 순수 함수.
///
/// 규칙 (후보 순서대로):
/// 1. 키가 비어 있으면 `.unconfigured`. 사용자가 껐으면 `.disabled` (조합은 차지하지 않는다).
/// 2. 톡톡이 실행하지 않거나 등록하면 안 되는 핫키는 `.unsupported` (조합을 차지하지 않는다):
///    `action` 이 0(워크플로로 전달)·1(런처 열기, workflows-8) 이 아닌 것, fn 이 든 조합(Carbon 핫키로 등록 불가),
///    ⌘·⌥·⌃ 없이 일반 키만 쓰는 조합(모든 앱의 입력을 가로챈다. F1–F20·Help 는 허용).
///    런처 열기 핫키도 전달 핫키와 똑같이 조합을 차지하고 중복을 센다.
/// 3. 관련 앱 규칙상 `frontmostBundleID` 앱에서 동작하지 않으면 `.inactiveInFrontmostApp` (조합을 차지하지 않는다).
///    그래서 같은 조합을 앱별로 나눠 쓰는 후보들은 앞 앱에 맞는 쪽이 등록된다. 앞 앱이 바뀌면 호출자가 다시 계획한다.
/// 4. 같은 조합이 이미 등록됐으면 `.duplicate` (먼저 온 것만 등록). 아니면 `.registered`.
/// 5. 등록 여부와 무관하게 macOS·표준 앱 단축키 표에 있으면 `systemConflict` 를 붙인다 (경고만).
/// 6. 실행할 수 있는 켜진 후보끼리 같은 조합이면 서로의 워크플로 이름을 `sharedWith` 에, 그중 관련 앱 범위까지 겹치는 것은
///    `overlappingWith` 에 넣는다 (앞 앱과 무관하게 정해진다).
public enum HotkeyPlanner {
    /// 앞 앱을 모르는 계획 (`frontmostBundleID` nil: "이 앱들에서만" 규칙의 핫키는 등록하지 않는다)
    public static func plan(_ candidates: [HotkeyCandidate]) -> HotkeyPlan {
        plan(candidates, frontmostBundleID: nil)
    }

    public static func plan(_ candidates: [HotkeyCandidate], frontmostBundleID: String?) -> HotkeyPlan {
        var entries: [HotkeyPlanEntry] = []
        /// 계획 단계 2 를 통과한(실행할 수 있는) 후보인지. 중복 표시는 이것들끼리만 센다.
        var eligible: [Bool] = []
        var taken: [HotkeyCombo: HotkeyCandidate] = [:]
        for candidate in candidates {
            guard let combo = candidate.trigger.combo else {
                entries.append(HotkeyPlanEntry(candidate: candidate, status: .unconfigured))
                eligible.append(false)
                continue
            }
            let conflict = SystemShortcuts.conflict(with: combo)
            let status: HotkeyStatus
            var isEligible = false
            if !candidate.isEnabled {
                status = .disabled
            } else if candidate.trigger.actionKind == nil {
                status = .unsupported("모르는 핫키 동작(action \(candidate.trigger.action))이라 실행하지 않습니다")
            } else if combo.usesFunctionModifier {
                status = .unsupported("fn 키 조합은 전역 핫키로 등록할 수 없습니다")
            } else if combo.requiresModifierToRegister {
                status = .unsupported("⌘·⌥·⌃ 없이 일반 키만 쓰는 핫키는 모든 앱의 입력을 가로채므로 등록하지 않습니다")
            } else if !candidate.trigger.isActive(frontmostBundleID: frontmostBundleID) {
                status = .inactiveInFrontmostApp
                isEligible = true
            } else if let first = taken[combo] {
                status = .duplicate(candidateID: first.id, workflowName: first.workflowName)
                isEligible = true
            } else {
                taken[combo] = candidate
                status = .registered
                isEligible = true
            }
            entries.append(HotkeyPlanEntry(candidate: candidate, status: status, systemConflict: conflict))
            eligible.append(isEligible)
        }
        // 실행할 수 있는 켜진 후보끼리의 중복 표시 (양쪽 모두)
        for index in entries.indices where eligible[index] {
            let trigger = entries[index].candidate.trigger
            let others = entries.indices.filter {
                $0 != index && eligible[$0] && entries[$0].candidate.trigger.combo == trigger.combo
            }
            entries[index].sharedWith = others.map { entries[$0].candidate.workflowName }
            entries[index].overlappingWith = others
                .filter { trigger.appScopeOverlaps(entries[$0].candidate.trigger) }
                .map { entries[$0].candidate.workflowName }
        }
        return HotkeyPlan(entries: entries)
    }
}

/// 핫키 트리거의 동작 (`action`)
public enum AlfredHotkeyAction: Int, Sendable, Equatable {
    /// "Pass your {query} through to the workflow": 연결된 체인을 실행한다
    case passThroughToWorkflow = 0
    /// "Show Alfred": 런처를 접두어 + 인자로 연다 (톡톡 런처)
    case showLauncher = 1
}

extension AlfredHotkeyTrigger {
    /// 앞 앱 이름 변수의 기본 이름. `[가정]` 공개 표본에서 가장 흔한 이름 (빈 이름 6곳, "focusedapp" 6곳).
    public static let defaultFocusedAppVariableName = "focusedapp"

    /// 모르는 `action` 값이면 nil (등록하지 않는다)
    public var actionKind: AlfredHotkeyAction? { AlfredHotkeyAction(rawValue: action) }

    /// 눌리면 톡톡 런처를 여는 핫키인지 (`action` 1, workflows-8)
    public var opensLauncher: Bool { actionKind == .showLauncher }

    /// `setsFocusedAppVariable` 일 때 쓸 변수 이름 (비면 기본 이름)
    public var focusedAppVariableNameOrDefault: String {
        let trimmed = focusedAppVariableName.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? Self.defaultFocusedAppVariableName : trimmed
    }

    /// 런처 열기 핫키가 입력 창에 넣을 글. `argumentValue` 는 앱이 가져온 선택·클립보드·찾기 보드 내용.
    /// - 선택·클립보드·찾기 보드: `argumentText`(키워드 접두어, 예 "d ") + 값 (hzlzh/AlfredWorkflow.com 표본: argumenttext "d ", argument 1)
    /// - 고정 글: `argumentText` 그대로
    /// - 없음(또는 모르는 값): 빈 글 `[가정]`
    /// 커서는 `placesCursorLeft` 면 글 맨 앞, 아니면 끝 `[가정]`.
    public func launcherText(argumentValue: String) -> String {
        switch argumentKind {
        case .selection, .clipboard, .findPasteboard: argumentText + argumentValue
        case .text: argumentText
        case .none: ""
        }
    }

    /// 관련 앱 규칙상 어떤 앞 앱에서든 동작할 수 있는지 ("이 앱들에서만" 인데 앱이 비어 있으면 false)
    public var isActiveAnywhere: Bool { appScopeOverlaps(self) }

    /// 관련 앱 규칙상 두 핫키가 같은 앞 앱(앞 앱 없음 포함)에서 함께 동작할 수 있는지. 같은 조합이면 실제로 부딪히는지를 뜻한다.
    /// 모드: 0(또는 모르는 값) 어디서나, 1 `relatedApps` 에서만, 2 `relatedApps` 밖에서만 (`isActive(frontmostBundleID:)` 와 같은 해석).
    public func appScopeOverlaps(_ other: AlfredHotkeyTrigger) -> Bool {
        switch (appScope, other.appScope) {
        case (.never, _), (_, .never):
            return false
        case (.everywhere, _), (_, .everywhere):
            return true
        case let (.only(a), .only(b)):
            return !a.isDisjoint(with: b)
        case let (.only(a), .except(b)), let (.except(b), .only(a)):
            return !a.isSubset(of: b)
        case (.except, .except):
            // 둘 다에 없는 앱(또는 앞 앱 없음)에서는 함께 동작한다
            return true
        }
    }

    private enum AppScope {
        case everywhere
        case never
        case only(Set<String>)
        case except(Set<String>)
    }

    private var appScope: AppScope {
        switch relatedAppsMode {
        case 1: relatedApps.isEmpty ? .never : .only(Set(relatedApps))
        case 2: relatedApps.isEmpty ? .everywhere : .except(Set(relatedApps))
        default: .everywhere
        }
    }
}
