import Foundation

/// 스크립트 필터가 돌려준 결과 (JSON 또는 구식 XML 을 파싱한 값)
public struct ScriptFilterOutput: Sendable, Equatable {
    public var items: [ScriptFilterItem]
    /// 0.1 … 5.0 초. 입력이 그대로일 때 이 간격으로 다시 실행
    public var rerun: Double?
    /// 세션 변수: 다시 실행할 때 환경 변수로 돌려주고, 항목을 실행할 때 넘긴다
    public var variables: [String: String]
    /// 결과 캐시 시간(초) (`cache.seconds`)
    public var cacheSeconds: Double?
    /// 캐시가 있으면 먼저 보여주고 뒤에서 다시 돌려 바꾼다 (`cache.loosereload`)
    public var loosereload: Bool
    /// true 면 톡톡의 학습 정렬을 건너뛰고 스크립트 순서를 지킨다
    public var skipsKnowledge: Bool

    public init(items: [ScriptFilterItem] = [], rerun: Double? = nil, variables: [String: String] = [:], cacheSeconds: Double? = nil, loosereload: Bool = false, skipsKnowledge: Bool = false) {
        self.items = items
        self.rerun = rerun
        self.variables = variables
        self.cacheSeconds = cacheSeconds
        self.loosereload = loosereload
        self.skipsKnowledge = skipsKnowledge
    }
}

/// 결과 항목의 아이콘
public struct ScriptFilterIcon: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        /// path 는 이미지 파일 (워크플로 폴더 기준 상대 경로 가능)
        case image
        /// path 는 파일이고 그 파일의 아이콘을 쓴다
        case fileIcon = "fileicon"
        /// path 는 UTI (예: public.jpeg)
        case fileType = "filetype"
    }

    public var kind: Kind
    public var path: String

    public init(kind: Kind = .image, path: String) {
        self.kind = kind
        self.path = path
    }
}

/// 수정키를 누르고 있을 때 바뀌는 값 (`mods.cmd` 등)
public struct ScriptFilterMod: Sendable, Equatable {
    public var valid: Bool?
    public var arg: [String]?
    public var subtitle: String?
    public var icon: ScriptFilterIcon?
    /// nil 이면 항목의 variables 를 그대로, 값이 있으면 그걸로 교체 (병합 아님)
    public var variables: [String: String]?

    public init(valid: Bool? = nil, arg: [String]? = nil, subtitle: String? = nil, icon: ScriptFilterIcon? = nil, variables: [String: String]? = nil) {
        self.valid = valid
        self.arg = arg
        self.subtitle = subtitle
        self.icon = icon
        self.variables = variables
    }
}

public struct ScriptFilterItem: Sendable, Equatable {
    public var uid: String?
    public var title: String
    public var subtitle: String
    /// 배열 형태를 그대로 보존한다. 문자열 하나면 원소 하나.
    public var arg: [String]?
    public var icon: ScriptFilterIcon?
    public var valid: Bool
    /// "Alfred filters results" 매칭에 title 대신 쓸 문자열
    public var match: String?
    public var autocomplete: String?
    /// "default", "file", "file:skipcheck"
    public var type: String
    /// 키: "cmd", "alt", "ctrl", "shift", "fn", "cmd+alt" …
    public var mods: [String: ScriptFilterMod]
    public var copyText: String?
    public var largeTypeText: String?
    public var quickLookURL: String?
    public var variables: [String: String]

    public init(
        uid: String? = nil,
        title: String,
        subtitle: String = "",
        arg: [String]? = nil,
        icon: ScriptFilterIcon? = nil,
        valid: Bool = true,
        match: String? = nil,
        autocomplete: String? = nil,
        type: String = "default",
        mods: [String: ScriptFilterMod] = [:],
        copyText: String? = nil,
        largeTypeText: String? = nil,
        quickLookURL: String? = nil,
        variables: [String: String] = [:]
    ) {
        self.uid = uid
        self.title = title
        self.subtitle = subtitle
        self.arg = arg
        self.icon = icon
        self.valid = valid
        self.match = match
        self.autocomplete = autocomplete
        self.type = type
        self.mods = mods
        self.copyText = copyText
        self.largeTypeText = largeTypeText
        self.quickLookURL = quickLookURL
        self.variables = variables
    }

