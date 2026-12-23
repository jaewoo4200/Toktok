import Foundation

// AlfredExtendedObjects.swift 의 객체들을 info.plist `config` 에서 읽는다. `AlfredWorkflowParser.parseConfig` 가 모르는 타입을 여기에 넘긴다.
extension AlfredWorkflowParser {
    /// 확장 객체 타입이면 그 설정, 아니면 nil
    static func parseExtendedConfig(type: String, _ c: Reader) -> AlfredObjectConfig? {
        if let utility = parseExtendedUtility(type: type, c) { return utility }
        switch type {
        case "alfred.workflow.action.terminalcommand":
            return .terminalCommand(AlfredTerminalCommandAction(script: c.string("script"), escaping: AlfredEscaping(rawValue: c.int("escaping"))))
        case "alfred.workflow.action.browseinterminal":
            return .browseInTerminal(AlfredBrowseInTerminalAction(path: c.string("path")))
        case "alfred.workflow.action.systemwebsearch":
            return .defaultWebSearch(AlfredDefaultWebSearchAction(searcher: c.int("searcher"), browser: c.string("browser")))
        case "alfred.workflow.action.systemcommand":
            return .systemCommand(AlfredSystemCommandAction(command: c.int("command"), confirms: c.bool("confirm")))
        case "alfred.workflow.output.writefile":
            return .writeFile(AlfredWriteFileOutput(
                fileName: c.string("filename"),
                text: c.string("filetext", default: "{query}"),
                // 키가 없거나 모르는 값이면 덮어쓰지 않는다 (원본 보호, F-31) `[가정]`
                mode: AlfredWriteFileMode(rawValue: c.int("type", default: AlfredWriteFileMode.skip.rawValue)) ?? .skip,
                relativePathBase: AlfredRelativePathBase(rawValue: c.int("relativepathmode")) ?? .data,
                addsUUID: c.bool("adduuid"),
                createsIntermediateFolders: c.bool("createintermediatefolders"),
                allowsEmptyFiles: c.bool("allowemptyfiles"),
                ignoresDynamicPlaceholders: c.bool("ignoredynamicplaceholders")
            ))
        case "alfred.workflow.output.playsound":
            return .playSound(AlfredPlaySoundOutput(soundName: c.string("soundname"), isSystemSound: c.bool("systemsound", default: true)))
        case "alfred.workflow.output.speak":
            return .speak(AlfredSpeakOutput(text: c.string("text"), usesVoiceOverVoice: c.bool("usevoiceover", default: true)))
        case "alfred.workflow.output.dispatchkeycombo":
            return .dispatchKeyCombo(AlfredDispatchKeyComboOutput(
                keyChar: c.string("keychar"),
                keyCode: c.int("keycode", default: -1),
                modifiers: AlfredModifiers(rawValue: c.int("keymod")),
                count: c.int("count", default: 1),
                overridesWithArgument: c.bool("overridewithargument")
            ))
        case "alfred.workflow.output.callexternaltrigger":
            return .callExternalTrigger(AlfredCallExternalTriggerOutput(
                workflowBundleID: c.string("workflowbundleid", default: AlfredCallExternalTriggerOutput.selfBundleID),
                triggerID: c.string("externaltriggerid"),
                passesInputAsArgument: c.bool("passinputasargument"),
                passesVariables: c.bool("passvariables")
            ))
        case "alfred.workflow.trigger.external":
            return .externalTrigger(AlfredExternalTrigger(triggerID: c.string("triggerid"), isAvailableViaURLHandler: c.bool("availableviaurlhandler")))
        default:
            return nil
        }
    }

    private static func parseExtendedUtility(type: String, _ c: Reader) -> AlfredObjectConfig? {
        switch type {
        case "alfred.workflow.utility.transform":
            return .transform(AlfredTransformUtility(type: c.int("type")))
        case "alfred.workflow.utility.replace":
            return .replace(AlfredReplaceUtility(
                mode: AlfredReplaceMode(rawValue: c.int("matchmode")) ?? .string,
                matchString: c.string("matchstring"),
                replaceString: c.string("replacestring"),
                regexCaseInsensitive: c.bool("regexcaseinsensitive"),
                regexMultiline: c.bool("regexmultiline")
            ))
        case "alfred.workflow.utility.split":
            return .splitArgument(AlfredSplitUtility(
                delimiter: c.string("delimiter", default: ","),
                output: AlfredSplitOutput(rawValue: c.int("outputas")) ?? .variables,
                trimsArguments: c.bool("trimarguments", default: true),
                discardsEmptyArguments: c.bool("discardemptyarguments"),
                variablePrefix: c.string("variableprefix", default: "split")
            ))
        case "alfred.workflow.utility.joinargs":
            return .joinArguments(AlfredJoinUtility(delimiter: c.string("delimiter", default: "\n")))
        case "alfred.workflow.utility.random":
            return .random(AlfredRandomUtility(
                kind: AlfredRandomKind(rawValue: c.int("type")) ?? .uuid,
                minNumber: c.string("minnumber", default: "1"),
                maxNumber: c.string("maxnumber", default: "10"),
                words: c.string("words")
            ))
        case "alfred.workflow.utility.expression":
            return .expression(AlfredExpressionUtility(expression: c.string("expression", default: "{query}")))
        case "alfred.workflow.utility.json":
            return .jsonConfiguration(AlfredJSONConfigurationUtility(json: c.string("json")))
        case "alfred.workflow.utility.file":
            return .fileConditional(AlfredFileConditionalUtility(outputsFileUTI: c.bool("outputfileuti"), fileUTIVariableName: c.string("fileutivariablename")))
        case "alfred.workflow.utility.dialog":
            let labels = (1...AlfredDialogConditionalUtility.maxButtons).map { c.string("button\($0)") }
            return .dialogConditional(AlfredDialogConditionalUtility(title: c.string("title"), text: c.string("description"), buttonLabels: labels))
        case "alfred.workflow.utility.hidealfred":
            return .hideAlfred(AlfredHideAlfredUtility(unstacksView: c.bool("unstackview")))
        case "alfred.workflow.utility.showalfred":
            return .showAlfred(AlfredShowAlfredUtility(text: c.string("argument"), placesCursorLeft: c.bool("leftcursor")))
        case "alfred.workflow.utility.debug":
            return .debug(AlfredDebugUtility(
                text: c.string("argument"),
                clearsDebuggerText: c.bool("cleardebuggertext"),
                processesOutputs: c.bool("processoutputs", default: true)
            ))
        default:
            return nil
        }
    }
}
