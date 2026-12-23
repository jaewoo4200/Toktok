import Foundation

// Alfred 5 의 유틸리티·액션·출력·External Trigger 객체 설정 (workflows-18·19·20·21).
// 키 이름과 값의 뜻은 공개 도움말(alfredapp.com/help/workflows)과 GitHub 공개 워크플로들의 info.plist 를 참고했다.
// 확인하지 못한 키는 주석에 `[가정]` 으로 표시했다. 실행은 앱 계층(WorkflowEngine)이 맡는다.

// MARK: - 유틸리티

/// Transform 의 변환 종류 (`type`). 도움말 메뉴 순서와 같다.
/// 0·2·3·6 은 공개 워크플로의 메모·연결로 확인, 4(Reverse)·5(Strip diacritics)는 메뉴 순서에서 유추한 `[가정]`.
public enum AlfredTransformKind: Int, Sendable, Equatable, CaseIterable {
    case trimWhitespace = 0
    case upperCase = 1
    case lowerCase = 2
    case capitalCase = 3
    case reverse = 4
    case stripDiacritics = 5
    case stripNonAlphanumeric = 6

    /// 같은 변환을 하는 자리 표시자 변환자 (`{query.lowercase}`)
    public var modifier: AlfredTextModifier {
        switch self {
        case .trimWhitespace: .trim
        case .upperCase: .uppercase
        case .lowerCase: .lowercase
        case .capitalCase: .capitals
        case .reverse: .reverse
        case .stripDiacritics: .stripDiacritics
        case .stripNonAlphanumeric: .stripNonAlphanumeric
        }
    }
}

public struct AlfredTransformUtility: Sendable, Equatable {
    /// 원문 (`type`). 해석은 `kind`.
    public var type: Int

    public init(type: Int = 0) {
        self.type = type
    }

    /// 모르는 값이면 nil (실행 시 입력을 그대로 넘긴다)
    public var kind: AlfredTransformKind? { AlfredTransformKind(rawValue: type) }
}

/// Replace 의 일치 방식 (`matchmode`)
public enum AlfredReplaceMode: Int, Sendable, Equatable {
    /// 문자열 그대로, 대소문자 구분
    case string = 0
    /// 정규식 (ICU). 바꿀 글에서 `$1` 로 캡처 그룹을 쓴다.
    case regex = 1
    /// 입력이 비어 있을 때만 `replaceString` 으로 바꾼다
    case emptyInput = 2
}

public struct AlfredReplaceUtility: Sendable, Equatable {
    public var mode: AlfredReplaceMode
    /// 찾을 글 (`matchstring`, 템플릿)
    public var matchString: String
    /// 바꿀 글 (`replacestring`, 템플릿)
    public var replaceString: String
    /// 정규식 대소문자 무시 (`regexcaseinsensitive`)
    public var regexCaseInsensitive: Bool
    /// 정규식 `^`·`$` 가 줄마다 (`regexmultiline`)
    public var regexMultiline: Bool

    public init(mode: AlfredReplaceMode = .string, matchString: String = "", replaceString: String = "", regexCaseInsensitive: Bool = false, regexMultiline: Bool = false) {
        self.mode = mode
        self.matchString = matchString
        self.replaceString = replaceString
        self.regexCaseInsensitive = regexCaseInsensitive
        self.regexMultiline = regexMultiline
    }
}

/// Split Arg 의 결과 형태 (`outputas`)
public enum AlfredSplitOutput: Int, Sendable, Equatable {
    /// `<접두어>1`, `<접두어>2` … 변수로 (인자는 그대로)
    case variables = 0
    /// 여러 인자로
    case arguments = 1
}

public struct AlfredSplitUtility: Sendable, Equatable {
    /// 구분자 (`delimiter`, 기본 ",")
    public var delimiter: String
    public var output: AlfredSplitOutput
    /// 조각마다 앞뒤 공백 제거 (`trimarguments`)
    public var trimsArguments: Bool
    /// 빈 조각 버림 (`discardemptyarguments`)
    public var discardsEmptyArguments: Bool
    /// 변수 이름 접두어 (`variableprefix`, 기본 "split")
    public var variablePrefix: String

    public init(delimiter: String = ",", output: AlfredSplitOutput = .variables, trimsArguments: Bool = true, discardsEmptyArguments: Bool = false, variablePrefix: String = "split") {
        self.delimiter = delimiter
        self.output = output
        self.trimsArguments = trimsArguments
        self.discardsEmptyArguments = discardsEmptyArguments
        self.variablePrefix = variablePrefix
    }
}

