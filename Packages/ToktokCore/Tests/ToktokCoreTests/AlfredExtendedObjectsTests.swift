import Foundation
import Testing
@testable import ToktokCore

/// Alfred 5 의 유틸리티·액션·출력·External Trigger 객체 파싱 (workflows-18·19·20·21).
/// 설정 사전은 공개 워크플로들의 info.plist 에서 키 이름과 값 모양만 보고 손으로 쓴 것이다.
@Suite("AlfredExtendedObjects")
struct AlfredExtendedObjectsTests {
    private func config(_ type: String, _ config: [String: Any]? = nil) -> AlfredObjectConfig {
        var object: [String: Any] = ["uid": "X", "type": type]
        if let config { object["config"] = config }
        return AlfredWorkflowParser.parse(dictionary: ["objects": [object]]).objects[0].config
    }

    // MARK: - 유틸리티

    @Test func transform() {
        #expect(config("alfred.workflow.utility.transform", ["type": 3]) == .transform(AlfredTransformUtility(type: 3)))
        #expect(AlfredTransformUtility(type: 0).kind == .trimWhitespace)
        #expect(AlfredTransformUtility(type: 1).kind == .upperCase)
        #expect(AlfredTransformUtility(type: 2).kind == .lowerCase)
        #expect(AlfredTransformUtility(type: 3).kind == .capitalCase)
        #expect(AlfredTransformUtility(type: 4).kind == .reverse)
        #expect(AlfredTransformUtility(type: 5).kind == .stripDiacritics)
        #expect(AlfredTransformUtility(type: 6).kind == .stripNonAlphanumeric)
        #expect(AlfredTransformUtility(type: 7).kind == nil, "모르는 값은 nil (실행 시 그대로 통과)")
        #expect(config("alfred.workflow.utility.transform") == .transform(AlfredTransformUtility(type: 0)))
    }

