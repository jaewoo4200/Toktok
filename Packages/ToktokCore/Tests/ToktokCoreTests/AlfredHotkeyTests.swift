import Foundation
import Testing
@testable import ToktokCore

@Suite("AlfredHotkey")
struct AlfredHotkeyTests {
    private func candidate(
        _ workflow: String,
        _ uid: String = "hk",
        keyCode: Int = 40,
        modifiers: AlfredModifiers = [.command, .option],
        keyString: String = "k",
        argument: Int = 0,
        action: Int = 0,
        relatedApps: [String] = [],
        relatedAppsMode: Int = 0,
        enabled: Bool = true
    ) -> HotkeyCandidate {
        HotkeyCandidate(
            workflowID: "alfred:\(workflow)",
            workflowName: workflow,
            objectUID: uid,
            trigger: AlfredHotkeyTrigger(
                keyCode: keyCode, modifiers: modifiers, keyString: keyString, argument: argument, action: action,
                relatedApps: relatedApps, relatedAppsMode: relatedAppsMode
            ),
            isEnabled: enabled
        )
    }

    private static let xcode = "com.apple.dt.Xcode"
    private static let safari = "com.apple.Safari"

    private func isUnsupported(_ status: HotkeyStatus) -> Bool {
        if case .unsupported = status { return true }
        return false
    }

    // MARK: - 조합·표시

    @Test func comboKeepsOnlyHotkeyModifiers() {
        let combo = HotkeyCombo(keyCode: 40, modifiers: AlfredModifiers(rawValue: 0xFFFF_FFFF))
        #expect(combo.modifiers == [.command, .option, .control, .shift, .function])
        #expect(combo.usesFunctionModifier)
        #expect(!HotkeyCombo(keyCode: 40, modifiers: .command).usesFunctionModifier)
    }

    @Test func comboDisplayUsesKeyStringThenKeyCodeTable() {
        #expect(HotkeyCombo(keyCode: 40, modifiers: [.command, .option]).displayString() == "⌥⌘K")
        #expect(HotkeyCombo(keyCode: 49, modifiers: .command).displayString() == "⌘Space")
        #expect(HotkeyCombo(keyCode: 49, modifiers: .command).displayString(keyString: "Space") == "⌘Space")
        #expect(HotkeyCombo(keyCode: 36, modifiers: []).displayString(keyString: "↩") == "↩")
        #expect(HotkeyCombo(keyCode: 777, modifiers: .control).displayString() == "⌃key777")
        #expect(KeyCodeNames.name(for: 122) == "F1")
        #expect(KeyCodeNames.name(for: 126) == "↑")
        #expect(KeyCodeNames.name(for: 10) == nil)
    }

    @Test func triggerComboAndArgumentKind() {
        #expect(AlfredHotkeyTrigger().combo == nil)
        #expect(AlfredHotkeyTrigger(keyCode: 40, modifiers: .command).combo == HotkeyCombo(keyCode: 40, modifiers: .command))
        #expect(AlfredHotkeyTrigger(keyString: "a").combo == HotkeyCombo(keyCode: 0, modifiers: []))
        #expect(AlfredHotkeyTrigger(argument: 0).argumentKind == .none)
        #expect(AlfredHotkeyTrigger(argument: 1).argumentKind == .selection)
        #expect(AlfredHotkeyTrigger(argument: 2).argumentKind == .clipboard)
        #expect(AlfredHotkeyTrigger(argument: 3).argumentKind == .text)
        #expect(AlfredHotkeyTrigger(argument: 4).argumentKind == .findPasteboard)
        #expect(AlfredHotkeyTrigger(argument: 99).argumentKind == .none)
        #expect(AlfredHotkeyTrigger(action: 0).passesThroughToWorkflow)
        #expect(!AlfredHotkeyTrigger(action: 1).passesThroughToWorkflow)
        #expect(!AlfredHotkeyTrigger(action: 0).opensLauncher)
        #expect(AlfredHotkeyTrigger(action: 1).opensLauncher)
        #expect(AlfredHotkeyTrigger(action: 0).actionKind == .passThroughToWorkflow)
        #expect(AlfredHotkeyTrigger(action: 1).actionKind == .showLauncher)
        #expect(AlfredHotkeyTrigger(action: 2).actionKind == nil)
        #expect(!AlfredHotkeyTrigger(action: 2).passesThroughToWorkflow && !AlfredHotkeyTrigger(action: 2).opensLauncher)
    }