/// Join Args: 여러 인자를 하나로 (`delimiter`, 기본 새 줄)
public struct AlfredJoinUtility: Sendable, Equatable {
    public var delimiter: String

    public init(delimiter: String = "\n") {
        self.delimiter = delimiter
    }
}

/// Random 의 종류 (`type`)
public enum AlfredRandomKind: Int, Sendable, Equatable {
    case uuid = 0
    /// `minNumber`…`maxNumber` 사이 정수
    case number = 1
    /// `words` 목록에서 하나
    case word = 2
}

public struct AlfredRandomUtility: Sendable, Equatable {
    public var kind: AlfredRandomKind
    /// 범위 시작 (`minnumber`, 템플릿). `[가정]` 키가 없으면 도움말 예시의 1.
    public var minNumber: String
    /// 범위 끝 (`maxnumber`, 템플릿). `[가정]` 키가 없으면 10.
    public var maxNumber: String
    /// 새 줄·쉼표로 나눈 목록 (`words`, 템플릿)
    public var words: String

    public init(kind: AlfredRandomKind = .uuid, minNumber: String = "1", maxNumber: String = "10", words: String = "") {
        self.kind = kind
        self.minNumber = minNumber
        self.maxNumber = maxNumber
        self.words = words
    }
}

/// Expression: 수식(템플릿)을 계산해 결과를 인자로 (Alfred 5.1)
public struct AlfredExpressionUtility: Sendable, Equatable {
    /// `expression`. `[가정]` 키가 없으면 입력 자체를 수식으로.
    public var expression: String

    public init(expression: String = "{query}") {
        self.expression = expression
    }
}

/// JSON Configuration: `{"alfredworkflow": {"arg", "config", "variables"}}` 문자열 (`json`, 템플릿).
/// 자리 표시자를 치환한 뒤 Run Script 출력과 같은 방식으로 읽는다 (`AlfredScriptOutput`).
public struct AlfredJSONConfigurationUtility: Sendable, Equatable {
    public var json: String

    public init(json: String = "") {
        self.json = json
    }
}

/// File Conditional: 입력 경로(여럿이면 모두)가 있으면 "fileexists" 출력, 아니면 else 출력
public struct AlfredFileConditionalUtility: Sendable, Equatable {
    /// 연결의 `sourceoutputuid` 가 이것이면 "파일 있음" 출력. 없는 연결은 else.
    public static let existsOutputUID = "fileexists"
    /// 도움말의 기본 UTI 변수 이름
    public static let defaultUTIVariableName = "fileuti"

    /// 파일이 있으면 UTI 를 변수로 (`outputfileuti`). 여러 파일이면 쉼표로 이은 목록.
    public var outputsFileUTI: Bool
    /// UTI 변수 이름 (`fileutivariablename`, 비면 "fileuti")
    public var fileUTIVariableName: String

    public init(outputsFileUTI: Bool = false, fileUTIVariableName: String = "") {
        self.outputsFileUTI = outputsFileUTI
        self.fileUTIVariableName = fileUTIVariableName
    }

    public var utiVariableName: String {
        let trimmed = fileUTIVariableName.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? Self.defaultUTIVariableName : trimmed
    }
}

public struct AlfredDialogButton: Sendable, Equatable {
    public var label: String
    /// 연결의 `sourceoutputuid` ("_button1" …)
    public var outputUID: String

    public init(label: String, outputUID: String) {
        self.label = label
        self.outputUID = outputUID
    }
}

/// Dialog Conditional: macOS 대화상자를 띄우고 누른 버튼의 출력으로 이어간다 (버튼 최대 3개)
public struct AlfredDialogConditionalUtility: Sendable, Equatable {
    public static let maxButtons = 3

    public var title: String
    /// 본문 (`description`, 템플릿)
    public var text: String
    /// `button1`…`button3` 원문 (빈 문자열 = 그 자리 버튼 없음)
    public var buttonLabels: [String]

    public init(title: String = "", text: String = "", buttonLabels: [String] = ["", "", ""]) {
        self.title = title
        self.text = text
        self.buttonLabels = buttonLabels
    }

    /// 출력 이름. `[가정]` "_button3" 은 공개 표본에 연결이 없어 1·2 의 규칙에서 유추했다.
    public static func outputUID(forButton number: Int) -> String {
        "_button\(number)"
    }

