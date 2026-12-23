import Foundation

// 자리 표시자 하나(중괄호 안쪽)를 읽어 구조로 만든다. 값은 만들지 않는다 (평가는 SnippetPlaceholderEvaluator).
//
// 모양: 이름 [날짜 연산…] [:인자] [.수식어…]
// - 이름은 ASCII 글자만, 대소문자 무시.
// - 수식어는 끝에서부터 `.이름` 이 아는 수식어일 때만 떼어 낸다. 그래서 `{date:yyyy.MM.dd}` 의 점은 형식으로 남는다.
// - 중괄호 안에 `{` 나 줄바꿈이 있으면 자리 표시자가 아니다 (코드·JSON 의 중괄호를 건드리지 않게).

/// 중괄호 안을 읽은 결과
struct SnippetPlaceholderSyntax: Equatable {
    enum Kind: Equatable {
        case date(SnippetDateKind, offsets: [SnippetDateOffset], format: SnippetDateFormat?)
        case clipboard(index: Int)
        case cursor
        case random(SnippetRandomChoice)
        case snippet(keyword: String)
    }

    var kind: Kind
    var modifiers: [SnippetTextModifier]
}

/// 날짜 계열 자리 표시자 이름
enum SnippetDateKind: String, CaseIterable {
    case date, time, datetime, isodate, isotime, isodatetime

    var showsDate: Bool { self != .time && self != .isotime }
    var showsTime: Bool { self != .date && self != .isodate }
    /// ISO 계열은 로캘을 en_US_POSIX 로 고정한다
    var isISO: Bool { rawValue.hasPrefix("iso") }

    /// 형식을 적지 않았을 때. date/time/datetime 은 톡톡 기존 기본값, iso 는 RFC 3339 모양.
    var defaultPattern: String {
        switch self {
        case .date, .isodate: "yyyy-MM-dd"
        case .time: "HH:mm"
        case .datetime: "yyyy-MM-dd HH:mm"
        case .isotime: "HH:mm:ss"
        case .isodatetime: "yyyy-MM-dd'T'HH:mm:ssXXX"
        }
    }
}

/// 날짜 연산 한 항 (예: `-10m` → .minute, -10)
struct SnippetDateOffset: Equatable {
    var component: Calendar.Component
    var amount: Int
}

enum SnippetDateStyle: String, CaseIterable {
    case short, medium, long, full

    var formatterStyle: DateFormatter.Style {
        switch self {
        case .short: .short
        case .medium: .medium
        case .long: .long
        case .full: .full
        }
    }
}

enum SnippetDateFormat: Equatable {
    case style(SnippetDateStyle)
    /// Unicode 날짜 패턴 (DateFormatter.dateFormat)
    case pattern(String)
}

enum SnippetRandomChoice: Equatable {
    case uuid
    case integer(ClosedRange<Int>)
    case item([String])
}

enum SnippetPlaceholderParser {
    /// 날짜 연산 한 항의 최대 크기 (터무니없는 값으로 Calendar 가 헤매지 않게)
    static let maxOffsetAmount = 1_000_000

    static func parse(_ body: Substring) -> SnippetPlaceholderSyntax? {
        guard !body.isEmpty, !body.contains("{"), !body.contains(where: \.isNewline) else { return nil }
        let (core, modifiers) = splitModifiers(body)
        let nameEnd = core.firstIndex { !($0.isASCII && $0.isLetter) } ?? core.endIndex
        let name = core[..<nameEnd].lowercased()
        guard let kind = parseKind(name: name, rest: core[nameEnd...]) else { return nil }
        if kind == .cursor, !modifiers.isEmpty { return nil }
        return SnippetPlaceholderSyntax(kind: kind, modifiers: modifiers)
    }

    // MARK: - 수식어

    /// 끝에서부터 아는 수식어를 떼어 낸다. 남은 앞부분과 적힌 순서대로의 수식어.
    private static func splitModifiers(_ body: Substring) -> (core: Substring, modifiers: [SnippetTextModifier]) {
        var core = body
        var reversedModifiers: [SnippetTextModifier] = []
        while let dot = core.lastIndex(of: "."),
              let modifier = SnippetTextModifier(name: core[core.index(after: dot)...]) {
            reversedModifiers.append(modifier)
            core = core[..<dot]
        }
        return (core, reversedModifiers.reversed())
    }

    // MARK: - 이름별

    private static func parseKind(name: String, rest: Substring) -> SnippetPlaceholderSyntax.Kind? {
        switch name {
        case "cursor": return rest.isEmpty ? .cursor : nil
        case "clipboard": return parseClipboard(rest)
        case "random": return argument(of: rest).flatMap(parseRandom)
        case "snippet": return argument(of: rest).flatMap(parseSnippet)
        default:
            guard let dateKind = SnippetDateKind(rawValue: name) else { return nil }
            return parseDate(dateKind, rest: rest)
        }
    }

