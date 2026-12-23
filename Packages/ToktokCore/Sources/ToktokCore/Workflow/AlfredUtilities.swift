import Foundation

/// 유틸리티 객체 계산이 실패한 이유
public enum AlfredUtilityError: Error, Equatable, Sendable {
    /// Replace 의 정규식이 잘못됐다 (패턴 원문)
    case invalidRegex(String)
    /// Random 의 범위 끝이 정수가 아니다 (치환한 뒤의 글)
    case invalidNumber(String)
    /// Random 의 목록이 비었다
    case emptyWordList
    /// Expression 계산 실패
    case expression(CalculatorError)

    public var message: String {
        switch self {
        case .invalidRegex(let pattern): "정규식을 읽을 수 없습니다: \(pattern)"
        case .invalidNumber(let text): "정수가 아닙니다: \(text.isEmpty ? "(빈 값)" : text)"
        case .emptyWordList: "고를 항목이 없습니다"
        case .expression(let error): error.message
        }
    }
}

/// Split Arg 결과
public struct AlfredSplitResult: Sendable, Equatable {
    /// 다음 객체로 넘길 인자들 (변수 모드면 입력 그대로 하나)
    public var arguments: [String]
    /// 변수 모드에서 설정할 변수 (`<접두어>1`, `<접두어>2` …)
    public var variables: [String: String]

    public init(arguments: [String], variables: [String: String] = [:]) {
        self.arguments = arguments
        self.variables = variables
    }
}

/// 유틸리티 객체(Transform·Replace·Split Arg·Join Args·Random·Expression)의 순수 계산 (workflows-19).
/// 설정의 템플릿(`{query}`, `{var:x}`)은 호출자(엔진)가 먼저 치환해서 넘긴다.
public enum AlfredUtilities {
    // MARK: Transform

    /// 모르는 종류(nil)는 입력을 그대로 돌려준다. 변환은 자리 표시자 변환자(`AlfredTextModifier`)와 같다.
    public static func transform(_ text: String, kind: AlfredTransformKind?) -> String {
        guard let kind else { return text }
        return kind.modifier.apply(to: text)
    }

    public static func transform(_ text: String, with utility: AlfredTransformUtility) -> String {
        transform(text, kind: utility.kind)
    }

    // MARK: Replace

    /// - 문자열: 대소문자를 가려 모두 바꾼다.
    /// - 정규식: ICU(NSRegularExpression), 바꿀 글의 `$1` 은 캡처 그룹, `\$` 는 글자 그대로. `regexMultiline` 이면 `^`·`$` 가 줄마다.
    ///   `[가정]` 여러 줄 옵션은 줄 앵커만 바꾸고 `.` 의 줄바꿈 일치는 바꾸지 않는다.
    /// - 빈 입력: 입력이 정확히 빈 문자열일 때만 바꾼다 (공백만 있는 입력은 비지 않은 것, `[가정]`).
    /// 찾을 글이 비면 아무것도 바꾸지 않는다.
    public static func replace(_ text: String, with utility: AlfredReplaceUtility) -> Result<String, AlfredUtilityError> {
        switch utility.mode {
        case .emptyInput:
            return .success(text.isEmpty ? utility.replaceString : text)
        case .string:
            guard !utility.matchString.isEmpty else { return .success(text) }
            return .success(text.replacingOccurrences(of: utility.matchString, with: utility.replaceString))
        case .regex:
            guard !utility.matchString.isEmpty else { return .success(text) }
            var options: NSRegularExpression.Options = []
            if utility.regexCaseInsensitive { options.insert(.caseInsensitive) }
            if utility.regexMultiline { options.insert(.anchorsMatchLines) }
            guard let regex = try? NSRegularExpression(pattern: utility.matchString, options: options) else {
                return .failure(.invalidRegex(utility.matchString))
            }
            let range = NSRange(text.startIndex..., in: text)
            return .success(regex.stringByReplacingMatches(in: text, range: range, withTemplate: utility.replaceString))
        }
    }

