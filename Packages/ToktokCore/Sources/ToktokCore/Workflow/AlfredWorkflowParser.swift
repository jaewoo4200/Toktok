import Foundation

public enum AlfredWorkflowParseError: Error, Equatable, LocalizedError {
    case notADictionary
    case invalidPropertyList(String)

    public var errorDescription: String? {
        switch self {
        case .notADictionary: return "info.plist 의 최상위가 사전이 아닙니다"
        case .invalidPropertyList(let reason): return "info.plist 를 읽을 수 없습니다: \(reason)"
        }
    }
}

/// info.plist (XML 또는 바이너리 plist) → `AlfredWorkflow`. 순수 함수. 모르는 객체 타입은 `.unsupported` 로 남긴다.
public enum AlfredWorkflowParser {
    public static func parse(data: Data) throws -> AlfredWorkflow {
        let plist: Any
        do {
            plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw AlfredWorkflowParseError.invalidPropertyList(error.localizedDescription)
        }
        guard let dictionary = plist as? [String: Any] else { throw AlfredWorkflowParseError.notADictionary }
        return parse(dictionary: dictionary)
    }

    public static func parse(dictionary root: [String: Any]) -> AlfredWorkflow {
        let r = Reader(root)
        var workflow = AlfredWorkflow(
            bundleID: r.string("bundleid"),
            name: r.string("name"),
            description: r.string("description"),
            version: r.string("version"),
            createdBy: r.string("createdby"),
            readme: r.string("readme"),
            category: r.string("category"),
            webAddress: r.string("webaddress"),
            isDisabled: r.bool("disabled")
        )
        workflow.objects = r.array("objects").compactMap { $0 as? [String: Any] }.map(parseObject)
        workflow.connections = parseConnections(r.dictionary("connections"))
        workflow.variables = r.stringDictionary("variables")
        workflow.variablesDontExport = r.stringArray("variablesdontexport")
        workflow.userConfiguration = r.array("userconfigurationconfig").compactMap { $0 as? [String: Any] }.compactMap(parseUserConfiguration)
        return workflow
    }

    // MARK: - 객체

    static func parseObject(_ dictionary: [String: Any]) -> AlfredObject {
        let r = Reader(dictionary)
        let type = r.string("type")
        let raw = r.dictionary("config")
        return AlfredObject(
            uid: r.string("uid"),
            type: type,
            version: r.int("version"),
            config: parseConfig(type: type, raw: raw),
            rawConfig: AlfredConfigValue.dictionary(foundation: raw)
        )
    }

    /// 객체 타입과 `config` 사전 → 설정. 엔진이 실행별 덮어쓰기를 합친 사전을 다시 읽을 때도 쓴다 (`AlfredObject.applyingConfigOverrides`).
    public static func parseConfig(type: String, raw: [String: Any]) -> AlfredObjectConfig {
        parseConfig(type: type, Reader(raw))
    }

