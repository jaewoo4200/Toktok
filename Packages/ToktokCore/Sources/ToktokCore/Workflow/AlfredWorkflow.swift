import Foundation

// Alfred 5 워크플로(info.plist)의 값 모델. 형식은 공개 도움말(alfredapp.com/help/workflows)과 워크플로 파일을 참고했다.
// 숫자 열거값(스크립트 언어, 이스케이프 비트, 인자 모드)은 MIT 라이선스 프로젝트 alpaca(github.com/jclem/alpaca)의 상수표를 참고했다.

/// Alfred 워크플로 하나 (info.plist 전체). 값 타입, 읽기 전용.
public struct AlfredWorkflow: Sendable, Equatable {
    public var bundleID: String
    public var name: String
    public var description: String
    public var version: String
    public var createdBy: String
    public var readme: String
    public var category: String
    public var webAddress: String
    public var isDisabled: Bool
    /// plist 순서 그대로
    public var objects: [AlfredObject]
    /// 출발 uid → 연결들 (plist 배열 순서 유지)
    public var connections: [String: [AlfredConnection]]
    /// 워크플로 환경 변수 (`variables`)
    public var variables: [String: String]
    /// 내보내지 않는 변수 이름 (`variablesdontexport`)
    public var variablesDontExport: [String]
    /// 사용자 설정 항목 (`userconfigurationconfig`)
    public var userConfiguration: [AlfredUserConfigurationItem]

    public init(
        bundleID: String = "",
        name: String = "",
        description: String = "",
        version: String = "",
        createdBy: String = "",
        readme: String = "",
        category: String = "",
        webAddress: String = "",
        isDisabled: Bool = false,
        objects: [AlfredObject] = [],
        connections: [String: [AlfredConnection]] = [:],
        variables: [String: String] = [:],
        variablesDontExport: [String] = [],
        userConfiguration: [AlfredUserConfigurationItem] = []
    ) {
        self.bundleID = bundleID
        self.name = name
        self.description = description
        self.version = version
        self.createdBy = createdBy
        self.readme = readme
        self.category = category
        self.webAddress = webAddress
        self.isDisabled = isDisabled
        self.objects = objects
        self.connections = connections
        self.variables = variables
        self.variablesDontExport = variablesDontExport
        self.userConfiguration = userConfiguration
    }

    public func object(uid: String) -> AlfredObject? {
        objects.first { $0.uid == uid }
    }

    /// `uid` 에서 나가는 연결 중 수정키가 `modifiers` 와 정확히 같은 것들 (plist 순서).
    /// `sourceOutputUID` 가 있는 연결(조건 분기)은 `sourceOutput` 과 같을 때만 포함한다. nil 을 주면 sourceOutputUID 가 없는 것만.
    public func connections(from uid: String, modifiers: AlfredModifiers = [], sourceOutput: String? = nil) -> [AlfredConnection] {
        (connections[uid] ?? []).filter { $0.modifiers == modifiers && $0.sourceOutputUID == sourceOutput }
    }

    /// `uid` 에서 나가는 연결에 쓰인 수정키 조합들 (중복 제거, 등장 순)
    public func availableModifiers(from uid: String) -> [AlfredModifiers] {
        var seen: [AlfredModifiers] = []
        for connection in connections[uid] ?? [] where !seen.contains(connection.modifiers) {
            seen.append(connection.modifiers)
        }
        return seen
    }

    /// 키워드로 부르는 입력 객체들 (keyword / scriptfilter / filefilter / listfilter). 키워드가 빈 객체는 뺀다.
    /// `a||b` 처럼 여러 키워드를 쓴 객체는 키워드마다 하나씩 (`AlfredKeywordList.split`).
    public var keywordBindings: [AlfredKeywordBinding] {
        objects.flatMap { object -> [AlfredKeywordBinding] in
            guard let raw = object.config.keyword else { return [] }
            return AlfredKeywordList.split(raw).map { AlfredKeywordBinding(keyword: $0, objectUID: object.uid) }
        }
    }

    /// 핫키 트리거들 (켜진 워크플로의 것은 WorkflowHotkeyController 가 전역 핫키로 등록한다)
    public var hotkeyTriggers: [AlfredObject] {
        objects.filter { if case .hotkey = $0.config { return true } else { return false } }
    }

    /// 지원하지 않는 객체 타입 문자열 (중복 제거, 등장 순)
    public var unsupportedObjectTypes: [String] {
        var seen: [String] = []
        for object in objects {
            if case .unsupported(let type) = object.config, !Self.appHandledTypes.contains(type), !seen.contains(type) { seen.append(type) }
        }
        return seen
    }

    /// 파서는 모르는 타입으로 남기지만 앱이 따로 실행하는 객체 (설정 창의 '미지원' 에 세지 않는다).
    /// Contact Action 트리거는 연락처 카드의 '워크플로' 액션이 그 트리거의 연결을 따라 돌린다 (`[가정]` 타입 이름).
    public static let appHandledTypes: Set<String> = ["alfred.workflow.trigger.contact"]