    @Test func relatedAppsModesGateTheHotkey() {
        let apps = ["com.apple.Notes", "org.mozilla.firefox"]
        let any = AlfredHotkeyTrigger(relatedApps: apps, relatedAppsMode: 0)
        #expect(any.isActive(frontmostBundleID: "com.apple.Safari"))
        #expect(any.isActive(frontmostBundleID: nil))

        let only = AlfredHotkeyTrigger(relatedApps: apps, relatedAppsMode: 1)
        #expect(only.isActive(frontmostBundleID: "com.apple.Notes"))
        #expect(!only.isActive(frontmostBundleID: "com.apple.Safari"))
        #expect(!only.isActive(frontmostBundleID: nil))

        let except = AlfredHotkeyTrigger(relatedApps: apps, relatedAppsMode: 2)
        #expect(!except.isActive(frontmostBundleID: "com.apple.Notes"))
        #expect(except.isActive(frontmostBundleID: "com.apple.Safari"))
        #expect(except.isActive(frontmostBundleID: nil))
    }

    @Test func parserReadsActionAndRelatedApps() {
        let object = AlfredWorkflowParser.parseObject([
            "uid": "HK",
            "type": "alfred.workflow.trigger.hotkey",
            "config": [
                "hotkey": 37, "hotmod": 1_048_576, "hotstring": "L", "argument": 1, "argumenttext": "",
                "action": 0, "relatedAppsMode": 1, "relatedApps": ["com.apple.Notes"],
            ] as [String: Any],
        ])
        guard case .hotkey(let trigger) = object.config else {
            Issue.record("핫키가 아님")
            return
        }
        #expect(trigger.combo == HotkeyCombo(keyCode: 37, modifiers: .command))
        #expect(trigger.argumentKind == .selection)
        #expect(trigger.relatedApps == ["com.apple.Notes"])
        #expect(trigger.relatedAppsMode == 1)
        #expect(trigger.displayString == "⌘L")
    }

    // MARK: - 시스템 단축키

    @Test func systemShortcutTableFindsKnownCombos() throws {
        let spotlight = try #require(SystemShortcuts.conflict(with: HotkeyCombo(keyCode: 49, modifiers: .command)))
        #expect(spotlight.name == "Spotlight")
        #expect(spotlight.kind == .system)
        let quit = try #require(SystemShortcuts.conflict(with: HotkeyCombo(keyCode: 12, modifiers: .command)))
        #expect(quit.kind == .application)
        #expect(SystemShortcuts.conflict(with: HotkeyCombo(keyCode: 40, modifiers: [.command, .option])) == nil)
        #expect(SystemShortcuts.conflict(with: HotkeyCombo(keyCode: 49, modifiers: [.command, .shift])) == nil, "수정키가 다르면 다른 조합")
        #expect(Set(SystemShortcuts.all.map(\.combo)).count == SystemShortcuts.all.count, "표에 같은 조합이 두 번 없다")
    }

    // MARK: - 계획

