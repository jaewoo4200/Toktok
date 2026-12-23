import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 런처 호출 핫키 (clipboard-snippets-ui-22)와 스니펫 뷰어 핫키 (clipboard-snippets-ui-10). 가짜 registrar·가짜 런처·메모리 UserDefaults 만 쓴다.
@Suite("ToktokHotkeys")
@MainActor
struct ToktokHotkeysTests {
    let optionSpace = HotkeyCombo(keyCode: 49, modifiers: .option)
    let controlOptionS = HotkeyCombo(keyCode: 1, modifiers: [.control, .option])

    // MARK: - 설정

    @Test func triggerSettingsDefaultToDoubleTapWithOptionSpaceReady() {
        let defaults = TestSupport.makeDefaults("trigger-hotkey").defaults
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.triggerMode == .doubleTap, "지금까지의 동작(더블 탭)이 기본")
        #expect(settings.triggerHotkey == optionSpace, "Alfred 기본 ⌥Space 가 준비돼 있다")
        #expect(settings.launcherHotkey == nil, "더블 탭만이면 등록할 핫키가 없다")

        settings.triggerMode = .both
        settings.triggerHotkey = controlOptionS
        let reopened = SettingsStore(defaults: defaults)
        #expect(reopened.triggerMode == .both)
        #expect(reopened.launcherHotkey == controlOptionS)