    /// 실행에 쓰는 최종 변수: 워크플로 변수 ← 사용자 설정 기본값 ← 사용자 설정 덮어쓰기(`overrides`)
    public func resolvedVariables(overrides: [String: String] = [:]) -> [String: String] {
        var result = variables
        for item in userConfiguration {
            result[item.variable] = item.defaultValue
        }
        for (key, value) in overrides {
            result[key] = value
        }
        return result
    }
}

/// 키워드 하나와 그 키워드로 부르는 객체
public struct AlfredKeywordBinding: Sendable, Equatable, Hashable {
    public var keyword: String
    public var objectUID: String

    public init(keyword: String, objectUID: String) {
        self.keyword = keyword
        self.objectUID = objectUID
    }
}

/// 연결 하나 (`connections[sourceuid]` 의 원소)
public struct AlfredConnection: Sendable, Equatable, Hashable {
    public var destinationUID: String
    /// 이 연결을 타는 수정키 조합 (0 이면 ↩)
    public var modifiers: AlfredModifiers
    /// 수정키를 누르고 있을 때 바꿔 보여줄 부제
    public var modifierSubtext: String
    /// Alfred 창을 닫지 않고 실행 ("Don't close Alfred window")
    public var keepsWindowOpen: Bool
    /// 조건 분기 객체의 어느 출력에서 나온 연결인지 (`sourceoutputuid`). 보통 객체는 nil.
    public var sourceOutputUID: String?

    public init(destinationUID: String, modifiers: AlfredModifiers = [], modifierSubtext: String = "", keepsWindowOpen: Bool = false, sourceOutputUID: String? = nil) {
        self.destinationUID = destinationUID
        self.modifiers = modifiers
        self.modifierSubtext = modifierSubtext
        self.keepsWindowOpen = keepsWindowOpen
        self.sourceOutputUID = sourceOutputUID
    }
}

/// 연결과 핫키의 수정키 비트 (NSEvent.ModifierFlags 와 같은 값)
public struct AlfredModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = AlfredModifiers(rawValue: 1 << 17)
    public static let control = AlfredModifiers(rawValue: 1 << 18)
    public static let option = AlfredModifiers(rawValue: 1 << 19)
    public static let command = AlfredModifiers(rawValue: 1 << 20)
    public static let function = AlfredModifiers(rawValue: 1 << 23)

    /// 스크립트 필터 `mods` 의 키 이름 ("cmd", "alt", "ctrl", "shift", "fn", 조합은 "cmd+alt" 처럼 `+` 로 잇는다)
    public var modsKey: String {
        var parts: [String] = []
        if contains(.command) { parts.append("cmd") }
        if contains(.option) { parts.append("alt") }
        if contains(.control) { parts.append("ctrl") }
        if contains(.shift) { parts.append("shift") }
        if contains(.function) { parts.append("fn") }
        return parts.joined(separator: "+")
    }

    /// "cmd+alt" 같은 mods 키를 되읽는다. 모르는 이름이 섞여 있으면 nil.
    public init?(modsKey: String) {
        var result = AlfredModifiers()
        for part in modsKey.split(separator: "+") {
            switch part.trimmingCharacters(in: .whitespaces).lowercased() {
            case "cmd", "command": result.insert(.command)
            case "alt", "option", "opt": result.insert(.option)
            case "ctrl", "control": result.insert(.control)
            case "shift": result.insert(.shift)
            case "fn", "function": result.insert(.function)
            default: return nil
            }
        }
        self = result
    }

    /// 표시용 기호 (⌘⌥⌃⇧, fn)
    public var symbols: String {
        var s = ""
        if contains(.control) { s += "⌃" }
        if contains(.option) { s += "⌥" }
        if contains(.shift) { s += "⇧" }
        if contains(.command) { s += "⌘" }
        if contains(.function) { s += "fn" }
        return s
    }
}

/// 워크플로 안의 객체 하나
public struct AlfredObject: Sendable, Equatable {
    public var uid: String
    /// plist 의 `type` 원문 (예: "alfred.workflow.input.scriptfilter")
    public var type: String
    public var version: Int
    public var config: AlfredObjectConfig
    /// plist `config` 사전 원문 (읽을 수 있는 값만). 실행 중 JSON Configuration·Run Script 출력의 `config` 로
    /// 일부 키를 덮어쓴 뒤 다시 읽을 때 쓴다 (`applyingConfigOverrides`, workflows-18).
    public var rawConfig: [String: AlfredConfigValue]

    public init(uid: String, type: String, version: Int = 0, config: AlfredObjectConfig, rawConfig: [String: AlfredConfigValue] = [:]) {
        self.uid = uid
        self.type = type
        self.version = version
        self.config = config
        self.rawConfig = rawConfig
    }

    /// `overrides` 의 키를 `rawConfig` 에 덮어쓰고(맨 위 키 단위) 다시 읽은 새 객체. 원래 객체는 그대로다.
    /// 도움말: "Only the fields you include are overridden". `[가정]` 중첩 사전도 통째로 바꾼다 (키 안쪽까지 합치지 않는다).
    public func applyingConfigOverrides(_ overrides: [String: AlfredConfigValue]) -> AlfredObject {
        guard !overrides.isEmpty else { return self }
        let merged = rawConfig.merging(overrides) { _, override in override }
        let config = AlfredWorkflowParser.parseConfig(type: type, raw: AlfredConfigValue.foundation(merged))
        return AlfredObject(uid: uid, type: type, version: version, config: config, rawConfig: merged)
    }
}