    @Test func planRegistersFirstAndMarksDuplicates() {
        let plan = HotkeyPlanner.plan([
            candidate("A"),
            candidate("B"),
            candidate("C", keyCode: 37, modifiers: [.command, .option], keyString: "l"),
        ])
        #expect(plan.entries.map(\.status) == [.registered, .duplicate(candidateID: "alfred:A#hk", workflowName: "A"), .registered])
        #expect(plan.registrations.map(\.candidate.workflowName) == ["A", "C"])
        #expect(plan.entries[0].sharedWith == ["B"])
        #expect(plan.entries[1].sharedWith == ["A"])
        #expect(plan.entries[2].sharedWith.isEmpty)
        #expect(plan.conflicts.map(\.candidate.workflowName) == ["A", "B"])
        #expect(plan.entry(id: "alfred:B#hk")?.status == .duplicate(candidateID: "alfred:A#hk", workflowName: "A"))
        #expect(plan.entries(workflowID: "alfred:C").count == 1)
    }

    @Test func disabledCandidateFreesTheCombo() {
        let plan = HotkeyPlanner.plan([candidate("A", enabled: false), candidate("B")])
        #expect(plan.entries.map(\.status) == [.disabled, .registered])
        #expect(plan.entries[0].sharedWith.isEmpty, "꺼진 후보는 중복에 세지 않는다")
        #expect(plan.entries[1].sharedWith.isEmpty)
    }

    @Test func unconfiguredAndFunctionKeyCombosAreNotRegistered() {
        let plan = HotkeyPlanner.plan([
            candidate("A", keyCode: 0, modifiers: [], keyString: ""),
            candidate("B", modifiers: [.command, .function]),
        ])
        #expect(plan.entries[0].status == .unconfigured)
        #expect(plan.entries[0].systemConflict == nil)
        guard case .unsupported = plan.entries[1].status else {
            Issue.record("fn 조합은 unsupported 여야 한다: \(plan.entries[1].status)")
            return
        }
        #expect(plan.registrations.isEmpty)
    }

    @Test func systemConflictIsReportedButStillRegistered() throws {
        let plan = HotkeyPlanner.plan([candidate("A", keyCode: 49, modifiers: .command, keyString: "Space")])
        let entry = try #require(plan.entries.first)
        #expect(entry.status == .registered)
        #expect(entry.systemConflict?.name == "Spotlight")
        #expect(entry.hasConflict)
        #expect(plan.conflicts.count == 1)
    }

    @Test func sameWorkflowCanHaveSeveralHotkeys() {
        let plan = HotkeyPlanner.plan([
            candidate("A", "h1", keyCode: 40),
            candidate("A", "h2", keyCode: 37, keyString: "l"),
        ])
        #expect(plan.registrations.count == 2)
        #expect(plan.entries.map(\.id) == ["alfred:A#h1", "alfred:A#h2"])
        #expect(HotkeyCandidate.id(workflowID: "alfred:A", objectUID: "h1") == "alfred:A#h1")
    }

    // MARK: - 실행하지 않을 핫키 (HOTKEY-2)

    @Test func showLauncherHotkeyIsRegisteredLikePassThrough() throws {
        // workflows-8: 'Show Alfred'(action 1) 핫키도 등록한다 (눌리면 톡톡 런처를 글과 함께 연다)
        let plan = HotkeyPlanner.plan([candidate("A", action: 1), candidate("B")])
        #expect(plan.entries[0].status == .registered)
        #expect(plan.entries[1].status == .duplicate(candidateID: plan.entries[0].candidate.id, workflowName: "A"), "같은 조합이면 먼저 온 것만")
        #expect(plan.entries[0].sharedWith == ["B"])
        #expect(plan.entries[1].sharedWith == ["A"])
    }

    @Test func unknownHotkeyActionIsNotRegisteredAndFreesCombo() throws {
        let plan = HotkeyPlanner.plan([candidate("A", action: 5), candidate("B")])
        #expect(isUnsupported(plan.entries[0].status), "모르는 동작의 핫키는 등록하지 않는다: \(plan.entries[0].status)")
        #expect(plan.entries[1].status == .registered, "앞의 실행하지 않을 핫키가 조합을 차지하지 않는다")
        #expect(plan.registrations.map(\.candidate.workflowName) == ["B"])
        #expect(plan.entries[1].sharedWith.isEmpty, "실행하지 않을 핫키는 중복에 세지 않는다")
        #expect(plan.entries[0].sharedWith.isEmpty)
        #expect(plan.conflicts.isEmpty)
    }