    @Test func replace() {
        let regex = config("alfred.workflow.utility.replace", [
            "matchmode": 1, "matchstring": #".*github.com\/([^\/?]*).*"#, "replacestring": "$1",
            "regexcaseinsensitive": true, "regexmultiline": false,
        ])
        #expect(regex == .replace(AlfredReplaceUtility(mode: .regex, matchString: #".*github.com\/([^\/?]*).*"#, replaceString: "$1", regexCaseInsensitive: true)))
        #expect(config("alfred.workflow.utility.replace", ["matchmode": 2, "matchstring": "", "replacestring": "비었음"])
            == .replace(AlfredReplaceUtility(mode: .emptyInput, replaceString: "비었음")))
        // 키가 없거나 모르는 모드는 String
        #expect(config("alfred.workflow.utility.replace") == .replace(AlfredReplaceUtility()))
        #expect(config("alfred.workflow.utility.replace", ["matchmode": 9]) == .replace(AlfredReplaceUtility(mode: .string)))
    }

    @Test func splitAndJoin() {
        #expect(config("alfred.workflow.utility.split", [
            "delimiter": "x", "outputas": 0, "trimarguments": true, "discardemptyarguments": false, "variableprefix": "size",
        ]) == .splitArgument(AlfredSplitUtility(delimiter: "x", output: .variables, trimsArguments: true, discardsEmptyArguments: false, variablePrefix: "size")))
        #expect(config("alfred.workflow.utility.split", ["delimiter": "\t", "outputas": 1, "trimarguments": false, "discardemptyarguments": true])
            == .splitArgument(AlfredSplitUtility(delimiter: "\t", output: .arguments, trimsArguments: false, discardsEmptyArguments: true)))
        #expect(config("alfred.workflow.utility.split") == .splitArgument(AlfredSplitUtility(delimiter: ",", output: .variables, trimsArguments: true, variablePrefix: "split")))
        #expect(config("alfred.workflow.utility.joinargs", ["delimiter": ","]) == .joinArguments(AlfredJoinUtility(delimiter: ",")))
        #expect(config("alfred.workflow.utility.joinargs", ["delimiter": ""]) == .joinArguments(AlfredJoinUtility(delimiter: "")), "빈 구분자는 그대로")
        #expect(config("alfred.workflow.utility.joinargs") == .joinArguments(AlfredJoinUtility(delimiter: "\n")), "기본은 새 줄")
    }

    @Test func random() {
        #expect(config("alfred.workflow.utility.random", ["type": 0]) == .random(AlfredRandomUtility(kind: .uuid)))
        #expect(config("alfred.workflow.utility.random", ["type": 1, "minnumber": "{var:split1}", "maxnumber": "200000"])
            == .random(AlfredRandomUtility(kind: .number, minNumber: "{var:split1}", maxNumber: "200000")))
        #expect(config("alfred.workflow.utility.random", ["type": 2, "words": "a\nb"]) == .random(AlfredRandomUtility(kind: .word, words: "a\nb")))
        #expect(config("alfred.workflow.utility.random", ["type": 2, "minnumber": -5, "maxnumber": 5.5])
            == .random(AlfredRandomUtility(kind: .word, minNumber: "-5", maxNumber: "5.5")), "숫자로 적혀 있어도 문자열 템플릿으로")
        #expect(config("alfred.workflow.utility.random") == .random(AlfredRandomUtility(kind: .uuid, minNumber: "1", maxNumber: "10")))
        #expect(config("alfred.workflow.utility.random", ["type": 7]) == .random(AlfredRandomUtility(kind: .uuid)))
    }

    @Test func expressionAndJSON() {
        #expect(config("alfred.workflow.utility.expression", ["expression": "{var:minutes} * 60"]) == .expression(AlfredExpressionUtility(expression: "{var:minutes} * 60")))
        #expect(config("alfred.workflow.utility.expression") == .expression(AlfredExpressionUtility(expression: "{query}")))
        let json = #"{"alfredworkflow": {"arg": "{query}", "config": {"autopaste": "{var:paste}"}}}"#
        #expect(config("alfred.workflow.utility.json", ["json": json]) == .jsonConfiguration(AlfredJSONConfigurationUtility(json: json)))
        #expect(config("alfred.workflow.utility.json") == .jsonConfiguration(AlfredJSONConfigurationUtility(json: "")))
    }

    @Test func fileConditional() {
        #expect(config("alfred.workflow.utility.file", ["outputfileuti": true, "fileutivariablename": "uti"])
            == .fileConditional(AlfredFileConditionalUtility(outputsFileUTI: true, fileUTIVariableName: "uti")))
        let plain = AlfredFileConditionalUtility()
        #expect(config("alfred.workflow.utility.file", ["outputfileuti": false, "fileutivariablename": ""]) == .fileConditional(plain))
        #expect(plain.utiVariableName == "fileuti", "빈 이름이면 도움말의 기본 변수 이름")
        #expect(AlfredFileConditionalUtility(fileUTIVariableName: "kind").utiVariableName == "kind")
        #expect(AlfredFileConditionalUtility.existsOutputUID == "fileexists")
    }

    @Test func dialogConditional() {
        let parsed = config("alfred.workflow.utility.dialog", [
            "title": "지울까요?", "description": "“{query}” 를 휴지통으로", "button1": "지우기", "button2": "", "button3": "닫기",
        ])
        let dialog = AlfredDialogConditionalUtility(title: "지울까요?", text: "“{query}” 를 휴지통으로", buttonLabels: ["지우기", "", "닫기"])
        #expect(parsed == .dialogConditional(dialog))
        // 빈 버튼은 건너뛰지만 출력 이름은 자리 번호를 따른다
        #expect(dialog.buttons == [
            AlfredDialogButton(label: "지우기", outputUID: "_button1"),
            AlfredDialogButton(label: "닫기", outputUID: "_button3"),
        ])
        #expect(config("alfred.workflow.utility.dialog") == .dialogConditional(AlfredDialogConditionalUtility(title: "", text: "", buttonLabels: ["", "", ""])))
        #expect(AlfredDialogConditionalUtility(title: "t", text: "", buttonLabels: []).buttons.isEmpty)
    }

    @Test func hideShowAndDebug() {
        #expect(config("alfred.workflow.utility.hidealfred", ["unstackview": true]) == .hideAlfred(AlfredHideAlfredUtility(unstacksView: true)))
        #expect(config("alfred.workflow.utility.hidealfred") == .hideAlfred(AlfredHideAlfredUtility(unstacksView: false)))
        #expect(config("alfred.workflow.utility.showalfred", ["argument": "{var:alfred_keyword} {query}", "leftcursor": true])
            == .showAlfred(AlfredShowAlfredUtility(text: "{var:alfred_keyword} {query}", placesCursorLeft: true)))
        #expect(config("alfred.workflow.utility.showalfred") == .showAlfred(AlfredShowAlfredUtility(text: "", placesCursorLeft: false)))
        #expect(config("alfred.workflow.utility.debug", ["argument": "Width: {var:size1}", "cleardebuggertext": true, "processoutputs": false])
            == .debug(AlfredDebugUtility(text: "Width: {var:size1}", clearsDebuggerText: true, processesOutputs: false)))
        #expect(config("alfred.workflow.utility.debug") == .debug(AlfredDebugUtility(text: "", clearsDebuggerText: false, processesOutputs: true)))
    }

    // MARK: - 액션

    @Test func terminalAndBrowseInTerminal() {
        #expect(config("alfred.workflow.action.terminalcommand", ["script": "brew install {query}", "escaping": 0])
            == .terminalCommand(AlfredTerminalCommandAction(script: "brew install {query}", escaping: [])))
        #expect(config("alfred.workflow.action.terminalcommand", ["script": "man {query}", "escaping": 5])
            == .terminalCommand(AlfredTerminalCommandAction(script: "man {query}", escaping: [.spaces, .doubleQuotes])))
        #expect(config("alfred.workflow.action.terminalcommand") == .terminalCommand(AlfredTerminalCommandAction(script: "", escaping: [])))
        #expect(config("alfred.workflow.action.browseinterminal", ["path": "~/Library/"]) == .browseInTerminal(AlfredBrowseInTerminalAction(path: "~/Library/")))
        #expect(AlfredBrowseInTerminalAction(path: "~/Library/").pathTemplate == "~/Library/")
        #expect(AlfredBrowseInTerminalAction(path: "").pathTemplate == "{query}", "빈 경로면 입력 경로")
    }

    @Test func defaultWebSearch() {
        let parsed = config("alfred.workflow.action.systemwebsearch", ["searcher": 1635215215, "browser": "org.mozilla.firefox"])
        #expect(parsed == .defaultWebSearch(AlfredDefaultWebSearchAction(searcher: 1635215215, browser: "org.mozilla.firefox")))
        #expect(AlfredDefaultWebSearchAction(searcher: 1635215215).searcherCode == "awgo")
        #expect(AlfredDefaultWebSearchAction(searcher: 1635218553).searcherCode == "awty")
        #expect(AlfredDefaultWebSearchAction(searcher: 0).searcherCode == nil)
        #expect(AlfredDefaultWebSearchAction(searcher: 7).searcherCode == nil, "출력할 수 없는 글자가 섞이면 nil")
        #expect(config("alfred.workflow.action.systemwebsearch") == .defaultWebSearch(AlfredDefaultWebSearchAction(searcher: 0, browser: "")))
    }

    @Test func systemCommand() {
        #expect(config("alfred.workflow.action.systemcommand", ["command": 8, "confirm": true]) == .systemCommand(AlfredSystemCommandAction(command: 8, confirms: true)))
        #expect(config("alfred.workflow.action.systemcommand") == .systemCommand(AlfredSystemCommandAction(command: 0, confirms: false)))
        let expected: [Int: AlfredSystemCommand] = [
            1: .screenSaver, 2: .showTrash, 3: .emptyTrash, 4: .logOut, 5: .sleep, 6: .lock,
            7: .restart, 8: .shutDown, 9: .quitAllApps, 10: .ejectAll, 11: .sleepDisplays,
        ]
        for (raw, kind) in expected {
            #expect(AlfredSystemCommandAction(command: raw).kind == kind)
        }
        #expect(AlfredSystemCommandAction(command: 0).kind == nil)
        #expect(AlfredSystemCommandAction(command: 12).kind == nil)
        #expect(AlfredSystemCommand.allCases.count == 11)
        #expect(AlfredSystemCommand.allCases.allSatisfy { !$0.title.isEmpty })
    }

    // MARK: - 출력

    @Test func writeFile() {
        let parsed = config("alfred.workflow.output.writefile", [
            "filename": "{var:todos_path}/{var:filename}.txt", "filetext": "- {var:task}", "type": 2, "relativepathmode": -1,
            "adduuid": true, "createintermediatefolders": true, "allowemptyfiles": true, "ignoredynamicplaceholders": true,
        ])
        #expect(parsed == .writeFile(AlfredWriteFileOutput(
            fileName: "{var:todos_path}/{var:filename}.txt", text: "- {var:task}", mode: .append, relativePathBase: .cache,
            addsUUID: true, createsIntermediateFolders: true, allowsEmptyFiles: true, ignoresDynamicPlaceholders: true
        )))
        #expect(config("alfred.workflow.output.writefile") == .writeFile(AlfredWriteFileOutput(fileName: "", text: "{query}", mode: .skip, relativePathBase: .data)))
        #expect(AlfredWriteFileMode(rawValue: 0) == .skip)
        #expect(AlfredWriteFileMode(rawValue: 3) == .prepend)
        #expect(AlfredRelativePathBase(rawValue: 1) == .workflow)
        #expect(config("alfred.workflow.output.writefile", ["type": 9, "relativepathmode": 5])
            == .writeFile(AlfredWriteFileOutput(fileName: "", mode: .skip, relativePathBase: .data)), "키가 없거나 모르는 값은 덮어쓰지 않는다(건너뜀)")
    }

    @Test func soundAndSpeech() {
        #expect(config("alfred.workflow.output.playsound", ["soundname": "Basso", "systemsound": true]) == .playSound(AlfredPlaySoundOutput(soundName: "Basso", isSystemSound: true)))
        #expect(config("alfred.workflow.output.playsound", ["soundname": "Honk.aiff", "systemsound": false]) == .playSound(AlfredPlaySoundOutput(soundName: "Honk.aiff", isSystemSound: false)))
        #expect(config("alfred.workflow.output.playsound") == .playSound(AlfredPlaySoundOutput(soundName: "", isSystemSound: true)))
        #expect(config("alfred.workflow.output.speak", ["text": "{var:translation}", "usevoiceover": false]) == .speak(AlfredSpeakOutput(text: "{var:translation}", usesVoiceOverVoice: false)))
        #expect(config("alfred.workflow.output.speak") == .speak(AlfredSpeakOutput(text: "", usesVoiceOverVoice: true)))
        #expect(AlfredSpeakOutput(text: "").textTemplate == "{query}", "빈 글이면 입력을 읽는다")
        #expect(AlfredSpeakOutput(text: "안녕").textTemplate == "안녕")
    }

    @Test func dispatchKeyCombo() {
        #expect(config("alfred.workflow.output.dispatchkeycombo", ["keychar": "v", "keycode": -1, "keymod": 1048576, "count": 1, "overridewithargument": false])
            == .dispatchKeyCombo(AlfredDispatchKeyComboOutput(keyChar: "v", keyCode: -1, modifiers: .command, count: 1)))
        #expect(config("alfred.workflow.output.dispatchkeycombo", ["keychar": "Space", "keycode": 49, "keymod": 1179648, "count": 3, "overridewithargument": true])
            == .dispatchKeyCombo(AlfredDispatchKeyComboOutput(keyChar: "Space", keyCode: 49, modifiers: [.command, .shift], count: 3, overridesWithArgument: true)))
        #expect(config("alfred.workflow.output.dispatchkeycombo") == .dispatchKeyCombo(AlfredDispatchKeyComboOutput(keyChar: "", keyCode: -1, modifiers: [], count: 1)))
        #expect(AlfredDispatchKeyComboOutput(keyChar: "v", count: 0).repeatCount == 1, "0 이하는 한 번")
        #expect(AlfredDispatchKeyComboOutput(keyChar: "v", count: 500).repeatCount == AlfredDispatchKeyComboOutput.maxRepeatCount)
        #expect(AlfredDispatchKeyComboOutput(keyChar: "", keyCode: 49).usesKeyCode)
        #expect(!AlfredDispatchKeyComboOutput(keyChar: "v", keyCode: -1).usesKeyCode)
    }

    @Test func callExternalTriggerAndExternalTrigger() {
        let call = AlfredCallExternalTriggerOutput(workflowBundleID: "self", triggerID: "search_items", passesInputAsArgument: true, passesVariables: true)
        #expect(config("alfred.workflow.output.callexternaltrigger", [
            "externaltriggerid": "search_items", "workflowbundleid": "self", "passinputasargument": true, "passvariables": true,
        ]) == .callExternalTrigger(call))
        #expect(call.targetsSelf)
        #expect(call.targetBundleID(currentBundleID: "com.example.me") == "com.example.me")
        let other = AlfredCallExternalTriggerOutput(workflowBundleID: "com.example.other", triggerID: "t")
        #expect(!other.targetsSelf)
        #expect(other.targetBundleID(currentBundleID: "com.example.me") == "com.example.other")
        #expect(AlfredCallExternalTriggerOutput(workflowBundleID: " ", triggerID: "t").targetBundleID(currentBundleID: "me") == "me", "빈 번들 ID 는 self")
        #expect(config("alfred.workflow.output.callexternaltrigger") == .callExternalTrigger(AlfredCallExternalTriggerOutput(workflowBundleID: "self", triggerID: "")))

        #expect(config("alfred.workflow.trigger.external", ["triggerid": "eat", "availableviaurlhandler": true])
            == .externalTrigger(AlfredExternalTrigger(triggerID: "eat", isAvailableViaURLHandler: true)))
        #expect(config("alfred.workflow.trigger.external") == .externalTrigger(AlfredExternalTrigger(triggerID: "", isAvailableViaURLHandler: false)))
    }

    @Test func workflowFindsExternalTriggerByID() {
        let workflow = AlfredWorkflowParser.parse(dictionary: [
            "objects": [
                ["uid": "A", "type": "alfred.workflow.trigger.external", "config": ["triggerid": "eat"]],
                ["uid": "B", "type": "alfred.workflow.trigger.external", "config": ["triggerid": "drink", "availableviaurlhandler": true]],
                ["uid": "C", "type": "alfred.workflow.trigger.external", "config": ["triggerid": "eat"]],
                ["uid": "D", "type": "alfred.workflow.input.keyword", "config": ["keyword": "eat"]],
            ],
        ])
        #expect(workflow.externalTriggers.map(\.uid) == ["A", "B", "C"])
        #expect(workflow.externalTrigger(id: "eat")?.uid == "A", "같은 ID 가 여럿이면 처음 것")
        #expect(workflow.externalTrigger(id: "drink")?.uid == "B")
        #expect(workflow.externalTrigger(id: "Eat") == nil, "ID 는 대소문자를 가린다")
        #expect(workflow.externalTrigger(id: "") == nil)
    }

    // MARK: - 공통

    @Test func newTypesAreSupportedAndNamed() {
        let types: [(String, String)] = [
            ("alfred.workflow.utility.transform", "Transform"),
            ("alfred.workflow.utility.replace", "Replace"),
            ("alfred.workflow.utility.split", "Split Arg"),
            ("alfred.workflow.utility.joinargs", "Join Args"),
            ("alfred.workflow.utility.random", "Random"),
            ("alfred.workflow.utility.expression", "Expression"),
            ("alfred.workflow.utility.json", "JSON Configuration"),
            ("alfred.workflow.utility.file", "File Conditional"),
            ("alfred.workflow.utility.dialog", "Dialog Conditional"),
            ("alfred.workflow.utility.hidealfred", "Hide Alfred"),
            ("alfred.workflow.utility.showalfred", "Show Alfred"),
            ("alfred.workflow.utility.debug", "Debug"),
            ("alfred.workflow.action.terminalcommand", "Terminal Command"),
            ("alfred.workflow.action.browseinterminal", "Browse in Terminal"),
            ("alfred.workflow.action.systemwebsearch", "Default Web Search"),
            ("alfred.workflow.action.systemcommand", "System Command"),
            ("alfred.workflow.output.writefile", "Write File"),
            ("alfred.workflow.output.playsound", "Play Sound"),
            ("alfred.workflow.output.speak", "Speak"),
            ("alfred.workflow.output.dispatchkeycombo", "Dispatch Key Combo"),
            ("alfred.workflow.output.callexternaltrigger", "Call External Trigger"),
            ("alfred.workflow.trigger.external", "External Trigger"),
        ]
        for (type, name) in types {
            let parsed = config(type, [:])
            #expect(!parsed.isUnsupported, "\(type)")
            #expect(!parsed.isInput, "\(type)")
            #expect(parsed.displayName == name, "\(type)")
        }
        // 비슷하지만 다른 타입 문자열은 여전히 미지원
        #expect(config("alfred.workflow.utility.join").isUnsupported)
        #expect(config("alfred.workflow.output.speech").isUnsupported)
    }
}