/// 객체 종류별 설정. 지원하지 않는 타입은 `.unsupported` 로 남겨 두고 실행 시 그 체인만 건너뛴다.
public enum AlfredObjectConfig: Sendable, Equatable {
    // 입력
    case keyword(AlfredKeywordInput)
    case scriptFilter(AlfredScriptFilterInput)
    case fileFilter(AlfredFileFilterInput)
    case listFilter(AlfredListFilterInput)
    // 트리거
    case hotkey(AlfredHotkeyTrigger)
    // 액션
    case openURL(AlfredOpenURLAction)
    case script(AlfredScript)
    case appleScript(AlfredAppleScriptAction)
    case openFile(AlfredOpenFileAction)
    case launchFiles(AlfredLaunchFilesAction)
    case revealFile
    case browseInAlfred
    // 출력
    case notification(AlfredNotificationOutput)
    case clipboard(AlfredClipboardOutput)
    case largeType(AlfredLargeTypeOutput)
    // 유틸리티
    case argument(AlfredArgumentUtility)
    case conditional(AlfredConditionalUtility)
    case filter(AlfredFilterUtility)
    case delay(AlfredDelayUtility)
    case junction
    // 확장 유틸리티 (AlfredExtendedObjects.swift, workflows-19)
    case transform(AlfredTransformUtility)
    case replace(AlfredReplaceUtility)
    case splitArgument(AlfredSplitUtility)
    case joinArguments(AlfredJoinUtility)
    case random(AlfredRandomUtility)
    case expression(AlfredExpressionUtility)
    case jsonConfiguration(AlfredJSONConfigurationUtility)
    case fileConditional(AlfredFileConditionalUtility)
    case dialogConditional(AlfredDialogConditionalUtility)
    case hideAlfred(AlfredHideAlfredUtility)
    case showAlfred(AlfredShowAlfredUtility)
    case debug(AlfredDebugUtility)
    // 확장 액션 (workflows-20)
    case terminalCommand(AlfredTerminalCommandAction)
    case browseInTerminal(AlfredBrowseInTerminalAction)
    case defaultWebSearch(AlfredDefaultWebSearchAction)
    case systemCommand(AlfredSystemCommandAction)
    // 확장 출력 (workflows-20·21)
    case writeFile(AlfredWriteFileOutput)
    case playSound(AlfredPlaySoundOutput)
    case speak(AlfredSpeakOutput)
    case dispatchKeyCombo(AlfredDispatchKeyComboOutput)
    case callExternalTrigger(AlfredCallExternalTriggerOutput)
    // 확장 트리거 (workflows-21)
    case externalTrigger(AlfredExternalTrigger)
    /// 톡톡이 모르는 타입 (연관값은 `type` 원문)
    case unsupported(String)

    /// 키워드로 부르는 입력 객체면 그 키워드
    public var keyword: String? {
        switch self {
        case .keyword(let c): return c.keyword
        case .scriptFilter(let c): return c.keyword
        case .fileFilter(let c): return c.keyword
        case .listFilter(let c): return c.keyword
        default: return nil
        }
    }

    /// 키워드 입력 객체의 공통 속성 (안내 줄 제목·부제, 인자 모드, 공백 요구)
    public var keywordInputTraits: AlfredKeywordInputTraits? {
        switch self {
        case .keyword(let c): return AlfredKeywordInputTraits(keyword: c.keyword, withSpace: c.withSpace, argument: c.argument, title: c.title, subtitle: c.subtitle)
        case .scriptFilter(let c): return AlfredKeywordInputTraits(keyword: c.keyword, withSpace: c.withSpace, argument: c.argument, title: c.title, subtitle: c.subtitle)
        case .fileFilter(let c): return AlfredKeywordInputTraits(keyword: c.keyword, withSpace: c.withSpace, argument: c.argument, title: c.title, subtitle: c.subtitle)
        case .listFilter(let c): return AlfredKeywordInputTraits(keyword: c.keyword, withSpace: c.withSpace, argument: c.argument, title: c.title, subtitle: c.subtitle)
        default: return nil
        }
    }

    public var isInput: Bool { keyword != nil }

    public var isUnsupported: Bool {
        if case .unsupported = self { return true }
        return false
    }