    /// 비어 있지 않은 버튼들 (자리 번호를 출력 이름에 쓴다)
    public var buttons: [AlfredDialogButton] {
        buttonLabels.prefix(Self.maxButtons).enumerated().compactMap { index, label in
            label.isEmpty ? nil : AlfredDialogButton(label: label, outputUID: Self.outputUID(forButton: index + 1))
        }
    }
}

/// Hide Alfred: 'Don't close' 로 열어 둔 창을 원하는 시점에 닫는다
public struct AlfredHideAlfredUtility: Sendable, Equatable {
    /// 쌓인 Text/Image View 하나만 뺀다 (`unstackview`)
    public var unstacksView: Bool

    public init(unstacksView: Bool = false) {
        self.unstacksView = unstacksView
    }
}

/// Show Alfred: 런처를 글과 함께 연다
public struct AlfredShowAlfredUtility: Sendable, Equatable {
    /// 입력 창에 넣을 글 (`argument`, 템플릿)
    public var text: String
    /// 커서를 글 앞에 둔다 (`leftcursor`)
    public var placesCursorLeft: Bool

    public init(text: String = "", placesCursorLeft: Bool = false) {
        self.text = text
        self.placesCursorLeft = placesCursorLeft
    }
}

/// Debug: 디버그 로그에 글을 남기고 입력을 그대로 넘긴다
public struct AlfredDebugUtility: Sendable, Equatable {
    /// 로그 문구 (`argument`, 템플릿)
    public var text: String
    /// 남기기 전에 디버거 내용을 지운다 (`cleardebuggertext`)
    public var clearsDebuggerText: Bool
    /// 다음 객체로 계속 진행 (`processoutputs`). `[가정]` 키가 없으면 true.
    public var processesOutputs: Bool

    public init(text: String = "", clearsDebuggerText: Bool = false, processesOutputs: Bool = true) {
        self.text = text
        self.clearsDebuggerText = clearsDebuggerText
        self.processesOutputs = processesOutputs
    }
}

// MARK: - 액션

/// Terminal Command: 터미널 앱을 열어 명령을 넣는다
public struct AlfredTerminalCommandAction: Sendable, Equatable {
    /// 명령 (`script`, `{query}` 포함 가능)
    public var script: String
    /// `{query}` 치환 때 이스케이프 (`escaping`)
    public var escaping: AlfredEscaping

    public init(script: String = "", escaping: AlfredEscaping = []) {
        self.script = script
        self.escaping = escaping
    }
}

/// Browse in Terminal: 폴더(또는 파일이 든 폴더)를 터미널에서 연다
public struct AlfredBrowseInTerminalAction: Sendable, Equatable {
    /// 고정 경로 (`path`). 비면 입력 경로.
    public var path: String

    public init(path: String = "") {
        self.path = path
    }

    /// 실행 때 치환할 경로 템플릿
    public var pathTemplate: String { path.isEmpty ? "{query}" : path }
}

/// Default Web Search: Alfred 의 기본 웹 검색 하나로 입력을 검색한다
public struct AlfredDefaultWebSearchAction: Sendable, Equatable {
    /// 검색 엔진 식별자 (`searcher`): 네 글자 코드를 32비트 정수로 쓴 것 (1635215215 = "awgo" Google, 1635218553 = "awty" YouTube)
    public var searcher: Int
    /// 열 브라우저 번들 ID (비면 기본)
    public var browser: String

    public init(searcher: Int = 0, browser: String = "") {
        self.searcher = searcher
        self.browser = browser
    }