    /// `:인자` 의 인자. 콜론으로 시작하지 않거나 인자가 비면 nil.
    private static func argument(of rest: Substring) -> Substring? {
        guard rest.first == ":" else { return nil }
        let value = rest.dropFirst()
        return value.isEmpty ? nil : value
    }

    private static func parseClipboard(_ rest: Substring) -> SnippetPlaceholderSyntax.Kind? {
        if rest.isEmpty { return .clipboard(index: 0) }
        guard let digits = argument(of: rest), digits.allSatisfy(isASCIIDigit), let index = Int(digits) else { return nil }
        return .clipboard(index: index)
    }

    private static func parseRandom(_ argument: Substring) -> SnippetPlaceholderSyntax.Kind? {
        if argument.lowercased() == "uuid" { return .random(.uuid) }
        if let range = integerRange(argument) { return .random(.integer(range)) }
        guard argument.contains(",") else { return nil }
        let items = argument.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return .random(.item(items))
    }

    /// `아래..위` (양 끝 포함, 정수). 아래 > 위 이거나 개수가 Int 를 넘으면 nil.
    private static func integerRange(_ argument: Substring) -> ClosedRange<Int>? {
        guard let separator = argument.range(of: "..") else { return nil }
        let lowerText = argument[..<separator.lowerBound].trimmingCharacters(in: .whitespaces)
        let upperText = argument[separator.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let lower = Int(lowerText), let upper = Int(upperText), lower <= upper else { return nil }
        let (span, overflow) = upper.subtractingReportingOverflow(lower)
        guard !overflow, span < Int.max else { return nil }
        return lower...upper
    }

    private static func parseSnippet(_ argument: Substring) -> SnippetPlaceholderSyntax.Kind? {
        let keyword = argument.trimmingCharacters(in: .whitespaces)
        return keyword.isEmpty ? nil : .snippet(keyword: keyword)
    }

    // MARK: - 날짜

    /// 이름 뒤: 연산 항들, 그다음 선택적인 `:형식`
    private static func parseDate(_ kind: SnippetDateKind, rest: Substring) -> SnippetPlaceholderSyntax.Kind? {
        let colon = rest.firstIndex(of: ":")
        guard let offsets = parseOffsets(rest[..<(colon ?? rest.endIndex)]) else { return nil }
        guard let colon else { return .date(kind, offsets: offsets, format: nil) }
        guard let format = parseFormat(rest[rest.index(after: colon)...]) else { return nil }
        return .date(kind, offsets: offsets, format: format)
    }

    private static func parseFormat(_ text: Substring) -> SnippetDateFormat? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let style = SnippetDateStyle(rawValue: trimmed.lowercased()) { return .style(style) }
        return .pattern(String(text))
    }

    /// 공백으로(또는 붙여서) 이어진 `±숫자단위` 항들. 비어 있으면 [], 하나라도 틀리면 nil.
    private static func parseOffsets(_ text: Substring) -> [SnippetDateOffset]? {
        var offsets: [SnippetDateOffset] = []
        var remaining = text
        while let start = remaining.firstIndex(where: { !$0.isWhitespace }) {
            guard let parsed = parseOffset(remaining, from: start) else { return nil }
            offsets.append(parsed.offset)
            remaining = remaining[parsed.end...]
        }
        return offsets
    }

    private static func parseOffset(_ text: Substring, from start: Substring.Index) -> (offset: SnippetDateOffset, end: Substring.Index)? {
        let sign: Int
        switch text[start] {
        case "+": sign = 1
        case "-": sign = -1
        default: return nil
        }
        let digitsStart = text.index(after: start)
        let digitsEnd = text[digitsStart...].firstIndex { !isASCIIDigit($0) } ?? text.endIndex
        guard digitsStart < digitsEnd, digitsEnd < text.endIndex,
              let amount = Int(text[digitsStart..<digitsEnd]), amount <= maxOffsetAmount,
              let component = component(forUnit: text[digitsEnd]) else { return nil }
        return (SnippetDateOffset(component: component, amount: sign * amount), text.index(after: digitsEnd))
    }

    /// 단위 글자: Y 년, M 달(대문자만), D 일, h 시, m 분(소문자만), s 초. M/m 말고는 대소문자 무시.
    private static func component(forUnit unit: Character) -> Calendar.Component? {
        switch unit {
        case "Y", "y": .year
        case "M": .month
        case "D", "d": .day
        case "h", "H": .hour
        case "m": .minute
        case "s", "S": .second
        default: nil
        }
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }
}