    /// 다음 객체의 `{query}` 가 될 문자열. 배열 인자는 탭으로 잇는다 `[가정]`.
    public var argString: String { ScriptFilterItem.join(arg) }

    public static func join(_ arg: [String]?) -> String {
        (arg ?? []).joined(separator: "\t")
    }

    public var isFile: Bool { type == "file" || type == "file:skipcheck" }

    /// 수정키를 적용한 모습. 해당 mod 가 없으면 자기 자신.
    public func applying(_ modifiers: AlfredModifiers) -> ScriptFilterItem {
        guard !modifiers.isEmpty, let mod = mods[modifiers.modsKey] else { return self }
        var item = self
        if let valid = mod.valid { item.valid = valid }
        if let arg = mod.arg { item.arg = arg }
        if let subtitle = mod.subtitle { item.subtitle = subtitle }
        if let icon = mod.icon { item.icon = icon }
        if let variables = mod.variables { item.variables = variables }
        return item
    }
}

public enum ScriptFilterParseError: Error, Equatable, LocalizedError {
    case empty
    case unrecognized(preview: String)
    case invalidJSON(String)
    case invalidXML(String)

    public var errorDescription: String? {
        switch self {
        case .empty: return "스크립트가 아무것도 출력하지 않았습니다"
        case .unrecognized(let preview): return "스크립트 출력이 JSON 도 XML 도 아닙니다: \(preview)"
        case .invalidJSON(let reason): return "JSON 을 읽을 수 없습니다: \(reason)"
        case .invalidXML(let reason): return "XML 을 읽을 수 없습니다: \(reason)"
        }
    }
}