    static func parseConfig(type: String, _ c: Reader) -> AlfredObjectConfig {
        switch type {
        case "alfred.workflow.input.keyword":
            return .keyword(AlfredKeywordInput(
                keyword: c.string("keyword"),
                withSpace: c.bool("withspace", default: true),
                argument: AlfredArgumentMode(rawValue: c.int("argumenttype")) ?? .required,
                title: c.string("text"),
                subtitle: c.string("subtext")
            ))
        case "alfred.workflow.input.scriptfilter":
            return .scriptFilter(AlfredScriptFilterInput(
                keyword: c.string("keyword"),
                withSpace: c.bool("withspace", default: true),
                argument: AlfredArgumentMode(rawValue: c.int("argumenttype")) ?? .required,
                title: c.string("title"),
                subtitle: c.string("subtext"),
                runningSubtitle: c.string("runningsubtext"),
                script: parseScript(c),
                alfredFiltersResults: c.bool("alfredfiltersresults"),
                matchMode: AlfredResultsMatchMode(rawValue: c.int("alfredfiltersresultsmatchmode")) ?? .exactFromStartOrWhitespace,
                queueMode: c.int("queuemode", default: 1),
                queueDelayMode: c.int("queuedelaymode"),
                queueDelayCustom: c.int("queuedelaycustom", default: 1),
                queueDelayImmediatelyInitially: c.bool("queuedelayimmediatelyinitially"),
                argumentTrimMode: c.int("argumenttrimmode"),
                treatsEmptyQueryAsNil: c.bool("argumenttreatemptyqueryasnil")
            ))
        case "alfred.workflow.input.filefilter":
            let fields = c.array("fields").compactMap { $0 as? [String: Any] }.map { raw -> AlfredFileFilterField in
                let f = Reader(raw)
                return AlfredFileFilterField(
                    field: f.string("field"),
                    value: f.string("value", default: "{query}"),
                    splitsWords: f.bool("split", default: true),
                    matchesWords: f.bool("words", default: true),
                    isNegated: f.bool("not")
                )
            }
            return .fileFilter(AlfredFileFilterInput(
                keyword: c.string("keyword"),
                withSpace: c.bool("withspace", default: true),
                argument: AlfredArgumentMode(rawValue: c.int("argumenttype")) ?? .required,
                title: c.string("title"),
                subtitle: c.string("subtext"),
                fields: fields,
                scopes: c.stringArray("scopes"),
                types: c.stringArray("types"),
                includesSystemFiles: c.bool("includesystem"),
                anchorsFields: c.bool("anchorfields", default: true),
                limit: AlfredFileFilterInput.resultLimit(plistValue: c.int("limit")),
                dateRange: c.int("daterange"),
                sortMode: c.int("sortmode")
            ))
        case "alfred.workflow.input.listfilter":
            return .listFilter(AlfredListFilterInput(
                keyword: c.string("keyword"),
                withSpace: c.bool("withspace", default: true),
                argument: AlfredArgumentMode(rawValue: c.int("argumenttype")) ?? .required,
                title: c.string("title"),
                subtitle: c.string("subtext"),
                runningSubtitle: c.string("runningsubtext"),
                fixedOrder: c.bool("fixedorder"),
                items: parseListItems(c.raw["items"])
            ))
        case "alfred.workflow.trigger.hotkey":
            return .hotkey(AlfredHotkeyTrigger(
                keyCode: c.int("hotkey"),
                modifiers: AlfredModifiers(rawValue: c.int("hotmod")),
                keyString: c.string("hotstring"),
                argument: c.int("argument"),
                argumentText: c.string("argumenttext"),
                action: c.int("action"),
                relatedApps: c.stringArray("relatedApps"),
                relatedAppsMode: c.int("relatedAppsMode"),
                placesCursorLeft: c.bool("leftcursor"),
                setsFocusedAppVariable: c.bool("focusedappvariable"),
                focusedAppVariableName: c.string("focusedappvariablename")
            ))
        case "alfred.workflow.action.openurl":
            return .openURL(AlfredOpenURLAction(
                url: c.string("url"),
                browser: c.string("browser"),
                spaces: c.string("spaces"),
                skipsQueryEncoding: c.bool("skipqueryencode"),
                skipsVariableEncoding: c.bool("skipvarencode"),
                utf8: c.bool("utf8", default: true)
            ))
        case "alfred.workflow.action.script", "alfred.workflow.output.script":
            return .script(parseScript(c))
        case "alfred.workflow.action.applescript":
            return .appleScript(AlfredAppleScriptAction(source: c.string("applescript"), cachesScript: c.bool("cachescript", default: true)))
        case "alfred.workflow.action.openfile":
            return .openFile(AlfredOpenFileAction(openWith: c.string("openwith"), sourceFile: c.string("sourcefile")))
        case "alfred.workflow.action.launchfiles":
            return .launchFiles(AlfredLaunchFilesAction(paths: c.stringArray("paths"), toggles: c.bool("toggle")))
        case "alfred.workflow.action.revealfile":
            return .revealFile
        case "alfred.workflow.action.browseinalfred":
            return .browseInAlfred
        case "alfred.workflow.output.notification":
            return .notification(AlfredNotificationOutput(
                title: c.string("title"),
                text: c.string("text", default: "{query}"),
                onlyShowIfQueryPopulated: c.bool("onlyshowifquerypopulated", default: true),
                sticky: c.bool("sticky"),
                lastPathComponent: c.bool("lastpathcomponent"),
                removesExtension: c.bool("removeextension")
            ))
        case "alfred.workflow.output.clipboard":
            return .clipboard(AlfredClipboardOutput(
                text: c.string("clipboardtext", default: "{query}"),
                autoPastes: c.bool("autopaste"),
                isTransient: c.bool("transient"),
                ignoresDynamicPlaceholders: c.bool("ignoredynamicplaceholders")
            ))
        case "alfred.workflow.output.largetype":
            return .largeType(AlfredLargeTypeOutput(text: c.string("largetypetext", default: c.string("text", default: "{query}"))))
        case "alfred.workflow.utility.argument":
            return .argument(AlfredArgumentUtility(
                argument: c.string("argument", default: "{query}"),
                variables: c.stringDictionary("variables"),
                passesThroughArgument: c.bool("passthroughargument")
            ))
        case "alfred.workflow.utility.conditional":
            let conditions = c.array("conditions").compactMap { $0 as? [String: Any] }.map { raw -> AlfredCondition in
                let f = Reader(raw)
                return AlfredCondition(
                    uid: f.string("uid"),
                    inputString: f.string("inputstring", default: "{query}"),
                    matchString: f.string("matchstring"),
                    matchMode: AlfredMatchMode(rawValue: f.int("matchmode")) ?? .isEqual,
                    isCaseSensitive: f.bool("matchcasesensitive"),
                    outputLabel: f.string("outputlabel")
                )
            }
            return .conditional(AlfredConditionalUtility(conditions: conditions, elseLabel: c.string("elselabel", default: "else"), hidesElse: c.bool("hideelse")))
        case "alfred.workflow.utility.filter":
            return .filter(AlfredFilterUtility(
                inputString: c.string("inputstring", default: "{query}"),
                matchString: c.string("matchstring"),
                matchMode: AlfredMatchMode(rawValue: c.int("matchmode")) ?? .isEqual,
                isCaseSensitive: c.bool("matchcasesensitive")
            ))
        case "alfred.workflow.utility.delay":
            return .delay(AlfredDelayUtility(seconds: c.double("seconds", default: c.double("delay", default: 1))))
        case "alfred.workflow.utility.junction":
            return .junction
        default:
            // Transform·Replace·Write File·External Trigger 같은 확장 객체 (AlfredExtendedObjectsParser.swift)
            return parseExtendedConfig(type: type, c) ?? .unsupported(type)
        }
    }