    // MARK: Split / Join

    /// 구분자로 나눈다 (구분자가 비면 나누지 않는다). 다듬기 → 빈 조각 버리기 순서.
    /// 변수 모드는 입력을 인자로 그대로 넘기고 조각을 `<접두어>1`… 변수로 (`[가정]` 인자는 바꾸지 않는다).
    public static func split(_ text: String, with utility: AlfredSplitUtility) -> AlfredSplitResult {
        var parts = utility.delimiter.isEmpty ? [text] : text.components(separatedBy: utility.delimiter)
        if utility.trimsArguments {
            parts = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        if utility.discardsEmptyArguments {
            parts = parts.filter { !$0.isEmpty }
        }
        switch utility.output {
        case .arguments:
            return AlfredSplitResult(arguments: parts)
        case .variables:
            let pairs = parts.enumerated().map { ("\(utility.variablePrefix)\($0.offset + 1)", $0.element) }
            return AlfredSplitResult(arguments: [text], variables: Dictionary(pairs) { first, _ in first })
        }
    }

    /// 여러 인자를 구분자로 잇는다. 인자가 하나면 그대로 (도움말: "passed straight through").
    public static func join(_ arguments: [String], with utility: AlfredJoinUtility) -> String {
        arguments.joined(separator: utility.delimiter)
    }

    // MARK: Random

    /// - UUID: 버전 4, 대문자 표준 표기 (`UUID().uuidString` 과 같은 모양).
    /// - 수: `minNumber`…`maxNumber` 양 끝 포함 정수 (`[가정]` 포함 여부). 거꾸로 적으면 바꿔 읽는다. 정수로 떨어지는 소수 표기("8.0")는 받는다.
    /// - 목록: 새 줄·쉼표로 나눠 다듬고 빈 항목을 뺀 뒤 하나.
    public static func random(_ utility: AlfredRandomUtility, using generator: inout some RandomNumberGenerator) -> Result<String, AlfredUtilityError> {
        switch utility.kind {
        case .uuid:
            return .success(uuidString(using: &generator))
        case .number:
            guard let low = integer(utility.minNumber) else { return .failure(.invalidNumber(trimmed(utility.minNumber))) }
            guard let high = integer(utility.maxNumber) else { return .failure(.invalidNumber(trimmed(utility.maxNumber))) }
            return .success(String(Int.random(in: min(low, high)...max(low, high), using: &generator)))
        case .word:
            let words = utility.words
                .components(separatedBy: CharacterSet(charactersIn: ",\n\r"))
                .map(trimmed)
                .filter { !$0.isEmpty }
            guard let word = words.randomElement(using: &generator) else { return .failure(.emptyWordList) }
            return .success(word)
        }
    }

    /// 시스템 난수로
    public static func random(_ utility: AlfredRandomUtility) -> Result<String, AlfredUtilityError> {
        var generator = SystemRandomNumberGenerator()
        return random(utility, using: &generator)
    }

    // MARK: Expression

    /// 톡톡 계산기(`Calculator`)로 계산하고 복사용 표기(천 단위 구분 없음, 잡음 제거)로 돌려준다. 예: "5 * 60" → "300", "1/3" → "0.3333333333".
    public static func evaluate(_ utility: AlfredExpressionUtility) -> Result<String, AlfredUtilityError> {
        Calculator.calculate(utility.expression).map(\.plain).mapError(AlfredUtilityError.expression)
    }

    // MARK: 도우미

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 정수 또는 정수로 떨어지는 소수 표기
    private static func integer(_ text: String) -> Int? {
        let text = trimmed(text)
        if let value = Int(text) { return value }
        guard let value = Double(text), value.isFinite, value.rounded() == value, abs(value) < 1e15 else { return nil }
        return Int(value)
    }

    private static func uuidString(using generator: inout some RandomNumberGenerator) -> String {
        var bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        bytes[6] = (bytes[6] & 0x0F) | 0x40 // 버전 4
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 변형
        let uuid = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
        return uuid.uuidString
    }
}