    /// 사람이 읽는 짧은 이름 (설정 창·로그용)
    public var displayName: String {
        switch self {
        case .keyword: return "Keyword"
        case .scriptFilter: return "Script Filter"
        case .fileFilter: return "File Filter"
        case .listFilter: return "List Filter"
        case .hotkey: return "Hotkey"
        case .openURL: return "Open URL"
        case .script: return "Run Script"
        case .appleScript: return "Run NSAppleScript"
        case .openFile: return "Open File"
        case .launchFiles: return "Launch Apps / Files"
        case .revealFile: return "Reveal File in Finder"
        case .browseInAlfred: return "Browse in Alfred"
        case .notification: return "Post Notification"
        case .clipboard: return "Copy to Clipboard"
        case .largeType: return "Large Type"
        case .argument: return "Arg and Vars"
        case .conditional: return "Conditional"
        case .filter: return "Filter"
        case .delay: return "Delay"
        case .junction: return "Junction"
        case .transform: return "Transform"
        case .replace: return "Replace"
        case .splitArgument: return "Split Arg"
        case .joinArguments: return "Join Args"
        case .random: return "Random"
        case .expression: return "Expression"
        case .jsonConfiguration: return "JSON Configuration"
        case .fileConditional: return "File Conditional"
        case .dialogConditional: return "Dialog Conditional"
        case .hideAlfred: return "Hide Alfred"
        case .showAlfred: return "Show Alfred"
        case .debug: return "Debug"
        case .terminalCommand: return "Terminal Command"
        case .browseInTerminal: return "Browse in Terminal"
        case .defaultWebSearch: return "Default Web Search"
        case .systemCommand: return "System Command"
        case .writeFile: return "Write File"
        case .playSound: return "Play Sound"
        case .speak: return "Speak"
        case .dispatchKeyCombo: return "Dispatch Key Combo"
        case .callExternalTrigger: return "Call External Trigger"
        case .externalTrigger: return "External Trigger"
        case .unsupported(let type): return type
        }
    }
}

/// 키워드 입력 객체들의 공통 속성
public struct AlfredKeywordInputTraits: Sendable, Equatable {
    public var keyword: String
    public var withSpace: Bool
    public var argument: AlfredArgumentMode
    public var title: String
    public var subtitle: String

    public init(keyword: String, withSpace: Bool, argument: AlfredArgumentMode, title: String, subtitle: String) {
        self.keyword = keyword
        self.withSpace = withSpace
        self.argument = argument
        self.title = title
        self.subtitle = subtitle
    }
}

/// 인자 요구 방식 (`argumenttype`)
public enum AlfredArgumentMode: Int, Sendable, Equatable {
    case required = 0
    case optional = 1
    case none = 2
}

// MARK: - 입력

public struct AlfredKeywordInput: Sendable, Equatable {
    public var keyword: String
    public var withSpace: Bool
    public var argument: AlfredArgumentMode
    /// 안내 줄 제목 (`text`)
    public var title: String
    /// 안내 줄 부제 (`subtext`)
    public var subtitle: String

    public init(keyword: String, withSpace: Bool = true, argument: AlfredArgumentMode = .required, title: String = "", subtitle: String = "") {
        self.keyword = keyword
        self.withSpace = withSpace
        self.argument = argument
        self.title = title
        self.subtitle = subtitle
    }
}

/// 스크립트 필터가 이미 받은 결과를 톡톡이 거를 때의 매칭 방식 (`alfredfiltersresultsmatchmode`)
public enum AlfredResultsMatchMode: Int, Sendable, Equatable {
    /// 제목(또는 match)의 단어 시작에서 일치 (기본)
    case exactFromStartOrWhitespace = 0
    case exactFromStart = 1
    case wordsAnyOrder = 2
    case wordsSequential = 3
}

public struct AlfredScriptFilterInput: Sendable, Equatable {
    public var keyword: String
    public var withSpace: Bool
    public var argument: AlfredArgumentMode
    public var title: String
    public var subtitle: String
    /// 스크립트가 처음 도는 동안 보여줄 부제 (`runningsubtext`)
    public var runningSubtitle: String
    public var script: AlfredScript
    /// true 면 스크립트를 한 번만 돌리고 결과를 톡톡이 거른다 (`alfredfiltersresults`)
    public var alfredFiltersResults: Bool
    public var matchMode: AlfredResultsMatchMode
    /// 1 = 이전 실행을 기다림, 2 = 이전 실행 중단 (`queuemode`)
    public var queueMode: Int
    /// 0 = 즉시, 1 = 자동, 2 = 사용자 지정 (`queuedelaymode`)
    public var queueDelayMode: Int
    /// 사용자 지정 지연 (`queuedelaycustom`, 1 = 100 ms … 10 = 1000 ms)
    public var queueDelayCustom: Int
    /// 첫 글자는 즉시 실행 (`queuedelayimmediatelyinitially`)
    public var queueDelayImmediatelyInitially: Bool
    /// 0 = 앞뒤 공백 제거, 1 = 제거 안 함 (`argumenttrimmode`)
    public var argumentTrimMode: Int
    /// 빈 인자를 nil 로 (`argumenttreatemptyqueryasnil`)
    public var treatsEmptyQueryAsNil: Bool

    public init(
        keyword: String,
        withSpace: Bool = true,
        argument: AlfredArgumentMode = .required,
        title: String = "",
        subtitle: String = "",
        runningSubtitle: String = "",
        script: AlfredScript,
        alfredFiltersResults: Bool = false,
        matchMode: AlfredResultsMatchMode = .exactFromStartOrWhitespace,
        queueMode: Int = 1,
        queueDelayMode: Int = 0,
        queueDelayCustom: Int = 1,
        queueDelayImmediatelyInitially: Bool = false,
        argumentTrimMode: Int = 0,
        treatsEmptyQueryAsNil: Bool = false
    ) {
        self.keyword = keyword
        self.withSpace = withSpace
        self.argument = argument
        self.title = title
        self.subtitle = subtitle
        self.runningSubtitle = runningSubtitle
        self.script = script
        self.alfredFiltersResults = alfredFiltersResults
        self.matchMode = matchMode
        self.queueMode = queueMode
        self.queueDelayMode = queueDelayMode
        self.queueDelayCustom = queueDelayCustom
        self.queueDelayImmediatelyInitially = queueDelayImmediatelyInitially
        self.argumentTrimMode = argumentTrimMode
        self.treatsEmptyQueryAsNil = treatsEmptyQueryAsNil
    }

