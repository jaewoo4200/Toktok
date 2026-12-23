import Foundation
import Testing
@testable import ToktokCore

/// 핫키 트리거의 'Show Alfred' 동작 (action 1): 런처를 접두어 + 인자로 연다 (workflows-8)
@Suite("AlfredHotkeyShowLauncher")
struct AlfredHotkeyShowLauncherTests {
    @Test func parserReadsShowAlfredFields() {
        let object = AlfredWorkflowParser.parseObject([
            "uid": "HK",
            "type": "alfred.workflow.trigger.hotkey",
            "config": [
                "action": 1, "argument": 1, "argumenttext": "d ", "hotkey": 17, "hotmod": 1_572_864, "hotstring": "T",
                "leftcursor": true, "focusedappvariable": true, "focusedappvariablename": "front_app", "modsmode": 0,
            ] as [String: Any],
        ])
        #expect(object.config == .hotkey(AlfredHotkeyTrigger(
            keyCode: 17, modifiers: [.command, .option], keyString: "T", argument: 1, argumentText: "d ", action: 1,
            placesCursorLeft: true, setsFocusedAppVariable: true, focusedAppVariableName: "front_app"
        )))
    }

    @Test func showAlfredFieldsDefaultOff() {
        let object = AlfredWorkflowParser.parseObject(["uid": "HK", "type": "alfred.workflow.trigger.hotkey", "config": ["hotkey": 40] as [String: Any]])
        guard case .hotkey(let trigger) = object.config else {
            Issue.record("핫키가 아님")
            return
        }
        #expect(!trigger.placesCursorLeft)
        #expect(!trigger.setsFocusedAppVariable)
        #expect(trigger.focusedAppVariableName == "")
        #expect(trigger.actionKind == .passThroughToWorkflow)
    }

    @Test(arguments: [
        // 선택·클립보드·찾기 보드: 접두어(argumenttext) + 값
        (AlfredHotkeyArgument.selection.rawValue, "d ", "foo", "d foo"),
        (AlfredHotkeyArgument.clipboard.rawValue, "", "복사한 글", "복사한 글"),
        (AlfredHotkeyArgument.findPasteboard.rawValue, "find ", "x", "find x"),
        // 고정 글: argumenttext 그대로 (값은 쓰지 않는다)
        (AlfredHotkeyArgument.text.rawValue, "gh ", "무시", "gh "),
        // 없음: 빈 창 [가정]
        (AlfredHotkeyArgument.none.rawValue, "남은 글", "무시", ""),
        (99, "남은 글", "무시", ""),
    ])
    func launcherText(argument: Int, prefix: String, value: String, expected: String) {
        let trigger = AlfredHotkeyTrigger(argument: argument, argumentText: prefix, action: 1)
        #expect(trigger.launcherText(argumentValue: value) == expected)
    }

    @Test func focusedAppVariableNameFallsBack() {
        #expect(AlfredHotkeyTrigger(setsFocusedAppVariable: true).focusedAppVariableNameOrDefault == AlfredHotkeyTrigger.defaultFocusedAppVariableName)
        #expect(AlfredHotkeyTrigger(setsFocusedAppVariable: true, focusedAppVariableName: " app ").focusedAppVariableNameOrDefault == "app")
    }
}
