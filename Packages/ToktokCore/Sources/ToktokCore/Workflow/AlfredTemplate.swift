import Foundation

/// `{query}` 를 스크립트 본문에 끼워 넣을 때 적용하는 이스케이프 (`escaping` 비트). 켜진 종류의 글자 앞에 `\` 를 붙인다.
/// 비트 값: spaces 1, backquotes 2, double quotes 4, brackets 8, semicolons 16, dollars 32, backslashes 64 (alpaca 상수표).
public struct AlfredEscaping: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let spaces = AlfredEscaping(rawValue: 1)
    public static let backquotes = AlfredEscaping(rawValue: 2)
    public static let doubleQuotes = AlfredEscaping(rawValue: 4)
    public static let brackets = AlfredEscaping(rawValue: 8)
    public static let semicolons = AlfredEscaping(rawValue: 16)
    public static let dollars = AlfredEscaping(rawValue: 32)
    public static let backslashes = AlfredEscaping(rawValue: 64)

    public static let all: AlfredEscaping = [.spaces, .backquotes, .doubleQuotes, .brackets, .semicolons, .dollars, .backslashes]
    /// Alfred 가 새 스크립트 필터에 주는 기본값 (102): 큰따옴표 안의 `"{query}"` 에 맞는 조합
    public static let alfredDefault: AlfredEscaping = [.backquotes, .doubleQuotes, .dollars, .backslashes]

    /// 켜진 종류의 글자 앞에 백슬래시를 붙인다. 백슬래시 자체는 먼저 처리되므로 두 번 붙지 않는다.
    public func escape(_ text: String) -> String {
        guard !isEmpty else { return text }
        var result = ""
        result.reserveCapacity(text.utf8.count + 8)
        for character in text {
            if needsEscape(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    private func needsEscape(_ character: Character) -> Bool {
        switch character {
        case "\\": return contains(.backslashes)
        case " ": return contains(.spaces)
        case "`": return contains(.backquotes)
        case "\"": return contains(.doubleQuotes)
        case "(", ")", "[", "]", "{", "}": return contains(.brackets)
        case ";": return contains(.semicolons)
        case "$": return contains(.dollars)
        default: return false
        }
    }
}

/// Alfred 객체 설정 문자열의 자리 표시자 치환. 순수 함수.
///
/// - `{query}`: 입력 인자. `queryTransform` 으로 이스케이프·퍼센트 인코딩을 끼울 수 있다.
/// - `{var:name}`: 변수. 없으면 빈 문자열 (Alfred 와 같다). `variableTransform` 으로 인코딩.
/// - 둘 다 변환자를 붙일 수 있다 (`{query.lowercase}`, `{var:name.trim.uppercase}`, `AlfredTextModifier`). 변환자를 먼저, transform 을 나중에 적용한다.
/// - `{clipboard}`, `{date}`, `{random:UUID}` 같은 동적 자리 표시자는 `dynamic` 훅이 값을 주면 치환하고, 아니면 원문을 남긴다.
///   표준 훅은 `AlfredPlaceholders.resolve` (workflows-13).
/// - 그 밖의 `{…}` 는 건드리지 않는다 (bash 의 `${x}` 처럼 스크립트 문법일 수 있다).
public enum AlfredTemplate {
    public static func substitute(
        _ template: String,
        query: String,
        variables: [String: String] = [:],
        queryTransform: (String) -> String = { $0 },
        variableTransform: (String) -> String = { $0 },
        dynamic: (String) -> String? = { _ in nil }
    ) -> String {
        guard template.contains("{") else { return template }
        var result = ""
        result.reserveCapacity(template.utf8.count + query.utf8.count)
        var index = template.startIndex
        while index < template.endIndex {
            let character = template[index]
            guard character == "{", let close = template[index...].firstIndex(of: "}") else {
                result.append(character)
                index = template.index(after: index)
                continue
            }
            let name = String(template[template.index(after: index)..<close])
            if let replacement = value(for: name, query: query, variables: variables, queryTransform: queryTransform, variableTransform: variableTransform, dynamic: dynamic) {
                result += replacement
                index = template.index(after: close)
            } else {
                result.append(character)
                index = template.index(after: index)
            }
        }
        return result
    }

    private static func value(
        for name: String,
        query: String,
        variables: [String: String],
        queryTransform: (String) -> String,
        variableTransform: (String) -> String,
        dynamic: (String) -> String?
    ) -> String? {
        let (base, modifiers) = AlfredTextModifier.split(name)
        if base == "query" { return queryTransform(AlfredTextModifier.apply(modifiers, to: query)) }
        if base.hasPrefix("var:") {
            let key = String(base.dropFirst(4))
            return variableTransform(AlfredTextModifier.apply(modifiers, to: variables[key] ?? ""))
        }
        return dynamic(name)
    }

    /// 템플릿에 `{query}` 가 들어 있는지 (`{query.lowercase}` 처럼 변환자가 붙은 것도)
    public static func usesQuery(_ template: String) -> Bool {
        var search = template[...]
        while let open = search.range(of: "{query") {
            guard let close = search[open.lowerBound...].firstIndex(of: "}") else { return false }
            let name = String(search[search.index(after: open.lowerBound)..<close])
            if AlfredTextModifier.split(name).base == "query" { return true }
            search = search[open.upperBound...]
        }
        return false
    }

    /// 템플릿에서 참조하는 변수 이름들 (등장 순, 중복 제거, 변환자는 뗀다)
    public static func referencedVariables(in template: String) -> [String] {
        var names: [String] = []
        var search = template[...]
        while let open = search.range(of: "{var:") {
            guard let close = search[open.upperBound...].firstIndex(of: "}") else { break }
            let name = AlfredTextModifier.split(String(search[open.upperBound..<close])).base
            if !names.contains(name) { names.append(name) }
            search = search[search.index(after: close)...]
        }
        return names
    }
}

/// Alfred 의 "Open URL" 인코딩: RFC 3986 비예약 문자 외는 모두 퍼센트 인코딩. 공백은 `spaces` 설정대로(기본 %20, "+" 선택 가능).
public enum AlfredURLEncoding {
    public static func encode(_ text: String, spaces: String = "") -> String {
        let encoded = WebSearchEngine.percentEncode(text)
        guard !spaces.isEmpty else { return encoded }
        return encoded.replacingOccurrences(of: "%20", with: spaces)
    }
}