    /// 스크립트를 돌리기 전에 기다릴 시간(초). 글자마다 프로세스를 띄우지 않기 위한 것. 즉시 모드는 0.
    public func queueDelay(isFirstCharacter: Bool) -> TimeInterval {
        if isFirstCharacter && queueDelayImmediatelyInitially { return 0 }
        switch queueDelayMode {
        case 0: return 0
        case 2: return Double(max(1, min(10, queueDelayCustom))) * 0.1
        default: return 0.2
        }
    }
}

/// 스크립트 언어 (`type`). 숫자는 info.plist 의 값.
public enum AlfredScriptType: Int, Sendable, Equatable, CaseIterable {
    case bash = 0
    case php = 1
    case ruby = 2
    case python = 3
    case perl = 4
    case zsh = 5
    case appleScript = 6
    case javaScript = 7
    /// 워크플로 폴더의 파일을 직접 실행 (`scriptfile`)
    case external = 8

    public var displayName: String {
        switch self {
        case .bash: return "bash"
        case .php: return "php"
        case .ruby: return "ruby"
        case .python: return "python"
        case .perl: return "perl"
        case .zsh: return "zsh"
        case .appleScript: return "osascript (AppleScript)"
        case .javaScript: return "osascript (JavaScript)"
        case .external: return "external script"
        }
    }
}

/// 인자를 스크립트에 넘기는 방식 (`scriptargtype`)
public enum AlfredScriptArgumentMode: Int, Sendable, Equatable {
    /// 스크립트 본문의 `{query}` 를 (이스케이프해서) 치환
    case query = 0
    /// argv 로 전달
    case argv = 1
}

/// 실행할 스크립트 (Run Script 액션과 Script Filter 가 같이 쓴다)
public struct AlfredScript: Sendable, Equatable {
    public var type: AlfredScriptType
    public var argumentMode: AlfredScriptArgumentMode
    /// `{query}` 치환 때 적용할 이스케이프 (`escaping`)
    public var escaping: AlfredEscaping
    /// 스크립트 본문 (`script`)
    public var text: String
    /// 외부 스크립트 파일 경로, 워크플로 폴더 기준 (`scriptfile`)
    public var file: String
    /// true 면 이전 실행이 끝나기 전에도 새로 띄운다 (`concurrently`)
    public var runsConcurrently: Bool

    public init(type: AlfredScriptType = .bash, argumentMode: AlfredScriptArgumentMode = .query, escaping: AlfredEscaping = .all, text: String = "", file: String = "", runsConcurrently: Bool = false) {
        self.type = type
        self.argumentMode = argumentMode
        self.escaping = escaping
        self.text = text
        self.file = file
        self.runsConcurrently = runsConcurrently
    }
}

/// 파일 필터의 메타데이터 필드 조건 하나 (`fields` 원소)
public struct AlfredFileFilterField: Sendable, Equatable {
    /// 예: kMDItemDisplayName
    public var field: String
    /// 값 템플릿 (보통 "{query}", 고정값이면 그대로)
    public var value: String
    /// 질의를 단어로 쪼개 각각 조건으로
    public var splitsWords: Bool
    /// 단어 시작에서만 일치
    public var matchesWords: Bool
    /// 부정 조건
    public var isNegated: Bool

    public init(field: String, value: String = "{query}", splitsWords: Bool = true, matchesWords: Bool = true, isNegated: Bool = false) {
        self.field = field
        self.value = value
        self.splitsWords = splitsWords
        self.matchesWords = matchesWords
        self.isNegated = isNegated
    }
}

public struct AlfredFileFilterInput: Sendable, Equatable {
    public var keyword: String
    public var withSpace: Bool
    public var argument: AlfredArgumentMode
    public var title: String
    public var subtitle: String
    public var fields: [AlfredFileFilterField]
    /// 검색 범위 폴더들 (`~` 포함 가능). 비어 있으면 전체.
    public var scopes: [String]
    /// UTI 들. "+public.image" 처럼 `+` 로 시작하면 ContentTypeTree 포함 검색.
    public var types: [String]
    public var includesSystemFiles: Bool
    /// 필드 조건을 앞에서 고정 (`anchorfields`)
    public var anchorsFields: Bool
    /// 결과 수 제한 (`limit`). 파서가 10…200 으로 자르고 0(기본)이면 40 (`resultLimit(plistValue:)`).
    public var limit: Int
    /// 날짜 범위 원문 (`daterange`, 0 = 없음). 해석은 `dateRangeFilter` (AlfredFileFilterOptions.swift).
    public var dateRange: Int
    /// 정렬 원문 (`sortmode`, 0 = Alfred Knowledge). 해석은 `sort`.
    public var sortMode: Int