    @Test func relatedAppsGateDecidesRegistrationByFrontmost() {
        let only = [candidate("A", relatedApps: [Self.xcode], relatedAppsMode: 1)]
        #expect(HotkeyPlanner.plan(only, frontmostBundleID: Self.safari).registrations.isEmpty)
        #expect(HotkeyPlanner.plan(only, frontmostBundleID: Self.safari).entries[0].status == .inactiveInFrontmostApp)
        #expect(HotkeyPlanner.plan(only, frontmostBundleID: Self.xcode).registrations.count == 1)
        #expect(HotkeyPlanner.plan(only).registrations.isEmpty, "앞 앱을 모르면 '이 앱에서만' 핫키는 등록하지 않는다")

        let nowhere = [candidate("A", relatedApps: [], relatedAppsMode: 1)]
        for front in [Self.xcode, Self.safari, nil] as [String?] {
            #expect(HotkeyPlanner.plan(nowhere, frontmostBundleID: front).registrations.isEmpty)
            #expect(HotkeyPlanner.plan(nowhere, frontmostBundleID: front).entries[0].isArmed == false, "어디서도 동작하지 않으니 등록됨으로 세지 않는다")
        }
        #expect(!nowhere[0].trigger.isActiveAnywhere)
        #expect(only[0].trigger.isActiveAnywhere)

        let except = [candidate("A", relatedApps: [Self.xcode], relatedAppsMode: 2)]
        #expect(HotkeyPlanner.plan(except, frontmostBundleID: Self.safari).registrations.count == 1)
        #expect(HotkeyPlanner.plan(except, frontmostBundleID: Self.xcode).registrations.isEmpty)
        #expect(HotkeyPlanner.plan(except, frontmostBundleID: Self.xcode).entries[0].isArmed)
        #expect(HotkeyPlanner.plan(except).registrations.count == 1)
    }

    @Test func inactiveGatedCandidateFreesComboForNextOne() {
        // 먼저 오는 Xcode 전용 핫키가 Safari 앞에서는 조합을 차지하지 않아, 같은 조합의 어디서나 핫키가 등록된다
        let candidates = [candidate("A", relatedApps: [Self.xcode], relatedAppsMode: 1), candidate("B")]
        let inSafari = HotkeyPlanner.plan(candidates, frontmostBundleID: Self.safari)
        #expect(inSafari.entries.map(\.status) == [.inactiveInFrontmostApp, .registered])
        let inXcode = HotkeyPlanner.plan(candidates, frontmostBundleID: Self.xcode)
        #expect(inXcode.entries.map(\.status) == [.registered, .duplicate(candidateID: "alfred:A#hk", workflowName: "A")])
        // 앞 앱과 무관하게 Xcode 에서는 겹치므로 중복 경고
        #expect(inSafari.entries[1].overlappingWith == ["A"])
        #expect(inSafari.entries[1].hasConflict)
    }

    // MARK: - 같은 조합을 앱별로 나눠 쓰기 (HOTKEY-5)

    @Test func sameComboGatedForDifferentAppsPicksActiveOne() {
        let shiftCommandD: AlfredModifiers = [.command, .shift]
        let candidates = [
            candidate("A", keyCode: 2, modifiers: shiftCommandD, keyString: "D", relatedApps: [Self.xcode], relatedAppsMode: 1),
            candidate("B", keyCode: 2, modifiers: shiftCommandD, keyString: "D", relatedApps: [Self.safari], relatedAppsMode: 1),
        ]
        let inSafari = HotkeyPlanner.plan(candidates, frontmostBundleID: Self.safari)
        #expect(inSafari.registrations.map(\.candidate.workflowName) == ["B"])
        #expect(inSafari.entries.map(\.status) == [.inactiveInFrontmostApp, .registered])
        let inXcode = HotkeyPlanner.plan(candidates, frontmostBundleID: Self.xcode)
        #expect(inXcode.registrations.map(\.candidate.workflowName) == ["A"])
        let elsewhere = HotkeyPlanner.plan(candidates, frontmostBundleID: "com.example.other")
        #expect(elsewhere.registrations.isEmpty)
        #expect(elsewhere.entries.allSatisfy { $0.isArmed })

        // 앱별로 나뉜 것은 충돌이 아니다 (같은 조합인 것은 알려 준다)
        for plan in [inSafari, inXcode, elsewhere] {
            #expect(plan.entries[0].sharedWith == ["B"])
            #expect(plan.entries[1].sharedWith == ["A"])
            #expect(plan.entries.allSatisfy { $0.overlappingWith.isEmpty && $0.isSplitByApp && !$0.hasConflict })
            #expect(plan.conflicts.isEmpty)
        }
    }