        reopened.triggerHotkey = nil
        #expect(SettingsStore(defaults: defaults).triggerHotkey == nil, "지우면 -1 로 저장해 기본값으로 돌아가지 않는다")
    }

    @Test func triggerModeDecidesWhichInputsOpenTheLauncher() {
        #expect(TriggerMode.doubleTap.usesDoubleTap && !TriggerMode.doubleTap.usesHotkey)
        #expect(!TriggerMode.hotkey.usesDoubleTap && TriggerMode.hotkey.usesHotkey)
        #expect(TriggerMode.both.usesDoubleTap && TriggerMode.both.usesHotkey)
    }

    @Test func snippetViewerHotkeyIsOffByDefaultAndPersists() {
        let defaults = TestSupport.makeDefaults("snippet-viewer-hotkey").defaults
        let settings = SnippetViewerHotkeySettings(defaults: defaults)
        #expect(settings.hotkey == nil)
        settings.hotkey = controlOptionS
        #expect(SnippetViewerHotkeySettings(defaults: defaults).hotkey == controlOptionS)
        settings.hotkey = nil
        #expect(SnippetViewerHotkeySettings(defaults: defaults).hotkey == nil)

        let features = FeatureSettings(defaults: TestSupport.makeDefaults("snippet-viewer-features").defaults)
        settings.hotkey = controlOptionS
        #expect(ToktokHotkeys.snippetViewerHotkey(settings: settings, features: features) == controlOptionS)
        features.snippetsEnabled = false
        #expect(ToktokHotkeys.snippetViewerHotkey(settings: settings, features: features) == nil, "스니펫 기능이 꺼지면 등록하지 않는다")
    }

    // MARK: - 런처 호출 핫키 등록

    @Test func launcherHotkeyRegistersOnlyWhileTheModeUsesIt() async {
        let settings = TestSupport.makeSettings()
        let registrar = FakeHotkeyRegistrar()
        var suspensions: [Bool] = []
        let controller = GlobalHotkeyController(
            name: ToktokHotkeyKind.launcher.name, source: .launcherHotkey, registrar: registrar,
            hotkey: { settings.launcherHotkey }, pressAction: ToktokHotkeys.launcherPressAction,
            workflowPlan: { HotkeyPlan() }, retryWorkflowHotkeys: {}, suspendOtherHotkeys: { suspensions.append($0) }
        )
        controller.start()
        #expect(controller.status == .off)
        #expect(registrar.combos.isEmpty)

        settings.triggerMode = .hotkey
        await TestSupport.waitUntil("키 조합으로 바꾸면 등록") { registrar.combos == [optionSpace] }
        settings.triggerMode = .both
        await Task.yield()
        #expect(registrar.combos == [optionSpace])
        settings.triggerHotkey = controlOptionS
        await TestSupport.waitUntil("새 조합") { registrar.combos == [controlOptionS] }
        settings.triggerMode = .doubleTap
        await TestSupport.waitUntil("더블 탭만이면 해제") { registrar.combos.isEmpty }

        settings.triggerMode = .hotkey
        await TestSupport.waitUntil("다시 등록") { registrar.combos == [controlOptionS] }
        controller.setRecording(true)
        #expect(suspensions == [true], "녹화하는 동안 다른 톡톡 핫키도 푼다")
        await TestSupport.waitUntil("녹화 중 해제") { registrar.combos.isEmpty }
        #expect(controller.status == .suspended)
        controller.setRecording(false)
        await TestSupport.waitUntil("녹화가 끝나면 다시") { registrar.combos == [controlOptionS] }
        controller.stop()
        #expect(registrar.combos.isEmpty)
    }

    @Test func launcherHotkeyPressTogglesTheLauncher() {
        let settings = TestSupport.makeSettings()
        settings.triggerMode = .hotkey
        let registrar = FakeHotkeyRegistrar()
        let presenter = FakeClipboardViewerPresenter()
        let controller = GlobalHotkeyController(
            name: ToktokHotkeyKind.launcher.name, source: .launcherHotkey, registrar: registrar,
            hotkey: { settings.launcherHotkey }, pressAction: ToktokHotkeys.launcherPressAction,
            workflowPlan: { HotkeyPlan() }, retryWorkflowHotkeys: {}, suspendOtherHotkeys: { _ in }
        )
        controller.presenter = presenter
        controller.start()

        registrar.press(optionSpace)
        #expect(presenter.shown.count == 1)
        #expect(presenter.shown.first?.query == nil, "평소처럼 연다 (마지막 입력 되살리기 포함)")
        #expect(presenter.shown.first?.source == .launcherHotkey)
        registrar.press(optionSpace)
        #expect(presenter.hideCount == 1, "열린 채 다시 누르면 닫는다")
        #expect(LauncherController.Invocation.launcherHotkey.usageCategory == .panelLauncherHotkey)
        #expect(LauncherController.Invocation.snippetHotkey.usageCategory == .panelSnippetHotkey)
    }

    @Test func workflowWithTheSameComboWinsOverTheLauncherHotkey() {
        let settings = TestSupport.makeSettings()
        settings.triggerMode = .hotkey
        let trigger = AlfredHotkeyTrigger(keyCode: optionSpace.keyCode, modifiers: optionSpace.modifiers)
        let candidate = HotkeyCandidate(workflowID: "wf", workflowName: "번역", objectUID: "obj", trigger: trigger)
        let plan = HotkeyPlan(entries: [HotkeyPlanEntry(candidate: candidate, status: .registered)])
        let registrar = FakeHotkeyRegistrar()
        let controller = GlobalHotkeyController(
            name: ToktokHotkeyKind.launcher.name, source: .launcherHotkey, registrar: registrar,
            hotkey: { settings.launcherHotkey }, pressAction: ToktokHotkeys.launcherPressAction,
            workflowPlan: { plan }, retryWorkflowHotkeys: {}, suspendOtherHotkeys: { _ in }
        )
        controller.start()
        #expect(controller.status == .workflowConflict(optionSpace, workflowName: "번역"))
        #expect(registrar.combos.isEmpty)
        #expect(controller.warnings(for: optionSpace).first?.contains("런처 호출 핫키는 등록되지 않습니다") == true)
    }

    // MARK: - 스니펫 뷰어 핫키 눌림

    @Test func snippetViewerPressOpensTheFirstSnippetKeywordAndToggles() {
        #expect(ToktokHotkeys.snippetViewerPressAction(isVisible: false, query: "", keywordField: "snip") == .open(query: "snip "))
        #expect(ToktokHotkeys.snippetViewerPressAction(isVisible: false, query: "", keywordField: " Sn , snippets") == .open(query: "sn "))
        #expect(ToktokHotkeys.snippetViewerPressAction(isVisible: true, query: "sn 회의", keywordField: "sn, snippets") == .hide)
        #expect(ToktokHotkeys.snippetViewerPressAction(isVisible: true, query: "snippets", keywordField: "sn, snippets") == .hide)
        #expect(ToktokHotkeys.snippetViewerPressAction(isVisible: true, query: "clip", keywordField: "snip") == .open(query: "snip "),
                "다른 뷰어가 열려 있으면 스니펫 목록으로 바꾼다")
        #expect(ToktokHotkeys.snippetViewerPressAction(isVisible: false, query: "", keywordField: " , ") == .open(query: "snip "),
                "키워드 칸이 비면 기본 snip")
    }

    // MARK: - 경고

    @Test func warnsWhenAnotherToktokHotkeyUsesTheSameCombo() {
        let warnings = HotkeyRecorderRules.warnings(
            for: optionSpace, workflowPlan: HotkeyPlan(), hotkeyName: ToktokHotkeyKind.launcher.name,
            otherHotkeys: [(ToktokHotkeyKind.clipboardViewer.name, optionSpace), (ToktokHotkeyKind.snippetViewer.name, controlOptionS)]
        )
        #expect(warnings == ["클립보드 뷰어 핫키와 같은 조합입니다 (톡톡 안에서는 하나만 등록되고, 먼저 켜진 쪽이 받습니다)"])
        #expect(HotkeyRecorderRules.warnings(for: optionSpace, workflowPlan: HotkeyPlan()).isEmpty, "기존 두 인자 호출은 그대로")
    }

    @Test func menuShortcutTextFollowsTheMode() {
        #expect(TriggerMode.shortcutText(mode: .doubleTap, modifier: .option, hotkey: optionSpace) == "⌥⌥")
        #expect(TriggerMode.shortcutText(mode: .hotkey, modifier: .option, hotkey: optionSpace) == "⌥Space")
        #expect(TriggerMode.shortcutText(mode: .both, modifier: .command, hotkey: optionSpace) == "⌘⌘ · ⌥Space")
        #expect(TriggerMode.shortcutText(mode: .hotkey, modifier: .option, hotkey: nil) == "⌥⌥", "핫키가 없으면 더블 탭 표시")
    }

    @Test func helpTextFollowsTheMode() {
        #expect(TriggerHotkeySettingsView.helpText(mode: .doubleTap, modifier: .option, hotkey: optionSpace).hasPrefix("⌥⌥ 더블 탭으로"))
        #expect(TriggerHotkeySettingsView.helpText(mode: .hotkey, modifier: .option, hotkey: optionSpace).hasPrefix("⌥Space 로 엽니다"))
        #expect(TriggerHotkeySettingsView.helpText(mode: .both, modifier: .command, hotkey: optionSpace).contains("⌘⌘ 더블 탭과 ⌥Space"))
        // 다른 인스턴스가 전역 입력을 맡았다는 단서는 도움말이 아니라 상태 줄이 말한다 (더블 탭도 꺼지므로, 리뷰 G 24)
        #expect(!TriggerHotkeySettingsView.helpText(mode: .both, modifier: .command, hotkey: optionSpace).contains("인스턴스"))
        #expect(TriggerHotkeySettingsView.ownershipNotice(nil) == nil, "맡은 인스턴스에서는 줄이 없다")
        let notice = TriggerHotkeySettingsView.ownershipNotice("다른 톡톡 인스턴스(pid 7)가 전역 입력·클립보드 기록을 맡고 있음")
        #expect(notice?.hasPrefix("다른 톡톡 인스턴스(pid 7)") == true)
        #expect(notice?.contains("더블 탭으로도 호출 핫키로도 열리지 않습니다") == true)
    }

    // MARK: - 실제로 여는 방식 (리뷰 D 12·29·33번: '키 조합만' 이어도 런처를 여는 키보드 길이 남는다)

    @Test func effectiveModeFallsBackToDoubleTapWhenTheHotkeyCannotOpen() {
        let failed = GlobalHotkeyController.Status.failed(optionSpace, message: "거절")
        let conflict = GlobalHotkeyController.Status.workflowConflict(optionSpace, workflowName: "번역")
        // (호출 방식, 핫키, 런처 호출 핫키 상태, 실제로 여는 방식)
        let table: [(TriggerMode, HotkeyCombo?, GlobalHotkeyController.Status, TriggerMode)] = [
            (.doubleTap, optionSpace, .off, .doubleTap),
            (.doubleTap, nil, .off, .doubleTap),
            (.hotkey, optionSpace, .registered(optionSpace), .hotkey),
            (.hotkey, nil, .off, .doubleTap),
            (.hotkey, optionSpace, failed, .doubleTap),
            (.hotkey, optionSpace, conflict, .doubleTap),
            (.hotkey, optionSpace, .off, .doubleTap),
            // 맡지 않은 인스턴스(시작 전)와 녹화 중은 되돌리지 않는다
            (.hotkey, optionSpace, .stopped, .hotkey),
            (.hotkey, optionSpace, .suspended, .hotkey),
            (.hotkey, nil, .stopped, .doubleTap),
            (.both, optionSpace, .registered(optionSpace), .both),
            (.both, optionSpace, failed, .doubleTap),
            (.both, nil, .off, .doubleTap),
            (.both, optionSpace, .stopped, .both),
        ]
        for (index, (mode, hotkey, status, expected)) in table.enumerated() {
            #expect(TriggerMode.effective(mode: mode, hotkey: hotkey, hotkeyStatus: status) == expected, "\(index)")
            #expect(TriggerMode.allowsDoubleTap(mode: mode, hotkey: hotkey, hotkeyStatus: status) == expected.usesDoubleTap, "\(index)")
        }
    }

    @Test func menuShortcutShowsTheKeysThatActuallyOpen() {
        let failed = GlobalHotkeyController.Status.failed(optionSpace, message: "거절")
        func text(_ mode: TriggerMode, _ status: GlobalHotkeyController.Status) -> String {
            TriggerMode.shortcutText(
                mode: TriggerMode.effective(mode: mode, hotkey: optionSpace, hotkeyStatus: status), modifier: .option, hotkey: optionSpace
            )
        }
        #expect(text(.hotkey, .registered(optionSpace)) == "⌥Space")
        #expect(text(.hotkey, failed) == "⌥⌥", "등록 실패면 더블 탭으로 연다")
        #expect(text(.both, .registered(optionSpace)) == "⌥⌥ · ⌥Space")
        #expect(text(.both, failed) == "⌥⌥", "열리지 않는 핫키는 보이지 않는다")
    }

    @Test func settingsWarnWhenKeyComboOnlyFallsBackToDoubleTap() {
        let failed = GlobalHotkeyController.Status.failed(optionSpace, message: "거절")
        func notice(_ mode: TriggerMode, _ hotkey: HotkeyCombo?, _ status: GlobalHotkeyController.Status) -> String? {
            TriggerMode.doubleTapFallbackNotice(mode: mode, modifier: .option, hotkey: hotkey, hotkeyStatus: status)
        }
        #expect(notice(.hotkey, nil, .off)?.hasPrefix("호출 핫키가 없어 ⌥⌥ 더블 탭으로 엽니다") == true)
        #expect(notice(.hotkey, optionSpace, failed)?.hasPrefix("호출 핫키가 등록되지 않아 ⌥⌥ 더블 탭으로도 엽니다") == true)
        #expect(notice(.hotkey, optionSpace, .workflowConflict(optionSpace, workflowName: "번역")) != nil)
        #expect(notice(.hotkey, optionSpace, .registered(optionSpace)) == nil)
        #expect(notice(.hotkey, optionSpace, .stopped) == nil, "맡지 않은 인스턴스는 되돌리지 않으므로 경고도 없다")
        #expect(notice(.both, optionSpace, failed) == nil, "둘 다면 더블 탭은 원래 켜져 있다 (실패는 failureText 가 알린다)")
        #expect(notice(.doubleTap, nil, .off) == nil)
    }

    @Test func helpTextNeverSaysANonexistentHotkeyOpens() {
        for mode in TriggerMode.allCases {
            #expect(!TriggerHotkeySettingsView.helpText(mode: mode, modifier: .option, hotkey: nil).contains("핫키 없음"), "\(mode)")
        }
        // 되돌림 안내는 경고 줄 하나만: 도움말 줄은 같은 말을 되풀이하지 않는다
        #expect(!TriggerHotkeySettingsView.helpText(mode: .hotkey, modifier: .option, hotkey: nil).contains("더블 탭"))
        #expect(TriggerHotkeySettingsView.helpText(mode: .both, modifier: .option, hotkey: nil).hasPrefix("⌥⌥ 더블 탭으로 엽니다"))
    }

    @Test func onboardingSentenceFollowsTheMode() {
        #expect(TriggerMode.openingSentence(mode: .doubleTap, modifier: .option, hotkey: optionSpace) == "⌥ 키를 두 번 톡톡 누르면 런처가 열립니다.")
        #expect(TriggerMode.openingSentence(mode: .hotkey, modifier: .option, hotkey: optionSpace) == "⌥Space 를 누르면 런처가 열립니다.")
        #expect(TriggerMode.openingSentence(mode: .both, modifier: .command, hotkey: optionSpace)
                == "⌘ 키를 두 번 톡톡 누르거나 ⌥Space 를 누르면 런처가 열립니다.")
        #expect(TriggerMode.openingSentence(mode: .hotkey, modifier: .option, hotkey: nil) == "⌥ 키를 두 번 톡톡 누르면 런처가 열립니다.")
    }

    // MARK: - 스니펫 뷰어 핫키 줄 (리뷰 D 36번)

    @Test func snippetViewerRowSaysTheHotkeyIsOffWhileSnippetsAreDisabled() {
        let combo = controlOptionS
        let registrar = FakeHotkeyRegistrar()
        registrar.refused = [combo]
        let controller = GlobalHotkeyController(
            name: ToktokHotkeyKind.snippetViewer.name, source: .snippetHotkey, registrar: registrar,
            hotkey: { combo }, pressAction: { _, _ in .hide },
            workflowPlan: { HotkeyPlan() }, retryWorkflowHotkeys: {}, suspendOtherHotkeys: { _ in }
        )
        controller.start()
        defer { controller.stop() }
        let notice = SnippetViewerHotkeyRow.snippetsDisabledNotice

        #expect(SnippetViewerHotkeyRow.messages(snippetsEnabled: false, hotkey: controlOptionS, hotkeys: controller) == [notice],
                "꺼져 있으면 그 사실 하나만 (등록하지 않으니 실패·겹침은 보이지 않는다)")
        #expect(SnippetViewerHotkeyRow.messages(snippetsEnabled: false, hotkey: nil, hotkeys: controller) == [notice])
        #expect(SnippetViewerHotkeyRow.messages(snippetsEnabled: true, hotkey: nil, hotkeys: controller).isEmpty)
        let enabled = SnippetViewerHotkeyRow.messages(snippetsEnabled: true, hotkey: controlOptionS, hotkeys: controller)
        #expect(!enabled.contains(notice))
        #expect(enabled.first?.hasPrefix("핫키를 등록하지 못했습니다") == true, "켜져 있으면 예전처럼 등록 실패를 알린다")
    }
}