    public init(keyword: String, withSpace: Bool = true, argument: AlfredArgumentMode = .required, title: String = "", subtitle: String = "", fields: [AlfredFileFilterField] = [], scopes: [String] = [], types: [String] = [], includesSystemFiles: Bool = false, anchorsFields: Bool = true, limit: Int = 40, dateRange: Int = 0, sortMode: Int = 0) {
        self.keyword = keyword
        self.withSpace = withSpace
        self.argument = argument
        self.title = title
        self.subtitle = subtitle
        self.fields = fields
        self.scopes = scopes
        self.types = types
        self.includesSystemFiles = includesSystemFiles
        self.anchorsFields = anchorsFields
        self.limit = limit
        self.dateRange = dateRange
        self.sortMode = sortMode
    }
}

/// 고정 목록 항목 (`items` JSON 의 원소)
public struct AlfredListItem: Sendable, Equatable {
    public var title: String
    public var subtitle: String
    public var arg: String
    /// 매칭에 쓸 문자열 (비어 있으면 title)
    public var match: String
    /// 워크플로 폴더의 "List Filter Images" 안 파일 이름
    public var imageFile: String
    public var uid: String
    public var variables: [String: String]

    public init(title: String, subtitle: String = "", arg: String = "", match: String = "", imageFile: String = "", uid: String = "", variables: [String: String] = [:]) {
        self.title = title
        self.subtitle = subtitle
        self.arg = arg
        self.match = match
        self.imageFile = imageFile
        self.uid = uid
        self.variables = variables
    }

    public var matchText: String { match.isEmpty ? title : match }
}

public struct AlfredListFilterInput: Sendable, Equatable {
    public var keyword: String
    public var withSpace: Bool
    public var argument: AlfredArgumentMode
    public var title: String
    public var subtitle: String
    public var runningSubtitle: String
    /// true 면 매칭 점수로 재정렬하지 않는다
    public var fixedOrder: Bool
    public var items: [AlfredListItem]

    public init(keyword: String, withSpace: Bool = true, argument: AlfredArgumentMode = .required, title: String = "", subtitle: String = "", runningSubtitle: String = "", fixedOrder: Bool = false, items: [AlfredListItem] = []) {
        self.keyword = keyword
        self.withSpace = withSpace
        self.argument = argument
        self.title = title
        self.subtitle = subtitle
        self.runningSubtitle = runningSubtitle
        self.fixedOrder = fixedOrder
        self.items = items
    }
}

// MARK: - 트리거

/// 핫키 트리거의 인자 종류 (`argument`). 공개 워크플로들의 info.plist 로 확인한 값: 0 없음(기본), 1 macOS 선택 텍스트, 3 고정 텍스트(`argumenttext`).
/// 2 클립보드 내용, 4 macOS 찾기 보드는 Alfred 의 메뉴 순서(선택, 클립보드, 찾기 보드, 텍스트, 없음)에서 유추한 `[가정]`.
public enum AlfredHotkeyArgument: Int, Sendable, Equatable {
    case none = 0
    case selection = 1
    case clipboard = 2
    case text = 3
    case findPasteboard = 4
}

/// 핫키 트리거. 켜진 워크플로의 핫키는 톡톡이 전역 핫키(Carbon)로 등록해 연결된 체인을 실행한다 (WorkflowHotkeyController).
public struct AlfredHotkeyTrigger: Sendable, Equatable {
    /// 가상 키 코드 (`hotkey`, 0 이면 미설정)
    public var keyCode: Int
    /// 수정키 비트 (`hotmod`)
    public var modifiers: AlfredModifiers
    /// 표시용 키 이름 (`hotstring`)
    public var keyString: String
    /// 인자 종류 원문 (`argument`). 해석은 `argumentKind`.
    public var argument: Int
    /// 인자 고정값 (`argumenttext`)
    public var argumentText: String
    /// 0 = 워크플로로 전달, 1 = Alfred(톡톡 런처) 창 열기 (`action`). 해석은 `actionKind` (AlfredHotkey.swift).
    /// 창 열기에서는 `argumentText` 가 인자 앞 접두어다 (`launcherText(argumentValue:)`).
    public var action: Int
    /// 관련 앱 번들 ID 들 (`relatedApps`)
    public var relatedApps: [String]
    /// 관련 앱 모드 (`relatedAppsMode`): 0 무시, 1 이 앱들이 앞에 있을 때만 동작, 2 이 앱들이 앞에 없을 때만 동작 (2 는 `[가정]`)
    public var relatedAppsMode: Int
    /// 창 열기에서 커서를 글 앞에 둔다 (`leftcursor`, false 면 끝)
    public var placesCursorLeft: Bool
    /// 앞 앱 이름을 변수로 넘긴다 (`focusedappvariable`)
    public var setsFocusedAppVariable: Bool
    /// 그 변수 이름 (`focusedappvariablename`, 비면 "focusedapp")
    public var focusedAppVariableName: String