    static func parseScript(_ c: Reader) -> AlfredScript {
        AlfredScript(
            type: AlfredScriptType(rawValue: c.int("type")) ?? .bash,
            argumentMode: AlfredScriptArgumentMode(rawValue: c.int("scriptargtype")) ?? .query,
            escaping: AlfredEscaping(rawValue: c.int("escaping", default: AlfredEscaping.alfredDefault.rawValue)),
            text: c.string("script"),
            file: c.string("scriptfile"),
            runsConcurrently: c.bool("concurrently")
        )
    }

    /// 목록 필터의 `items`: JSON 문자열(Alfred 5) 또는 배열. 원소는 {title, subtitle, arg, match, imagefile, uid, variables}.
    static func parseListItems(_ raw: Any?) -> [AlfredListItem] {
        var array: [[String: Any]] = []
        if let string = raw as? String, let data = string.data(using: .utf8) {
            array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        } else if let direct = raw as? [[String: Any]] {
            array = direct
        }
        return array.map { item in
            let r = Reader(item)
            return AlfredListItem(
                title: r.string("title"),
                subtitle: r.string("subtitle"),
                arg: r.string("arg"),
                match: r.string("match"),
                imageFile: r.string("imagefile"),
                uid: r.string("uid"),
                variables: r.stringDictionary("variables")
            )
        }
    }