/// 스크립트 필터 출력 파서. 앞쪽 공백을 건너뛰고 `{` 면 JSON, `<` 면 XML 로 읽는다. 순수 함수.
///
/// JSON: alfredapp.com/help/workflows/inputs/script-filter/json/ 의 형식. `arg` 는 문자열 또는 배열. `icon.type` 은 fileicon/filetype.
/// XML: 구식 `<items><item uid arg valid autocomplete type><title/><subtitle mod=/><icon type=/><arg/><text type=/><quicklookurl/><mod key=/></item></items>`.
///   `<output>` 으로 감싸면 `<variables>`/`<rerun>` 도 읽는다.
public enum ScriptFilterOutputParser {
    public static func parse(_ data: Data) throws -> ScriptFilterOutput {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw ScriptFilterParseError.unrecognized(preview: "(UTF-8 아님)")
        }
        return try parse(text)
    }

    public static func parse(_ text: String) throws -> ScriptFilterOutput {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ScriptFilterParseError.empty }
        if trimmed.hasPrefix("{") {
            return try parseJSON(Data(trimmed.utf8))
        }
        if trimmed.hasPrefix("<") {
            return try parseXML(Data(trimmed.utf8))
        }
        throw ScriptFilterParseError.unrecognized(preview: String(trimmed.prefix(80)))
    }

    // MARK: - JSON

    public static func parseJSON(_ data: Data) throws -> ScriptFilterOutput {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw ScriptFilterParseError.invalidJSON(error.localizedDescription)
        }
        guard let root = object as? [String: Any] else {
            throw ScriptFilterParseError.invalidJSON("최상위가 객체가 아닙니다")
        }
        var output = ScriptFilterOutput()
        output.items = (root["items"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map(parseItem)
        output.rerun = number(root["rerun"])
        output.variables = stringDictionary(root["variables"])
        if let cache = root["cache"] as? [String: Any] {
            output.cacheSeconds = number(cache["seconds"])
            output.loosereload = bool(cache["loosereload"]) ?? false
        }
        output.skipsKnowledge = bool(root["skipknowledge"]) ?? false
        return output
    }

    static func parseItem(_ raw: [String: Any]) -> ScriptFilterItem {
        var item = ScriptFilterItem(title: string(raw["title"]) ?? "")
        // 빈 uid 는 없는 것과 같다 (Alfred 도 빈 uid 로는 학습하지 않는다). 같은 id 로 겹쳐 사라지지 않게 nil 로 둔다.
        item.uid = string(raw["uid"]).flatMap { $0.isEmpty ? nil : $0 }
        item.subtitle = string(raw["subtitle"]) ?? ""
        item.arg = stringList(raw["arg"])
        item.icon = parseIcon(raw["icon"])
        item.valid = bool(raw["valid"]) ?? true
        item.match = string(raw["match"])
        item.autocomplete = string(raw["autocomplete"])
        item.type = string(raw["type"]) ?? "default"
        if let text = raw["text"] as? [String: Any] {
            item.copyText = string(text["copy"])
            item.largeTypeText = string(text["largetype"])
        }
        item.quickLookURL = string(raw["quicklookurl"])
        item.variables = stringDictionary(raw["variables"])
        if let mods = raw["mods"] as? [String: Any] {
            for (key, value) in mods {
                guard let modRaw = value as? [String: Any] else { continue }
                let normalizedKey = AlfredModifiers(modsKey: key)?.modsKey ?? key
                item.mods[normalizedKey] = ScriptFilterMod(
                    valid: bool(modRaw["valid"]),
                    arg: stringList(modRaw["arg"]),
                    subtitle: string(modRaw["subtitle"]),
                    icon: parseIcon(modRaw["icon"]),
                    variables: modRaw["variables"] == nil ? nil : stringDictionary(modRaw["variables"])
                )
            }
        }
        return item
    }

    static func parseIcon(_ raw: Any?) -> ScriptFilterIcon? {
        guard let dictionary = raw as? [String: Any], let path = string(dictionary["path"]), !path.isEmpty else { return nil }
        let kind = string(dictionary["type"]).flatMap(ScriptFilterIcon.Kind.init(rawValue:)) ?? .image
        return ScriptFilterIcon(kind: kind, path: path)
    }

    // JSON 값 읽기 (느슨하게: 숫자도 문자열로 받아준다)
    static func string(_ value: Any?) -> String? {
        switch value {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    static func stringList(_ value: Any?) -> [String]? {
        switch value {
        case let s as String: return [s]
        case let n as NSNumber: return [n.stringValue]
        case let list as [Any]: return list.compactMap(string)
        default: return nil
        }
    }

    static func bool(_ value: Any?) -> Bool? {
        switch value {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String:
            switch s.lowercased() {
            case "yes", "true", "1": return true
            case "no", "false", "0": return false
            default: return nil
            }
        default: return nil
        }
    }

    static func number(_ value: Any?) -> Double? {
        switch value {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    static func stringDictionary(_ value: Any?) -> [String: String] {
        guard let dictionary = value as? [String: Any] else { return [:] }
        var result: [String: String] = [:]
        for (key, raw) in dictionary {
            if let s = string(raw) { result[key] = s } else if let b = raw as? Bool { result[key] = b ? "1" : "0" }
        }
        return result
    }

    // MARK: - XML

    public static func parseXML(_ data: Data) throws -> ScriptFilterOutput {
        let delegate = XMLItemsDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            let reason = parser.parserError?.localizedDescription ?? "알 수 없는 오류"
            throw ScriptFilterParseError.invalidXML(reason)
        }
        return delegate.output
    }
}

/// 구식 XML 형식의 SAX 파서. 동기적으로만 쓴다.
private final class XMLItemsDelegate: NSObject, XMLParserDelegate {
    var output = ScriptFilterOutput()

    private var current: ScriptFilterItem?
    /// `<item>` 안에서 지금 열려 있는 원소 이름과 속성
    private var elementName: String?
    private var elementAttributes: [String: String] = [:]
    private var text = ""
    /// `<variables><variable name="x">…</variable></variables>`
    private var inVariables = false
    private var variableName: String?

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        switch elementName {
        case "item":
            var item = ScriptFilterItem(title: "")
            item.uid = attributes["uid"].flatMap { $0.isEmpty ? nil : $0 }
            if let arg = attributes["arg"] { item.arg = [arg] }
            if let valid = attributes["valid"] { item.valid = ScriptFilterOutputParser.bool(valid) ?? true }
            item.autocomplete = attributes["autocomplete"]
            item.type = attributes["type"] ?? "default"
            current = item
        case "variables":
            inVariables = true
        case "variable":
            variableName = attributes["name"]
            text = ""
        case "mod":
            // <mod key="cmd" subtitle="…" valid="yes" arg="…"/>
            if var item = current, let key = attributes["key"], let modifiers = AlfredModifiers(modsKey: key) {
                var mod = item.mods[modifiers.modsKey] ?? ScriptFilterMod()
                if let subtitle = attributes["subtitle"] { mod.subtitle = subtitle }
                if let valid = attributes["valid"] { mod.valid = ScriptFilterOutputParser.bool(valid) }
                if let arg = attributes["arg"] { mod.arg = [arg] }
                item.mods[modifiers.modsKey] = mod
                current = item
            }
            self.elementName = elementName
            elementAttributes = attributes
            text = ""
        default:
            self.elementName = elementName
            elementAttributes = attributes
            text = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "item":
            if let item = current { output.items.append(item) }
            current = nil
        case "variables":
            inVariables = false
        case "variable":
            if inVariables, let name = variableName { output.variables[name] = text }
            variableName = nil
        case "rerun":
            if current == nil { output.rerun = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        default:
            guard var item = current else { break }
            let value = text
            switch elementName {
            case "title":
                item.title = value
            case "subtitle":
                if let key = elementAttributes["mod"] {
                    // 모르는 수정키 이름이면 무시한다 (본 부제를 덮어쓰지 않는다)
                    if let modifiers = AlfredModifiers(modsKey: key) {
                        var mod = item.mods[modifiers.modsKey] ?? ScriptFilterMod()
                        mod.subtitle = value
                        item.mods[modifiers.modsKey] = mod
                    }
                } else {
                    item.subtitle = value
                }
            case "icon":
                let kind = elementAttributes["type"].flatMap(ScriptFilterIcon.Kind.init(rawValue:)) ?? .image
                let path = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty { item.icon = ScriptFilterIcon(kind: kind, path: path) }
            case "arg":
                // 원소 형태의 arg 는 속성보다 우선한다
                item.arg = [value]
            case "text":
                if elementAttributes["type"] == "largetype" { item.largeTypeText = value } else { item.copyText = value }
            case "quicklookurl":
                item.quickLookURL = value.trimmingCharacters(in: .whitespacesAndNewlines)
            case "autocomplete":
                item.autocomplete = value
            default:
                break
            }
            current = item
        }
        self.elementName = nil
        elementAttributes = [:]
        text = ""
    }
}

/// Run Script 액션의 표준 출력 해석. `{"alfredworkflow": {"arg": …, "config": {…}, "variables": {…}}}` 면 인자·설정·변수를 꺼내고,
/// 아니면 출력 문자열 자체가 인자다. JSON Configuration 유틸리티도 같은 모양이다 (`parseJSONConfiguration`, 도움말 Utilities › JSON).
public struct AlfredScriptOutput: Sendable, Equatable {
    public var arg: [String]
    public var variables: [String: String]
    /// JSON 형식이었는지
    public var wasJSON: Bool
    /// 연결된 다음 객체의 설정을 이번 실행에 한해 덮어쓸 필드 (workflows-18). 넣은 필드만 바꾼다. JSON 에 `config` 객체가 없으면 nil.
    public var config: [String: AlfredConfigValue]?
    /// JSON 에 `arg` 가 있었는지. 도움말: "arg 를 빼면 query 가 지워진다" → 이때 `arg` 는 [] 이고 다음 객체의 `{query}` 는 빈 문자열.
    /// `null`·객체처럼 문자열(목록)로 읽을 수 없는 값도 없는 것으로 본다. 일반 텍스트 출력은 늘 true.
    public var hasArg: Bool

    public init(arg: [String], variables: [String: String] = [:], wasJSON: Bool = false, config: [String: AlfredConfigValue]? = nil, hasArg: Bool = true) {
        self.arg = arg
        self.variables = variables
        self.wasJSON = wasJSON
        self.config = config
        self.hasArg = hasArg
    }

    public var argString: String { arg.joined(separator: "\t") }

    /// 끝의 줄바꿈 하나(또는 여러 개)는 떼어낸다. 그 밖의 공백은 그대로 (Alfred 는 출력을 손대지 않는다).
    /// `alfredworkflow` 객체가 아닌 JSON·깨진 JSON 은 그냥 문자열로 넘긴다.
    public static func parse(_ stdout: String) -> AlfredScriptOutput {
        // "\r\n" 은 Swift 에서 Character 하나라 정규식 \n 으로 잡히지 않는다. 스칼라 단위로 뗀다.
        var scalars = stdout.unicodeScalars
        while let last = scalars.last, last == "\n" || last == "\r" { scalars.removeLast() }
        let trimmedTrailing = String(scalars)
        let trimmed = trimmedTrailing.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"), let output = try? parseJSONConfiguration(trimmed) {
            return output
        }
        return AlfredScriptOutput(arg: [trimmedTrailing], wasJSON: false)
    }

    /// JSON Configuration 유틸리티의 JSON (엔진이 `{query}`·`{var:}` 를 치환한 뒤) → 인자·설정·변수.
    /// 깨진 JSON 이면 `.invalidJSON`, 최상위가 `{"alfredworkflow": {…}}` 가 아니면 `.missingAlfredWorkflow`.
    public static func parseJSONConfiguration(_ json: String) throws(AlfredJSONConfigurationError) -> AlfredScriptOutput {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: Data(json.utf8))
        } catch {
            let reason = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
            throw .invalidJSON(reason)
        }
        guard let object = root as? [String: Any], let inner = object["alfredworkflow"] as? [String: Any] else {
            throw .missingAlfredWorkflow
        }
        let arg = ScriptFilterOutputParser.stringList(inner["arg"])
        return AlfredScriptOutput(
            arg: arg ?? [],
            variables: ScriptFilterOutputParser.stringDictionary(inner["variables"]),
            wasJSON: true,
            config: (inner["config"] as? [String: Any]).map(AlfredConfigValue.dictionary(foundation:)),
            hasArg: arg != nil
        )
    }

    /// JSON 문자열 값 안에 끼울 글 이스케이프 (`"`, `\`, 제어 문자). 엔진이 JSON Configuration 의 `{query}`·`{var:}` 를
    /// 치환할 때 `queryTransform`/`variableTransform` 으로 쓰면 따옴표·줄바꿈이 든 입력에도 JSON 이 깨지지 않는다.
    /// `[가정]` Alfred 가 이렇게 하는지는 도움말에 없다. 값을 JSON 조각 그대로 끼우는 워크플로라면 쓰지 않는다.
    public static func escapeForJSONString(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case _ where scalar.value < 0x20: result += String(format: "\\u%04X", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

/// JSON Configuration 유틸리티의 JSON 을 읽지 못한 까닭
public enum AlfredJSONConfigurationError: Error, Equatable, LocalizedError {
    /// JSON 문법 오류 (빈 글 포함). 값은 JSONSerialization 이 준 설명.
    case invalidJSON(String)
    /// 최상위가 `{"alfredworkflow": {…}}` 객체가 아니다
    case missingAlfredWorkflow

    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let reason): return "JSON 설정을 읽을 수 없습니다: \(reason)"
        case .missingAlfredWorkflow: return "JSON 설정은 {\"alfredworkflow\": {…}} 객체여야 합니다"
        }
    }
}