    /// 네 글자 코드 ("awgo"). 0 이거나 출력할 수 있는 ASCII 네 글자가 아니면 nil.
    public var searcherCode: String? {
        guard searcher > 0, searcher <= Int(UInt32.max) else { return nil }
        let bytes = (0..<4).map { UInt8(truncatingIfNeeded: searcher >> (24 - 8 * $0)) }
        guard bytes.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// System Command 의 명령 (`command`). 1·6·7·8·9·10·11 은 공개 워크플로의 키워드 제목으로 확인,
/// 2·3·4·5 는 도움말 메뉴 순서에서 유추한 `[가정]`. 0 은 표본에 있지만 뜻을 몰라 지원하지 않는다.
public enum AlfredSystemCommand: Int, Sendable, Equatable, CaseIterable {
    case screenSaver = 1
    case showTrash = 2
    case emptyTrash = 3
    case logOut = 4
    case sleep = 5
    case lock = 6
    case restart = 7
    case shutDown = 8
    case quitAllApps = 9
    case ejectAll = 10
    case sleepDisplays = 11

    /// Alfred 메뉴 표기
    public var title: String {
        switch self {
        case .screenSaver: "Screen Saver"
        case .showTrash: "Show Trash"
        case .emptyTrash: "Empty Trash"
        case .logOut: "Log Out"
        case .sleep: "Sleep"
        case .lock: "Lock"
        case .restart: "Restart"
        case .shutDown: "Shut Down"
        case .quitAllApps: "Quit All Apps"
        case .ejectAll: "Eject All"
        case .sleepDisplays: "Sleep Displays"
        }
    }
}

public struct AlfredSystemCommandAction: Sendable, Equatable {
    /// 원문 (`command`). 해석은 `kind`.
    public var command: Int
    /// 실행 전에 확인 창 (`confirm`)
    public var confirms: Bool

    public init(command: Int = 0, confirms: Bool = false) {
        self.command = command
        self.confirms = confirms
    }

    public var kind: AlfredSystemCommand? { AlfredSystemCommand(rawValue: command) }
}

// MARK: - 출력

/// Write File: 파일이 이미 있을 때 (`type`). 1·2 는 공개 워크플로 메모로 확인, 0·3 은 도움말 순서(skip, overwrite, append, prepend)의 `[가정]`.
public enum AlfredWriteFileMode: Int, Sendable, Equatable {
    case skip = 0
    case overwrite = 1
    case append = 2
    case prepend = 3
}

/// Write File 의 상대 경로 기준 폴더 (`relativepathmode`).
/// -1 캐시(alfredapp/simple-diff 가 cache 에서 읽음), 1 워크플로 폴더("src/input/body.json"), 0 데이터 폴더는 `[가정]`.
public enum AlfredRelativePathBase: Int, Sendable, Equatable {
    case cache = -1
    case data = 0
    case workflow = 1
}

public struct AlfredWriteFileOutput: Sendable, Equatable {
    /// 경로 템플릿 (`filename`). 상대 경로면 `relativePathBase` 기준.
    public var fileName: String
    /// 쓸 글 템플릿 (`filetext`)
    public var text: String
    public var mode: AlfredWriteFileMode
    public var relativePathBase: AlfredRelativePathBase
    /// 파일 이름에 UUID 를 붙인다 (`adduuid`)
    public var addsUUID: Bool
    /// 중간 폴더를 만든다 (`createintermediatefolders`)
    public var createsIntermediateFolders: Bool
    /// 글이 비어도 파일을 만든다 (`allowemptyfiles`)
    public var allowsEmptyFiles: Bool
    /// 동적 자리 표시자를 치환하지 않는다 (`ignoredynamicplaceholders`)
    public var ignoresDynamicPlaceholders: Bool

    public init(
        fileName: String = "",
        text: String = "{query}",
        mode: AlfredWriteFileMode = .overwrite,
        relativePathBase: AlfredRelativePathBase = .data,
        addsUUID: Bool = false,
        createsIntermediateFolders: Bool = false,
        allowsEmptyFiles: Bool = false,
        ignoresDynamicPlaceholders: Bool = false
    ) {
        self.fileName = fileName
        self.text = text
        self.mode = mode
        self.relativePathBase = relativePathBase
        self.addsUUID = addsUUID
        self.createsIntermediateFolders = createsIntermediateFolders
        self.allowsEmptyFiles = allowsEmptyFiles
        self.ignoresDynamicPlaceholders = ignoresDynamicPlaceholders
    }
}

public struct AlfredPlaySoundOutput: Sendable, Equatable {
    /// 시스템 소리 이름("Basso") 또는 워크플로 폴더의 파일 이름("Honk.aiff") (`soundname`)
    public var soundName: String
    /// true 면 시스템 소리 (`systemsound`)
    public var isSystemSound: Bool

    public init(soundName: String = "", isSystemSound: Bool = true) {
        self.soundName = soundName
        self.isSystemSound = isSystemSound
    }
}

/// Speak: 글을 소리 내어 읽는다 (Alfred 5)
public struct AlfredSpeakOutput: Sendable, Equatable {
    /// 읽을 글 (`text`, 템플릿). 비면 입력.
    public var text: String
    /// `[가정]` VoiceOver(시스템 말하기) 음성을 쓴다 (`usevoiceover`). 공개 표본 4개가 모두 true 라 키가 없으면 true.
    public var usesVoiceOverVoice: Bool

    public init(text: String = "", usesVoiceOverVoice: Bool = true) {
        self.text = text
        self.usesVoiceOverVoice = usesVoiceOverVoice
    }

    public var textTemplate: String { text.isEmpty ? "{query}" : text }
}

/// Dispatch Key Combo: 키 조합을 앞 앱에 보낸다
public struct AlfredDispatchKeyComboOutput: Sendable, Equatable {
    /// 한 번에 보낼 수 있는 최대 반복 수 (톡톡이 정한 안전 한도)
    public static let maxRepeatCount = 100

    /// 키 글자 또는 이름 ("v", "Space") (`keychar`)
    public var keyChar: String
    /// 가상 키 코드 (`keycode`, -1 이면 `keyChar` 를 쓴다)
    public var keyCode: Int
    /// 수정키 비트 (`keymod`, NSEvent 값)
    public var modifiers: AlfredModifiers
    /// 반복 횟수 (`count`)
    public var count: Int
    /// `[가정]` 입력 인자를 키 글자로 쓴다 (`overridewithargument`)
    public var overridesWithArgument: Bool

    public init(keyChar: String = "", keyCode: Int = -1, modifiers: AlfredModifiers = [], count: Int = 1, overridesWithArgument: Bool = false) {
        self.keyChar = keyChar
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.count = count
        self.overridesWithArgument = overridesWithArgument
    }

    public var usesKeyCode: Bool { keyCode >= 0 }

    /// 1…maxRepeatCount 로 자른 반복 수
    public var repeatCount: Int { min(max(count, 1), Self.maxRepeatCount) }
}

/// Call External Trigger: 같은(또는 다른) 워크플로의 External Trigger 를 부른다
public struct AlfredCallExternalTriggerOutput: Sendable, Equatable {
    /// 이 워크플로를 뜻하는 번들 ID 값
    public static let selfBundleID = "self"

    /// 대상 워크플로 (`workflowbundleid`, "self" = 이 워크플로)
    public var workflowBundleID: String
    /// 대상 트리거 ID (`externaltriggerid`)
    public var triggerID: String
    /// 입력을 인자로 넘긴다 (`passinputasargument`)
    public var passesInputAsArgument: Bool
    /// 지금 흐름의 변수를 모두 넘긴다 (`passvariables`)
    public var passesVariables: Bool

    public init(workflowBundleID: String = "self", triggerID: String = "", passesInputAsArgument: Bool = false, passesVariables: Bool = false) {
        self.workflowBundleID = workflowBundleID
        self.triggerID = triggerID
        self.passesInputAsArgument = passesInputAsArgument
        self.passesVariables = passesVariables
    }

    /// "self" 이거나 비어 있으면 이 워크플로
    public var targetsSelf: Bool {
        let trimmed = workflowBundleID.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed == Self.selfBundleID
    }

    public func targetBundleID(currentBundleID: String) -> String {
        targetsSelf ? currentBundleID : workflowBundleID.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - 트리거

/// External Trigger: 다른 워크플로·AppleScript·URL(`alfred://runtrigger/<번들>/<ID>/?argument=`)로 부르는 트리거
public struct AlfredExternalTrigger: Sendable, Equatable {
    /// 트리거 ID (`triggerid`)
    public var triggerID: String
    /// URL 로 부를 수 있는지 (`availableviaurlhandler`). `[가정]` 키가 없으면 false (다른 앱이 부를 수 있는 경로라 막아 둔다).
    public var isAvailableViaURLHandler: Bool

    public init(triggerID: String = "", isAvailableViaURLHandler: Bool = false) {
        self.triggerID = triggerID
        self.isAvailableViaURLHandler = isAvailableViaURLHandler
    }
}

extension AlfredWorkflow {
    /// External Trigger 객체들 (plist 순서)
    public var externalTriggers: [AlfredObject] {
        objects.filter { if case .externalTrigger = $0.config { return true } else { return false } }
    }

    /// 트리거 ID 가 정확히 같은 첫 External Trigger (대소문자 구분). 빈 ID 는 찾지 않는다.
    public func externalTrigger(id: String) -> AlfredObject? {
        guard !id.isEmpty else { return nil }
        return objects.first { object in
            if case .externalTrigger(let trigger) = object.config { return trigger.triggerID == id }
            return false
        }
    }
}