    @Test func overlappingRelatedAppsStillMarkDuplicate() {
        let candidates = [
            candidate("A", relatedApps: [Self.xcode, Self.safari], relatedAppsMode: 1),
            candidate("B", relatedApps: [Self.safari], relatedAppsMode: 1),
        ]
        let inSafari = HotkeyPlanner.plan(candidates, frontmostBundleID: Self.safari)
        #expect(inSafari.entries.map(\.status) == [.registered, .duplicate(candidateID: "alfred:A#hk", workflowName: "A")])
        #expect(inSafari.entries[1].overlappingWith == ["A"])
        let inXcode = HotkeyPlanner.plan(candidates, frontmostBundleID: Self.xcode)
        #expect(inXcode.entries.map(\.status) == [.registered, .inactiveInFrontmostApp])
        #expect(inXcode.entries[1].hasConflict, "Safari 에서는 겹치므로 앞 앱과 무관하게 경고한다")
    }

    @Test func appScopeOverlapTruthTable() {
        func t(_ mode: Int, _ apps: [String] = []) -> AlfredHotkeyTrigger {
            AlfredHotkeyTrigger(keyCode: 40, modifiers: .command, relatedApps: apps, relatedAppsMode: mode)
        }
        let x = Self.xcode, s = Self.safari
        let cases: [(AlfredHotkeyTrigger, AlfredHotkeyTrigger, Bool)] = [
            (t(0), t(0), true),
            (t(0), t(1, [x]), true),
            (t(0), t(2, [x]), true),
            (t(0), t(1), false), // "이 앱에서만" 인데 앱이 없으면 어디서도 동작하지 않는다
            (t(1, [x]), t(1, [s]), false),
            (t(1, [x, s]), t(1, [s]), true),
            (t(1, [x]), t(2, [x]), false),
            (t(1, [x, s]), t(2, [x]), true),
            (t(2, [x]), t(2, [s]), true),
            (t(2, [x]), t(2, [x]), true), // 둘 다에 없는 앱(또는 앞 앱 없음)
            (t(7, [x]), t(1, [x]), true), // 모르는 모드는 어디서나
        ]
        for (a, b, expected) in cases {
            #expect(a.appScopeOverlaps(b) == expected, "\(a.relatedAppsMode)\(a.relatedApps) × \(b.relatedAppsMode)\(b.relatedApps)")
            #expect(b.appScopeOverlaps(a) == expected, "대칭")
        }
        // isActive 와 같은 해석인지: 겹친다고 한 쌍은 둘 다 활성인 앞 앱이 실제로 있다
        let fronts: [String?] = [x, s, "com.example.other", nil]
        for (a, b, expected) in cases {
            let together = fronts.contains { a.isActive(frontmostBundleID: $0) && b.isActive(frontmostBundleID: $0) }
            #expect(together == expected)
        }
    }

    // MARK: - ⌘·⌥·⌃ 없는 일반 키 (HOTKEY-1)