    // MARK: - 연결

    static func parseConnections(_ raw: [String: Any]) -> [String: [AlfredConnection]] {
        var result: [String: [AlfredConnection]] = [:]
        for (source, value) in raw {
            let list = (value as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map { item -> AlfredConnection in
                let r = Reader(item)
                let sourceOutput = r.string("sourceoutputuid")
                return AlfredConnection(
                    destinationUID: r.string("destinationuid"),
                    modifiers: AlfredModifiers(rawValue: r.int("modifiers")),
                    modifierSubtext: r.string("modifiersubtext"),
                    keepsWindowOpen: r.bool("vitoclose"),
                    sourceOutputUID: sourceOutput.isEmpty ? nil : sourceOutput
                )
            }
            result[source] = list
        }
        return result
    }

    // MARK: - 사용자 설정

    static func parseUserConfiguration(_ raw: [String: Any]) -> AlfredUserConfigurationItem? {
        let r = Reader(raw)
        let variable = r.string("variable")
        guard !variable.isEmpty else { return nil }
        let kind = AlfredUserConfigurationItem.Kind(rawValue: r.string("type")) ?? .unknown
        let config = Reader(r.dictionary("config"))
        var item = AlfredUserConfigurationItem(
            variable: variable,
            label: r.string("label"),
            description: r.string("description"),
            kind: kind,
            isRequired: config.bool("required")
        )
        switch kind {
        case .checkbox:
            item.defaultValue = config.bool("default") ? "1" : "0"
        case .slider:
            item.defaultValue = config.raw["default"].map { "\($0)" } ?? ""
            item.minValue = config.optionalDouble("minvalue")
            item.maxValue = config.optionalDouble("maxvalue")
        case .popupButton:
            item.defaultValue = config.string("default")
            item.options = config.array("pairs").compactMap { pair -> (label: String, value: String)? in
                guard let parts = pair as? [Any], parts.count >= 2 else { return nil }
                return (label: "\(parts[0])", value: "\(parts[1])")
            }
        default:
            item.defaultValue = config.string("default")
        }
        return item
    }

    // MARK: - plist 읽기 도우미

    /// `[String: Any]` 에서 타입을 느슨하게 읽는다 (plist 의 integer/real/bool/string 혼용 대비).
    struct Reader {
        let raw: [String: Any]

        init(_ raw: [String: Any]) { self.raw = raw }

        func string(_ key: String, default fallback: String = "") -> String {
            switch raw[key] {
            case let s as String: return s
            case let n as NSNumber: return n.stringValue
            default: return fallback
            }
        }

        func int(_ key: String, default fallback: Int = 0) -> Int {
            switch raw[key] {
            case let n as NSNumber: return n.intValue
            case let s as String: return Int(s) ?? fallback
            default: return fallback
            }
        }

        func double(_ key: String, default fallback: Double = 0) -> Double {
            optionalDouble(key) ?? fallback
        }

        func optionalDouble(_ key: String) -> Double? {
            switch raw[key] {
            case let n as NSNumber: return n.doubleValue
            case let s as String: return Double(s)
            default: return nil
            }
        }

        func bool(_ key: String, default fallback: Bool = false) -> Bool {
            switch raw[key] {
            case let b as Bool: return b
            case let n as NSNumber: return n.boolValue
            case let s as String: return ["1", "true", "yes"].contains(s.lowercased())
            default: return fallback
            }
        }

        func array(_ key: String) -> [Any] {
            raw[key] as? [Any] ?? []
        }

        func stringArray(_ key: String) -> [String] {
            array(key).compactMap { $0 as? String }
        }

        func dictionary(_ key: String) -> [String: Any] {
            raw[key] as? [String: Any] ?? [:]
        }

        func stringDictionary(_ key: String) -> [String: String] {
            var result: [String: String] = [:]
            for (k, v) in dictionary(key) {
                switch v {
                case let s as String: result[k] = s
                case let n as NSNumber: result[k] = n.stringValue
                default: break
                }
            }
            return result
        }
    }
}