    public init(
        keyCode: Int = 0,
        modifiers: AlfredModifiers = [],
        keyString: String = "",
        argument: Int = 0,
        argumentText: String = "",
        action: Int = 0,
        relatedApps: [String] = [],
        relatedAppsMode: Int = 0,
        placesCursorLeft: Bool = false,
        setsFocusedAppVariable: Bool = false,
        focusedAppVariableName: String = ""
    ) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyString = keyString
        self.argument = argument
        self.argumentText = argumentText
        self.action = action
        self.relatedApps = relatedApps
        self.relatedAppsMode = relatedAppsMode
        self.placesCursorLeft = placesCursorLeft
        self.setsFocusedAppVariable = setsFocusedAppVariable
        self.focusedAppVariableName = focusedAppVariableName
    }

    public var isConfigured: Bool { keyCode != 0 || !keyString.isEmpty }

    /// 등록할 조합. 키가 비어 있으면 nil.
    public var combo: HotkeyCombo? {
        isConfigured ? HotkeyCombo(keyCode: keyCode, modifiers: modifiers) : nil
    }

    public var argumentKind: AlfredHotkeyArgument {
        AlfredHotkeyArgument(rawValue: argument) ?? .none
    }

    /// 눌리면 연결된 체인을 실행하는 핫키인지 (`action` 0). 창 열기는 `opensLauncher`.
    public var passesThroughToWorkflow: Bool { actionKind == .passThroughToWorkflow }

    /// "⌃⌥⌘K" 같은 표시 문자열. 키가 비어 있으면 빈 문자열. 키 이름이 없으면 키 코드 표(KeyCodeNames)를 쓴다.
    public var displayString: String {
        combo?.displayString(keyString: keyString) ?? ""
    }

    /// 관련 앱 규칙으로 지금 앞에 있는 앱에서 동작하는지
    public func isActive(frontmostBundleID: String?) -> Bool {
        switch relatedAppsMode {
        case 1:
            guard let frontmostBundleID else { return false }
            return relatedApps.contains(frontmostBundleID)
        case 2:
            guard let frontmostBundleID else { return true }
            return !relatedApps.contains(frontmostBundleID)
        default:
            return true
        }
    }
}

// MARK: - 액션

public struct AlfredOpenURLAction: Sendable, Equatable {
    /// URL 템플릿 (`{query}`, `{var:x}`)
    public var url: String
    /// 열 브라우저 번들 ID (비어 있으면 기본)
    public var browser: String
    /// 공백 치환 문자 (`spaces`: "" → %20, "+" → +)
    public var spaces: String
    /// `{query}` 를 퍼센트 인코딩하지 않음 (`skipqueryencode`)
    public var skipsQueryEncoding: Bool
    /// `{var:x}` 를 퍼센트 인코딩하지 않음 (`skipvarencode`)
    public var skipsVariableEncoding: Bool
    /// 구식 키 `utf8`
    public var utf8: Bool

    public init(url: String, browser: String = "", spaces: String = "", skipsQueryEncoding: Bool = false, skipsVariableEncoding: Bool = false, utf8: Bool = true) {
        self.url = url
        self.browser = browser
        self.spaces = spaces
        self.skipsQueryEncoding = skipsQueryEncoding
        self.skipsVariableEncoding = skipsVariableEncoding
        self.utf8 = utf8
    }
}

/// Run NSAppleScript 액션. 본문은 `on alfred_script(q) … end alfred_script` 핸들러 형식.
public struct AlfredAppleScriptAction: Sendable, Equatable {
    public var source: String
    public var cachesScript: Bool

    public init(source: String, cachesScript: Bool = true) {
        self.source = source
        self.cachesScript = cachesScript
    }
}

public struct AlfredOpenFileAction: Sendable, Equatable {
    /// 열 앱 (경로 또는 번들 ID, 비어 있으면 기본 앱) (`openwith`)
    public var openWith: String
    /// 고정 파일 (비어 있으면 입력을 경로로 쓴다) (`sourcefile`)
    public var sourceFile: String

    public init(openWith: String = "", sourceFile: String = "") {
        self.openWith = openWith
        self.sourceFile = sourceFile
    }
}

public struct AlfredLaunchFilesAction: Sendable, Equatable {
    public var paths: [String]
    /// 이미 실행 중이면 종료 (`toggle`)
    public var toggles: Bool

    public init(paths: [String] = [], toggles: Bool = false) {
        self.paths = paths
        self.toggles = toggles
    }
}

// MARK: - 출력

public struct AlfredNotificationOutput: Sendable, Equatable {
    public var title: String
    public var text: String
    public var onlyShowIfQueryPopulated: Bool
    public var sticky: Bool
    public var lastPathComponent: Bool
    public var removesExtension: Bool

    public init(title: String = "", text: String = "{query}", onlyShowIfQueryPopulated: Bool = true, sticky: Bool = false, lastPathComponent: Bool = false, removesExtension: Bool = false) {
        self.title = title
        self.text = text
        self.onlyShowIfQueryPopulated = onlyShowIfQueryPopulated
        self.sticky = sticky
        self.lastPathComponent = lastPathComponent
        self.removesExtension = removesExtension
    }
}

public struct AlfredClipboardOutput: Sendable, Equatable {
    public var text: String
    public var autoPastes: Bool
    /// 클립보드 히스토리에 남기지 않음 (톡톡은 히스토리가 없으므로 무시)
    public var isTransient: Bool
    public var ignoresDynamicPlaceholders: Bool

    public init(text: String = "{query}", autoPastes: Bool = false, isTransient: Bool = false, ignoresDynamicPlaceholders: Bool = false) {
        self.text = text
        self.autoPastes = autoPastes
        self.isTransient = isTransient
        self.ignoresDynamicPlaceholders = ignoresDynamicPlaceholders
    }
}