    @Test func bareOrShiftOnlyNonFunctionKeysAreNotRegistered() throws {
        let plan = HotkeyPlanner.plan([
            candidate("Space", keyCode: 49, modifiers: [], keyString: "Space"),
            candidate("A", keyCode: 0, modifiers: [], keyString: "a"),
            candidate("Esc", keyCode: 53, modifiers: [], keyString: ""),
            candidate("Return", keyCode: 36, modifiers: [], keyString: ""),
            candidate("Tab", keyCode: 48, modifiers: [], keyString: ""),
            candidate("Left", keyCode: 123, modifiers: [], keyString: ""),
            candidate("ShiftA", keyCode: 0, modifiers: [.shift], keyString: "a"),
            candidate("F5", keyCode: 96, modifiers: [], keyString: ""),
            candidate("F11", keyCode: 103, modifiers: [], keyString: ""),
            candidate("CmdA", keyCode: 0, modifiers: [.command], keyString: "a"),
        ])
        for entry in plan.entries.prefix(7) {
            #expect(isUnsupported(entry.status), "\(entry.candidate.workflowName): \(entry.status)")
            #expect(entry.sharedWith.isEmpty)
        }
        #expect(plan.entries[7].status == .registered)
        #expect(plan.entries[8].status == .registered)
        #expect(plan.entries[8].systemConflict?.name == "데스크탑 보기 (F11)")
        #expect(plan.entries[9].status == .registered)
        #expect(plan.registrations.count == 3)

        // 거부된 일반 키는 조합을 차지하지 않는다: 같은 조합의 두 번째도 duplicate 가 아니라 unsupported
        let twice = HotkeyPlanner.plan([
            candidate("A", keyCode: 49, modifiers: [], keyString: "Space"),
            candidate("B", keyCode: 49, modifiers: [], keyString: "Space"),
        ])
        #expect(twice.entries.allSatisfy { isUnsupported($0.status) })
        #expect(twice.conflicts.isEmpty)
    }

    @Test func modifierRequirementTable() {
        #expect(HotkeyCombo(keyCode: 49, modifiers: []).requiresModifierToRegister)
        #expect(HotkeyCombo(keyCode: 49, modifiers: .shift).requiresModifierToRegister)
        #expect(!HotkeyCombo(keyCode: 49, modifiers: .control).requiresModifierToRegister)
        #expect(!HotkeyCombo(keyCode: 49, modifiers: [.option, .shift]).requiresModifierToRegister)
        #expect(!HotkeyCombo(keyCode: 0, modifiers: .command).requiresModifierToRegister)
        for fKey in [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90, 114] {
            #expect(!HotkeyCombo(keyCode: fKey, modifiers: []).requiresModifierToRegister, "F 키·Help 단독은 허용: \(fKey)")
            #expect(!HotkeyCombo(keyCode: fKey, modifiers: .shift).requiresModifierToRegister)
        }
        #expect(HotkeyCombo.standaloneKeyCodes.count == 21)
    }

    // MARK: - ⌘C 핫키의 선택 텍스트 (HOTKEY-4)

    @Test func copyShortcutHotkeyMustNotSynthesizeCopy() {
        #expect(!HotkeyCombo(keyCode: 8, modifiers: .command).allowsSynthesizedCopy)
        #expect(HotkeyCombo(keyCode: 8, modifiers: [.command, .option]).allowsSynthesizedCopy)
        #expect(HotkeyCombo(keyCode: 8, modifiers: [.command, .shift]).allowsSynthesizedCopy)
        #expect(HotkeyCombo(keyCode: 9, modifiers: .command).allowsSynthesizedCopy)
        #expect(HotkeyCombo(keyCode: 40, modifiers: [.command, .option]).allowsSynthesizedCopy)
        // ⌘C 핫키 자체는 계속 등록된다 (앱 단축키 '복사' 와 겹친다고 경고)
        let plan = HotkeyPlanner.plan([candidate("A", keyCode: 8, modifiers: .command, keyString: "c", argument: 1)])
        #expect(plan.entries[0].status == .registered)
        #expect(plan.entries[0].systemConflict?.name == "복사")
    }
}