public struct AlfredLargeTypeOutput: Sendable, Equatable {
    public var text: String

    public init(text: String = "{query}") {
        self.text = text
    }
}

// MARK: - 유틸리티

/// Arg and Vars
public struct AlfredArgumentUtility: Sendable, Equatable {
    /// 새 인자 템플릿 (`argument`)
    public var argument: String
    /// 설정할 변수들 (값은 템플릿) (`variables`)
    public var variables: [String: String]
    /// true 면 인자를 바꾸지 않고 변수만 설정 (`passthroughargument`)
    public var passesThroughArgument: Bool

    public init(argument: String = "{query}", variables: [String: String] = [:], passesThroughArgument: Bool = false) {
        self.argument = argument
        self.variables = variables
        self.passesThroughArgument = passesThroughArgument
    }
}

/// 조건·필터의 비교 방식 (`matchmode`). `[가정]` 숫자 배치는 Alfred 의 메뉴 순서에서 유추한 값이다.
public enum AlfredMatchMode: Int, Sendable, Equatable {
    case isEqual = 0
    case isNotEqual = 1
    case isGreaterThan = 2
    case isLessThan = 3
    case matchesRegex = 4
    case doesNotMatchRegex = 5
    case contains = 6
    case doesNotContain = 7
    case exists = 8
    case doesNotExist = 9
}

public struct AlfredCondition: Sendable, Equatable {
    /// 연결의 `sourceoutputuid` 와 맞춰 보는 식별자
    public var uid: String
    /// 비교 대상 템플릿 (`inputstring`, 보통 "{query}")
    public var inputString: String
    /// 비교값 템플릿 (`matchstring`)
    public var matchString: String
    public var matchMode: AlfredMatchMode
    public var isCaseSensitive: Bool
    public var outputLabel: String

    public init(uid: String, inputString: String = "{query}", matchString: String = "", matchMode: AlfredMatchMode = .isEqual, isCaseSensitive: Bool = false, outputLabel: String = "") {
        self.uid = uid
        self.inputString = inputString
        self.matchString = matchString
        self.matchMode = matchMode
        self.isCaseSensitive = isCaseSensitive
        self.outputLabel = outputLabel
    }
}

public struct AlfredConditionalUtility: Sendable, Equatable {
    public var conditions: [AlfredCondition]
    public var elseLabel: String
    public var hidesElse: Bool

    public init(conditions: [AlfredCondition] = [], elseLabel: String = "else", hidesElse: Bool = false) {
        self.conditions = conditions
        self.elseLabel = elseLabel
        self.hidesElse = hidesElse
    }
}

public struct AlfredFilterUtility: Sendable, Equatable {
    public var inputString: String
    public var matchString: String
    public var matchMode: AlfredMatchMode
    public var isCaseSensitive: Bool

    public init(inputString: String = "{query}", matchString: String = "", matchMode: AlfredMatchMode = .isEqual, isCaseSensitive: Bool = false) {
        self.inputString = inputString
        self.matchString = matchString
        self.matchMode = matchMode
        self.isCaseSensitive = isCaseSensitive
    }
}

public struct AlfredDelayUtility: Sendable, Equatable {
    public var seconds: Double

    public init(seconds: Double = 1) {
        self.seconds = seconds
    }
}

// MARK: - 사용자 설정 (Workflow Configuration)

/// `userconfigurationconfig` 의 항목 하나. 설정 창의 간단 폼이 이 값을 보고 입력란을 만든다.
public struct AlfredUserConfigurationItem: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Equatable {
        case textField = "textfield"
        case textArea = "textarea"
        case checkbox = "checkbox"
        case popupButton = "popupbutton"
        case slider = "slider"
        case filePicker = "filepicker"
        case unknown
    }

    /// 환경 변수 이름 (`variable`)
    public var variable: String
    public var label: String
    public var description: String
    public var kind: Kind
    /// 기본값 (문자열로 통일. checkbox 는 "1"/"0", slider 는 숫자 문자열)
    public var defaultValue: String
    public var isRequired: Bool
    /// popupbutton 의 선택지 (`pairs`: [[label, value]])
    public var options: [(label: String, value: String)]
    /// slider 범위
    public var minValue: Double?
    public var maxValue: Double?

    public var id: String { variable }

    public init(variable: String, label: String = "", description: String = "", kind: Kind = .textField, defaultValue: String = "", isRequired: Bool = false, options: [(label: String, value: String)] = [], minValue: Double? = nil, maxValue: Double? = nil) {
        self.variable = variable
        self.label = label
        self.description = description
        self.kind = kind
        self.defaultValue = defaultValue
        self.isRequired = isRequired
        self.options = options
        self.minValue = minValue
        self.maxValue = maxValue
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.variable == rhs.variable && lhs.label == rhs.label && lhs.description == rhs.description && lhs.kind == rhs.kind
            && lhs.defaultValue == rhs.defaultValue && lhs.isRequired == rhs.isRequired
            && lhs.options.map(\.label) == rhs.options.map(\.label) && lhs.options.map(\.value) == rhs.options.map(\.value)
            && lhs.minValue == rhs.minValue && lhs.maxValue == rhs.maxValue
    }
}
