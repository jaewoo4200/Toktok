import Foundation

/// 삼각함수 각도 단위
public enum AngleUnit: String, Codable, Sendable, CaseIterable {
    case radians
    case degrees

    /// 설정과 결과 줄에 보이는 이름
    public var displayName: String {
        switch self {
        case .radians: "라디안"
        case .degrees: "도"
        }
    }

    /// 다른 쪽 단위
    public var opposite: AngleUnit {
        switch self {
        case .radians: .degrees
        case .degrees: .radians
        }
    }
}

/// 계산 실패 이유. 구문 오류(파싱 단계)와 값 오류(계산 단계)로 나뉜다.
///
/// - 구문: `empty`, `unexpectedCharacter`, `unexpectedEnd`, `unexpectedToken`, `unbalancedParentheses`,
///   `unknownFunction`, `unknownIdentifier`, `wrongArgumentCount`
/// - 계산: `divisionByZero`, `notFinite`
///
/// 입력 길이(500자)·중첩 깊이(100) 제한을 넘으면 `unexpectedToken("…")` 로 알린다.
public enum CalculatorError: Error, Equatable, Sendable {
    case empty
    case unexpectedCharacter(String)
    case unexpectedEnd
    case unexpectedToken(String)
    case unbalancedParentheses
    case unknownFunction(String)
    case unknownIdentifier(String)
    case wrongArgumentCount(function: String, got: Int)
    case divisionByZero
    /// 결과가 무한대/NaN (정의역 밖 포함, 예: sqrt(-1), ln(0), 171!)
    case notFinite

    /// 사용자에게 보여줄 한국어 설명 (예: "0으로 나눌 수 없습니다", "알 수 없는 함수: foo")
    public var message: String {
        switch self {
        case .empty: "계산할 식을 입력하세요"
        case .unexpectedCharacter(let character): "쓸 수 없는 문자: \(character)"
        case .unexpectedEnd: "식이 끝나지 않았습니다"
        case .unexpectedToken(let token) where token == Calculator.limitToken: "식이 너무 길거나 복잡합니다"
        case .unexpectedToken(let token): "이 자리에 올 수 없습니다: \(token)"
        case .unbalancedParentheses: "괄호 짝이 맞지 않습니다"
        case .unknownFunction(let name): "알 수 없는 함수: \(name)"
        case .unknownIdentifier(let name): "알 수 없는 이름: \(name)"
        case .wrongArgumentCount(let function, let got): "\(function) 함수에 인수 \(got)개는 맞지 않습니다"
        case .divisionByZero: "0으로 나눌 수 없습니다"
        case .notFinite: "결과가 정의되지 않거나 너무 큽니다"
        }
    }
}

/// 계산 결과와 두 가지 표시 문자열
public struct CalculationResult: Sendable, Equatable {
    public var value: Double
    /// 표시용: 천 단위 구분 (예: "1,234,567.89"). 아주 크거나 작으면 지수 표기 (예: "1.5e+20", "1e-12").
    public var formatted: String
    /// 복사용: 구분 기호 없는 같은 값 (예: "1234567.89")
    public var plain: String

    public init(value: Double, formatted: String, plain: String) {
        self.value = value
        self.formatted = formatted
        self.plain = plain
    }
}

/// 수식 계산기 (SPEC F-12). 직접 만든 렉서 + 우선순위 상승 파서 + 후위식(RPN) 계산기. 순수 함수.
///
/// 파서는 구문 트리 대신 후위식 명령 배열을 바로 만들고, 계산은 반복문으로 돈다.
/// 디버그 빌드에서도 512KB 스택(동시성 작업 스레드)으로 중첩 100단계를 버티도록 재귀를 최소로 둔다.
///
/// 문법 (토큰 사이 공백 무시, 이름은 대소문자 무시. 통화 기호(유니코드 Sc: `$ £ € ¥ ₩` 등)와 수 바로 뒤의 "원"도 공백처럼 무시한다 —
/// 웹·표에서 붙여 넣은 `$1,200*3`, `₩5,000+3,000원` 을 그대로 계산한다):
/// - 수: `42`, `3.14`, `.5`, `5.`, `1e3`, `1.5E-3`, `2e+4`, 16진수 `0x1F`. `e` 뒤에 (부호와) 숫자가 와야 지수다 (`2e` = 2×e).
///   수 안의 `,` 는 바로 뒤가 숫자 세 자리 + 숫자 아닌 것(또는 끝)이면 천 단위 구분으로 읽는다 (`1,234,567*2` = 2469134).
///   함수 호출 괄호 안에서는 인수 구분일 수 있어(`max(1,234)` = 234), 인수가 하나뿐인 함수(`sqrt(1,024)`)이거나 묶음이
///   0 으로 시작할 때(`log(1,000)`)만 천 단위 구분이다.
/// - 전각 문자(`１＋２`)는 반각으로, 닮은꼴 기호(`–` `−` 빼기, `∗` `×` `·` 곱하기, `º` `˚` 도)는 같은 뜻으로 읽는다.
///   식 끝의 `=` 하나는 무시한다 (`2+2=`).
/// - 우선순위 (낮음 → 높음): `+ -` < `* / % mod x`·암시적 곱셈 < 단항 `+ -` < `^ **`·위첨자 `² ³ ⁻¹`(오른쪽 결합) < 후위 `! %`·각도 단위
///   따라서 `-2^2` = -4, `2^-2` = 0.25, `2^3!` = 64.
/// - `x` 는 두 피연산자 사이에서만 곱셈이다 (`3x4`, `(1+2)x3`, `2xpi`). `exp`·`max` 같은 이름 안의 x 는 아니다.
/// - `%`: 바로 뒤에 피연산자(수, `(`, 이름)가 오면 나머지, 아니면 후위 퍼센트(÷100).
///   `a + b%` = a + a×b/100, `a - b%` = a - a×b/100 (오른쪽 피연산자가 괄호 없는 퍼센트 항일 때만).
/// - 나머지(`%`, `mod`)는 제수와 부호가 같은 floored 나머지다 (`-7 mod 3` = 2).
/// - 암시적 곱셈: 수·`)`·상수·후위 연산자 뒤에 `(`, 이름이 오거나, `)` 뒤에 수가 올 때 (`2(3+4)`, `2pi`, `(2)3`).
/// - 상수 `pi π e tau τ`, 함수 sqrt(√) cbrt(∛) abs sin cos tan cot sec csc asin(arcsin) acos(arccos) atan(arctan) sinh cosh tanh
///   ln log(x[, 밑]) log2 log10(lg) exp floor ceil round trunc min max pow, 역쌍곡함수 asinh acosh atanh, 짝수 쪽 반올림 rint·near (2.5 → 2),
///   각도 변환 dtor(도 → 라디안)·rtod(라디안 → 도).
/// - 괄호 없이 `sqrt 16` 처럼 쓰면 바로 뒤 단항 수준 피연산자 하나에 적용한다 (`sqrt 16 + 9` = 13, `sin 45 * 2` = 2 sin 45).
///   곱셈 기호 없이 붙은 상수·괄호는 인수에 들어가고(`sin 2pi` = sin(2π)), 삼각함수의 π 분수도 한 각도다 (`sin pi/2` = 1).
/// - 각도: 단위가 없는 수는 `angleUnit`(도 또는 라디안)으로 본다 (`sin 45`). 단위를 붙이면(`45°`, `45도`, `45 deg`, `1.5 rad`, `1.5 라디안`)
///   설정과 무관하게 그 단위이고, π·τ 가 곱해진 각도(`pi/2`, `2pi`, `45*pi/180`)는 도 모드에서도 라디안이다. 역삼각함수의 결과와
///   단위를 붙인 값만 남은 결과(`30° + 15°`)는 설정 단위로 보인다. `dtor`·`rtod` 의 결과는 자기 단위를 기억한다 (`sin dtor 45`).
///   자세한 규칙은 `Calculator.Angle` (CalculatorEvaluator.swift).
public enum Calculator {
    /// 입력 최대 길이 (앞뒤 공백을 뺀 유니코드 스칼라 수)
    static let maxInputLength = 500
    /// 최대 중첩 깊이 (괄호, 단항 부호, 거듭제곱 지수, 괄호 없는 함수 인수를 모두 한 단계로 센다)
    static let maxDepth = 100
    /// 길이·깊이 제한을 넘었을 때 `unexpectedToken` 에 담는 값
    static let limitToken = "…"

    /// 수식을 계산한다. 결과가 -0 이면 0 으로 돌려준다.
    public static func evaluate(_ expression: String, angleUnit: AngleUnit = .radians) -> Result<Double, CalculatorError> {
        do throws(CalculatorError) {
            let program = try parseProgram(expression)
            let value = try Evaluator(angleUnit: angleUnit).run(program)
            return .success(value == 0 ? 0 : value)
        } catch {
            return .failure(error)
        }
    }

    /// 계산하고 표시용(천 단위 구분)·복사용(구분 없음) 문자열을 함께 만든다.
    public static func calculate(_ expression: String, angleUnit: AngleUnit = .radians) -> Result<CalculationResult, CalculatorError> {
        evaluate(expression, angleUnit: angleUnit).map { value in
            CalculationResult(value: value, formatted: format(value, grouping: true), plain: format(value, grouping: false))
        }
    }

    /// 키워드 없이(기본 검색 모드에서) 계산 결과 줄을 띄울 만한 입력인지.
    ///
    /// 모두 만족해야 true:
    /// 1. 구문 분석에 성공한다 (0으로 나누기 같은 계산 오류는 상관없다).
    /// 2. 실제 연산이 하나 이상 있다: 이항 연산자(나머지·`mod`·`x` 포함), 암시적 곱셈, 함수 호출, 후위 `! % °`.
    ///    수 하나, 부호 붙은 수(`-5`), 괄호 친 수(`(5)`), 상수 하나(`pi`)는 아니다.
    /// 3. 전화번호·날짜·버전처럼 보이지 않는다:
    ///    숫자·`-`·공백만으로 된 글에서 첫 수가 0으로 시작하는 두 자리 이상 (`010-1234`, `02-123`), 또는 공백 없이 `-` 가 2개 이상이면서
    ///    날짜 모양(`2026-10-21`)이거나 모든 묶음이 세 자리 이상(`123-456-7890`). `10-3-2`, `10 - 3 - 2` 는 계산한다.
    ///    숫자·`/` 만으로 된 글에서 `/` 가 2개 이상 (`10/21/2026`), 숫자·`.` 만으로 된 글에서 `.` 가 2개 이상 (`1.2.3`).
    public static func isLikelyExpression(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var normalized = ""
        normalized.unicodeScalars.append(contentsOf: normalizedScalars(trimmed))
        guard !trimmed.isEmpty, !looksLikeDigitSequence(normalized) else { return false }
        guard let program = try? parseProgram(trimmed) else { return false }
        return program.hasOperation
    }

    /// 함수 이름에 수를 바로 붙인 한 낱말인지 (`exp1`, `log2023`, `round1`, `sin45`): 영문자 다음에 숫자·`.` 만 온다.
    /// 수식으로 계산되지만 파일·폴더 이름일 수도 있어, 계산 줄을 띄우되 파일 검색은 그대로 돌린다 (`SearchPolicy.skipsFileSearch`).
    public static func isSingleWordExpression(_ text: String) -> Bool {
        let scalars = text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars
        let digits = scalars.drop(while: \.isASCIILetter)
        return digits.count < scalars.count && !digits.isEmpty && digits.allSatisfy { $0.isASCIIDigit || $0 == "." }
    }

    /// 계산하는 식 그대로의 글: 앞뒤 공백과, 붙여 넣은 `2+2=` 의 끝 `=` 하나를 뗀다 (`=` 만 있는 글은 그대로 두어 쓸 수 없는 문자로 알린다).
    /// 결과 줄이 "2+2 = 4" 로 보이게 표시에도 쓴다.
    public static func trimmedExpression(_ expression: String) -> String {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 1, let last = trimmed.last, last == "=" || last == "\u{FF1D}" else { return trimmed }
        return String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 내부

    /// 공백 제거 → 길이 제한 → 토큰 → 후위식 프로그램
    fileprivate static func parseProgram(_ expression: String) throws(CalculatorError) -> Program {
        let trimmed = trimmedExpression(expression)
        guard !trimmed.isEmpty else { throw .empty }
        guard trimmed.unicodeScalars.count <= maxInputLength else { throw .unexpectedToken(limitToken) }
        var lexer = Lexer(trimmed)
        var parser = Parser(tokens: try lexer.tokenize())
        return try parser.parse()
    }

    /// 렉서가 읽는 글: 전각 ASCII(`１＋２`, `（`, `，`)는 반각으로, 닮은꼴 빼기 기호(U+2212, macOS 가 `-` 를 바꿔 놓는 en dash U+2013)는 `-` 로.
    /// 전화번호·날짜 가드(`looksLikeDigitSequence`)도 같은 글을 본다 — 그러지 않으면 `010–1234–5678` 이 수식이 된다.
    /// 위첨자(`²`)까지 숫자로 바꾸는 NFKC 는 쓰지 않는다 (`2²` 가 22 가 된다).
    fileprivate static func normalizedScalars(_ text: String) -> [Unicode.Scalar] {
        text.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0xFF01...0xFF5E: Unicode.Scalar(scalar.value - 0xFEE0) ?? scalar
            case 0x2212, 0x2013: "-"
            default: scalar
            }
        }
    }

    /// 전화번호·날짜·버전 번호처럼 보이는 숫자 나열인지 (isLikelyExpression 규칙 3)
    private static func looksLikeDigitSequence(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        func consists(of allowed: Set<Unicode.Scalar>) -> Bool {
            scalars.allSatisfy { $0.isASCIIDigit || allowed.contains($0) }
        }
        func count(_ scalar: Unicode.Scalar) -> Int { scalars.filter { $0 == scalar }.count }

        if consists(of: ["-", " "]) {
            let groups = text.split(whereSeparator: { $0 == "-" || $0 == " " })
            if let first = groups.first, first.count >= 2, first.hasPrefix("0") { return true }
            if count("-") >= 2, count(" ") == 0 {
                let lengths = groups.map(\.count)
                // 날짜 (2026-10-21) 와 0 으로 시작하지 않는 전화번호 (123-456-7890)
                if lengths.count == 3, lengths[0] == 4, lengths.dropFirst().allSatisfy({ (1...2).contains($0) }) { return true }
                if lengths.allSatisfy({ $0 >= 3 }) { return true }
            }
        }
        if consists(of: ["/"]), count("/") >= 2 { return true }
        if consists(of: ["."]), count(".") >= 2 { return true }
        return false
    }
}

// MARK: - 이름표

// MARK: - 파서와 계산 단계가 함께 쓰는 형 (계산 단계는 CalculatorEvaluator.swift)

extension Calculator {
    /// 지원하는 함수. rawValue 가 입력 이름(소문자)이다.
    enum MathFunction: String {
        case sqrt, cbrt, abs
        case sin, cos, tan, cot, sec, csc, asin, acos, atan, sinh, cosh, tanh, asinh, acosh, atanh
        case ln, log, log2, log10, exp
        case floor, ceil, round, trunc, rint, near
        case dtor, rtod
        case min, max, pow

        /// 인수 개수 범위. log 는 밑을 선택 인수로 받는다.
        var arity: ClosedRange<Int> {
            switch self {
            case .log: 1...2
            case .min, .max: 1...Int.max
            case .pow: 2...2
            default: 1...1
            }
        }

        /// 각도를 받는 삼각함수인지 (괄호 없는 `sin pi/2` 의 π 분수를 한 각도로 읽는 데 쓴다)
        var takesAngle: Bool {
            switch self {
            case .sin, .cos, .tan, .cot, .sec, .csc: true
            default: false
            }
        }
    }

    enum BinaryOperator {
        case add, subtract, multiply, divide, modulo, power
    }

    /// 후위식 명령. 값 스택에서 꺼내고 결과를 다시 넣는다.
    enum Instruction {
        case push(Double)
        /// π·τ: 라디안으로 적은 수라는 것을 기억한다 (`sin(pi/2)` 는 도 모드에서도 1)
        case pushRadians(Double)
        case negate
        /// 후위 퍼센트 (÷100)
        case percent
        case factorial
        /// 후위 각도 단위 (`°`·`도`·`deg`, `rad`·`라디안`)
        case angleMark(AngleUnit)
        case binary(BinaryOperator)
        /// `a ± b%` = a ± a×b/100. 스택: a, b
        case percentOf(add: Bool)
        case call(MathFunction, argumentCount: Int)
    }

    struct Program {
        var instructions: [Instruction]
        /// 실제 연산(이항, 암시적 곱셈, 함수, 후위 연산)이 있는지. 수·상수·부호·괄호만 있으면 false.
        var hasOperation: Bool
    }
}

private typealias MathFunction = Calculator.MathFunction
private typealias BinaryOperator = Calculator.BinaryOperator
private typealias Instruction = Calculator.Instruction
private typealias Program = Calculator.Program

private enum Names {
    /// 상수. `isAngle`: 라디안 각도를 적을 때 쓰는 π·τ
    static let constants: [String: (value: Double, isAngle: Bool)] = [
        "pi": (Double.pi, true),
        "e": (2.718281828459045235360287, false),
        "tau": (2 * Double.pi, true),
    ]

    /// 같은 함수의 다른 이름
    static let aliases: [String: MathFunction] = [
        "arcsin": .asin, "arccos": .acos, "arctan": .atan, "lg": .log10,
    ]

    /// 수 뒤에 붙이는 각도 단위 낱말
    static let angleWords: [String: AngleUnit] = [
        "deg": .degrees, "degree": .degrees, "degrees": .degrees,
        "rad": .radians, "radian": .radians, "radians": .radians,
    ]

    /// 소문자 이름 → 토큰 종류 (상수, 함수, 각도 단위 낱말, 연산자 단어 x·mod, 모르는 이름)
    static func resolve(_ name: String) -> TokenKind {
        if let constant = constants[name] { return .constant(constant.value, isAngle: constant.isAngle) }
        if let function = MathFunction(rawValue: name) ?? aliases[name] { return .function(function) }
        if let unit = angleWords[name] { return .angleMark(unit, isWord: true) }
        switch name {
        case "x": return .cross
        case "mod": return .mod
        default: return .unknown
        }
    }
}

// MARK: - 토큰

private enum TokenKind: Equatable {
    case number(Double)
    /// `isAngle`: π·τ
    case constant(Double, isAngle: Bool)
    case function(MathFunction)
    /// 모르는 이름 (오류 메시지는 Token.text 로)
    case unknown
    /// 곱셈 단어 `x` (두 피연산자 사이에서만)
    case cross
    /// 나머지 단어 `mod`
    case mod
    case plus, minus, times, divide, power, percent, factorial
    /// 위첨자 지수 (`²`, `¹⁰`, `⁻¹`): 바로 앞 피연산자에 붙는 후위 거듭제곱
    case superscript(Double)
    /// 후위 각도 단위. `isWord`: 낱말(`도`·`deg`·`rad`·`라디안`)로 적은 것 — 기호 `°` 와 달리 그것만으로는 계산식으로 보지 않는다
    case angleMark(AngleUnit, isWord: Bool)
    case leftParen, rightParen, comma
}

private struct Token {
    var kind: TokenKind
    /// 입력에 적힌 그대로 (오류 메시지용)
    var text: String

    /// 피연산자를 끝내는 토큰인지 (암시적 곱셈과 `x` 분리 판단에 쓴다)
    var endsOperand: Bool {
        switch kind {
        case .number, .constant, .rightParen, .factorial, .angleMark, .percent, .superscript: true
        default: false
        }
    }

    /// 피연산자를 시작하는 토큰인지 (수, `(`, 상수·함수·모르는 이름). 부호와 x·mod 는 넣지 않는다.
    var startsOperand: Bool {
        switch kind {
        case .number, .constant, .function, .unknown, .leftParen: true
        default: false
        }
    }
}

private extension Unicode.Scalar {
    var isASCIIDigit: Bool { value >= 0x30 && value <= 0x39 }
    var isASCIILetter: Bool { (value >= 0x41 && value <= 0x5A) || (value >= 0x61 && value <= 0x7A) }
    var isHexDigit: Bool { hexDigitValue != nil }

    var hexDigitValue: Int? {
        switch value {
        case 0x30...0x39: Int(value - 0x30)
        case 0x41...0x46: Int(value - 0x41) + 10
        case 0x61...0x66: Int(value - 0x61) + 10
        default: nil
        }
    }

    /// 위첨자 숫자 ⁰¹²³⁴⁵⁶⁷⁸⁹ 의 값
    var superscriptDigit: Int? {
        switch value {
        case 0x2070: 0
        case 0x00B9: 1
        case 0x00B2: 2
        case 0x00B3: 3
        case 0x2074...0x2079: Int(value - 0x2070)
        default: nil
        }
    }
}

// MARK: - 렉서

/// 문자열 → 토큰. 괄호 짝도 여기서 검사한다.
private struct Lexer {
    private let scalars: [Unicode.Scalar]
    private var index = 0
    private var tokens: [Token] = []
    /// 열린 괄호마다 그 종류 (`max(` 는 함수 호출, `(`·`2(`·`pi(` 는 묶음). 수 안의 `,` 해석에 쓴다.
    private var parens: [Paren] = []

    private enum Paren {
        case group
        /// 함수 호출 괄호. `maxArity`: 그 함수가 받는 인수의 최대 개수
        case call(maxArity: Int)
    }

    init(_ text: String) {
        scalars = Calculator.normalizedScalars(text)
    }

    mutating func tokenize() throws(CalculatorError) -> [Token] {
        while let scalar = current {
            if scalar.properties.isWhitespace || scalar.properties.generalCategory == .currencySymbol || isWonSuffix(scalar) {
                index += 1
                continue
            }
            // 16진수 `0x1F`. 곱셈 x 에 붙여 쓴 0 은 그냥 0 이다 (`3x0x5` = 3×0×5). 띄어 쓴 `2 x 0x10` 은 16진수를 곱한 것.
            if scalar == "0", let marker = peek(1), marker == "x" || marker == "X", peek(2)?.isHexDigit == true, !followsCrossLetter {
                scanHexNumber()
                continue
            }
            if scalar.isASCIIDigit || (scalar == "." && peek(1)?.isASCIIDigit == true) {
                scanNumber()
                continue
            }
            if scalar.superscriptDigit != nil || (scalar == Self.superscriptMinus && peek(1)?.superscriptDigit != nil) {
                scanSuperscript()
                continue
            }
            if let (unit, length) = koreanAngleWord() {
                emit(.angleMark(unit, isWord: true), text: text(index..<(index + length)))
                index += length
                continue
            }
            if scalar.isASCIILetter {
                scanIdentifier()
                continue
            }
            index += 1
            switch scalar {
            case "+": emit(.plus, scalar)
            case "-": emit(.minus, scalar)
            case "*":
                if current == "*" {
                    index += 1
                    emit(.power, text: "**")
                } else {
                    emit(.times, scalar)
                }
            case "×", "·", "⋅", "\u{2217}": emit(.times, scalar)
            case "/", "÷": emit(.divide, scalar)
            case "^": emit(.power, scalar)
            case "%": emit(.percent, scalar)
            case "!": emit(.factorial, scalar)
            // 도 기호와 닮은 서수 기호 º(⌥0), 링 기호 ˚(⌥K)도 같은 뜻으로 받는다
            case "°", "\u{00BA}", "\u{02DA}": emit(.angleMark(.degrees, isWord: false), scalar)
            case ",": emit(.comma, scalar)
            case "π": emit(.constant(Double.pi, isAngle: true), scalar)
            case "τ": emit(.constant(2 * Double.pi, isAngle: true), scalar)
            case "√": emit(.function(.sqrt), scalar)
            case "∛": emit(.function(.cbrt), scalar)
            case "(":
                parens.append(openingParen)
                emit(.leftParen, scalar)
            case ")":
                guard parens.popLast() != nil else { throw .unbalancedParentheses }
                emit(.rightParen, scalar)
            default:
                throw .unexpectedCharacter(String(scalar))
            }
        }
        guard parens.isEmpty else { throw .unbalancedParentheses }
        return tokens
    }

    private var current: Unicode.Scalar? { peek(0) }

    /// 수 바로 뒤의 "원" (`5,000원`). 통화 기호처럼 건너뛴다.
    private func isWonSuffix(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar == "원", case .number? = tokens.last?.kind else { return false }
        return true
    }

    private func peek(_ offset: Int) -> Unicode.Scalar? {
        let position = index + offset
        return position < scalars.count ? scalars[position] : nil
    }

    private func text(_ range: Range<Int>) -> String {
        var result = ""
        result.unicodeScalars.append(contentsOf: scalars[range])
        return result
    }

    private mutating func emit(_ kind: TokenKind, _ scalar: Unicode.Scalar) {
        emit(kind, text: String(scalar))
    }

    private mutating func emit(_ kind: TokenKind, text: String) {
        tokens.append(Token(kind: kind, text: text))
    }

    /// 바로 앞 글자가 곱셈으로 읽힌 `x` 인지 (공백 없이 붙어 있을 때만)
    private var followsCrossLetter: Bool {
        guard index > 0, tokens.last?.kind == .cross else { return false }
        return scalars[index - 1] == "x" || scalars[index - 1] == "X"
    }

    /// 지금 여는 괄호의 종류: 바로 앞 토큰이 함수 이름이거나 모르는 이름이면 호출이다.
    private var openingParen: Paren {
        switch tokens.last?.kind {
        case .function(let function)?: .call(maxArity: function.arity.upperBound)
        case .unknown?: .call(maxArity: .max)
        default: .group
        }
    }

    /// 수 뒤에 붙은 한글 각도 단위 (`45도`, `1.5 라디안`). 피연산자 바로 뒤가 아니면 nil 이라 낱말 속의 "도" 는 여전히 쓸 수 없는 문자다.
    private func koreanAngleWord() -> (unit: AngleUnit, length: Int)? {
        guard tokens.last?.endsOperand == true else { return nil }
        for (word, unit) in Self.koreanAngleWords {
            let end = index + word.count
            if end <= scalars.count, Array(scalars[index..<end]) == word { return (unit, word.count) }
        }
        return nil
    }

    private static let koreanAngleWords: [(word: [Unicode.Scalar], unit: AngleUnit)] = [
        (Array("라디안".unicodeScalars), .radians),
        (Array("도".unicodeScalars), .degrees),
    ]

    private static let superscriptMinus: Unicode.Scalar = "\u{207B}"

    /// 16진수 `0x1F` (대소문자 무관). `0 x 10` 처럼 띄어 쓰면 곱셈이다.
    private mutating func scanHexNumber() {
        let start = index
        index += 2
        var value = 0.0
        while let digit = current?.hexDigitValue {
            value = value * 16 + Double(digit)
            index += 1
        }
        emit(.number(value), text: text(start..<index))
    }

    /// 위첨자 지수 `2²`, `2¹⁰`, `2⁻¹`: 한 토큰으로 읽는다. 눈으로 보기에 닫힌 지수라 뒤의 `!`·`%` 는 거듭제곱 결과에 붙는다 (`2²!` = 24).
    private mutating func scanSuperscript() {
        let start = index
        let isNegative = current == Self.superscriptMinus
        if isNegative { index += 1 }
        var value = 0.0
        while let digit = current?.superscriptDigit {
            value = value * 10 + Double(digit)
            index += 1
        }
        emit(.superscript(isNegative ? -value : value), text: text(start..<index))
    }

    /// 수: 정수부(천 단위 `,` 허용) + `.` 소수부 + `e`/`E` 지수부. Double 로 못 나타내는 값은 무한대 (계산 단계에서 notFinite).
    private mutating func scanNumber() {
        let start = index
        var integer = ""
        var fraction = ""
        var exponent = ""
        while let scalar = current {
            if scalar.isASCIIDigit {
                integer.unicodeScalars.append(scalar)
                index += 1
            } else if scalar == ",", !integer.isEmpty, isGroupingComma(at: index), allowsGroupingComma(at: index) {
                index += 1
            } else {
                break
            }
        }
        if current == "." {
            index += 1
            while let scalar = current, scalar.isASCIIDigit {
                fraction.unicodeScalars.append(scalar)
                index += 1
            }
        }
        if let marker = current, marker == "e" || marker == "E" {
            var position = index + 1
            var sign = ""
            if let next = peek(1), next == "+" || next == "-" {
                sign = String(next)
                position += 1
            }
            if position < scalars.count, scalars[position].isASCIIDigit {
                index = position
                exponent = sign
                while let scalar = current, scalar.isASCIIDigit {
                    exponent.unicodeScalars.append(scalar)
                    index += 1
                }
            }
        }
        let literal = "\(integer.isEmpty ? "0" : integer).\(fraction.isEmpty ? "0" : fraction)e\(exponent.isEmpty ? "0" : exponent)"
        emit(.number(Double(literal) ?? .infinity), text: text(start..<index))
    }

    /// 함수 호출 괄호 안의 `,` 는 인수 구분일 수 있다 (`max(1,234)` = 234). 인수가 하나뿐인 함수이거나(`sqrt(1,024)`)
    /// 묶음이 0 으로 시작하면(`log(1,000)`: 인수로 `000` 을 쓰지는 않는다) 천 단위 구분으로 읽는다.
    private func allowsGroupingComma(at position: Int) -> Bool {
        switch parens.last {
        case .call(let maxArity)?: maxArity == 1 || scalars[position + 1] == "0"
        case .group?, nil: true
        }
    }

    /// `,` 뒤가 정확히 숫자 세 자리이고 그다음이 숫자가 아니거나 끝인지
    private func isGroupingComma(at position: Int) -> Bool {
        guard position + 3 < scalars.count,
              scalars[(position + 1)...(position + 3)].allSatisfy(\.isASCIIDigit)
        else { return false }
        return position + 4 >= scalars.count || !scalars[position + 4].isASCIIDigit
    }

    /// 이름: ASCII 글자 나열. 뒤따르는 숫자는 합쳐서 함수 이름이 될 때만 붙인다 (`log2`, `log10`; `x4` 는 x 와 4).
    private mutating func scanIdentifier() {
        let start = index
        while let scalar = current, scalar.isASCIILetter { index += 1 }
        var name = text(start..<index).lowercased()
        var digitEnd = index
        while digitEnd < scalars.count, scalars[digitEnd].isASCIIDigit { digitEnd += 1 }
        if digitEnd > index, MathFunction(rawValue: name + text(index..<digitEnd)) != nil {
            name += text(index..<digitEnd)
            index = digitEnd
        }
        let raw = text(start..<index)
        var kind = Names.resolve(name)
        // 각도 단위 낱말(`deg`, `rad`)은 피연산자 뒤에서만 단위다. 그 밖에서는 모르는 이름이다.
        if case .angleMark = kind, tokens.last?.endsOperand != true { kind = .unknown }

        // 피연산자 바로 뒤의 `xpi`, `xsqrt` 는 곱셈 x 와 이름으로 나눈다 (`2xpi` = 2×π)
        if kind == .unknown, name.count > 1, name.hasPrefix("x"), tokens.last?.endsOperand == true {
            let rest = Names.resolve(String(name.dropFirst()))
            switch rest {
            case .constant, .function:
                emit(.cross, text: String(raw.prefix(1)))
                emit(rest, text: String(raw.dropFirst()))
                return
            default:
                break
            }
        }
        emit(kind, text: raw)
    }
}

// MARK: - 파서

/// 우선순위 상승(precedence climbing) 파서. 이름 확인과 인수 개수 검사까지 여기서 한다
/// (계산 없이 isLikelyExpression 에 쓰기 위해).
///
/// 우선순위: 1 `+ -` · 2 `* / % mod x`·암시적 곱셈 · 3 단항 부호·괄호 없는 함수 인수 · 4 `^`(오른쪽 결합) · 후위 연산자는 피연산자에 바로 붙는다.
private struct Parser {
    private enum Precedence {
        static let additive = 1
        static let multiplicative = 2
        static let unary = 3
        static let power = 4
    }

    private struct Infix {
        var op: BinaryOperator
        var precedence: Int
        /// 연산자 토큰을 소비하는지 (암시적 곱셈은 소비할 토큰이 없다)
        var consumesToken: Bool
    }

    private let tokens: [Token]
    private var position = 0
    private var depth = 0
    private var instructions: [Instruction] = []
    private var hasOperation = false

    init(tokens: [Token]) {
        self.tokens = tokens
    }

    mutating func parse() throws(CalculatorError) -> Program {
        _ = try parseExpression(0)
        if position < tokens.count { throw .unexpectedToken(tokens[position].text) }
        return Program(instructions: instructions, hasOperation: hasOperation)
    }

    private func kind(at index: Int) -> TokenKind? {
        index < tokens.count ? tokens[index].kind : nil
    }

    private mutating func expectRightParen() throws(CalculatorError) {
        guard position < tokens.count else { throw .unbalancedParentheses }
        guard tokens[position].kind == .rightParen else { throw .unexpectedToken(tokens[position].text) }
        position += 1
    }

    /// minPrecedence 이상인 이항 연산자만 이어 붙인다. 모든 재귀가 여기를 지나므로 깊이 제한을 여기서 센다.
    /// 반환값: 결과가 괄호 없는 퍼센트 항(`10%`)인지 — `a + b%` 규칙에 쓴다.
    private mutating func parseExpression(_ minPrecedence: Int) throws(CalculatorError) -> Bool {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Calculator.maxDepth else { throw .unexpectedToken(Calculator.limitToken) }

        var isPercentTerm = try parseOperand()
        while let infix = infixOperator(), infix.precedence >= minPrecedence {
            if infix.consumesToken { position += 1 }
            let nextMinimum = infix.op == .power ? infix.precedence : infix.precedence + 1
            let rightIsPercentTerm = try parseExpression(nextMinimum)
            if rightIsPercentTerm, infix.op == .add || infix.op == .subtract {
                // 오른쪽 끝의 퍼센트(÷100) 대신 a ± a×b/100 로 계산한다
                instructions.removeLast()
                instructions.append(.percentOf(add: infix.op == .add))
            } else {
                instructions.append(.binary(infix.op))
            }
            hasOperation = true
            isPercentTerm = false
        }
        return isPercentTerm
    }

    /// 지금 위치의 이항 연산자. 없으면 nil.
    private func infixOperator() -> Infix? {
        guard let kind = kind(at: position) else { return nil }
        switch kind {
        case .plus: return Infix(op: .add, precedence: Precedence.additive, consumesToken: true)
        case .minus: return Infix(op: .subtract, precedence: Precedence.additive, consumesToken: true)
        case .times: return Infix(op: .multiply, precedence: Precedence.multiplicative, consumesToken: true)
        case .divide: return Infix(op: .divide, precedence: Precedence.multiplicative, consumesToken: true)
        // 후위 퍼센트로 읽히지 않은 % (뒤에 피연산자가 오는 경우)는 나머지
        case .percent, .mod: return Infix(op: .modulo, precedence: Precedence.multiplicative, consumesToken: true)
        case .power: return Infix(op: .power, precedence: Precedence.power, consumesToken: true)
        case .cross:
            guard position + 1 < tokens.count, tokens[position + 1].startsOperand else { return nil }
            return Infix(op: .multiply, precedence: Precedence.multiplicative, consumesToken: true)
        default:
            guard position > 0, Self.allowsImplicitMultiplication(after: tokens[position - 1], before: tokens[position]) else {
                return nil
            }
            return Infix(op: .multiply, precedence: Precedence.multiplicative, consumesToken: false)
        }
    }

    /// 수·`)`·상수·후위 연산자 뒤에 `(` 나 이름이 오거나, `)` 뒤에 수가 오면 곱셈으로 본다.
    private static func allowsImplicitMultiplication(after last: Token, before next: Token) -> Bool {
        guard last.endsOperand else { return false }
        switch next.kind {
        case .leftParen, .constant, .function, .unknown: return true
        case .number: return last.kind == .rightParen
        default: return false
        }
    }

    /// 피연산자: 단항 부호 | 수 | 상수 | `(` 식 `)` | 함수 호출, 그 뒤에 후위 연산자들.
    private mutating func parseOperand() throws(CalculatorError) -> Bool {
        guard position < tokens.count else { throw .unexpectedEnd }
        switch tokens[position].kind {
        case .minus:
            position += 1
            _ = try parseExpression(Precedence.unary)
            instructions.append(.negate)
            return false
        case .plus:
            position += 1
            _ = try parseExpression(Precedence.unary)
            return false
        case .number(let value):
            position += 1
            instructions.append(.push(value))
        case .constant(let value, let isAngle):
            position += 1
            instructions.append(isAngle ? .pushRadians(value) : .push(value))
        case .leftParen:
            position += 1
            _ = try parseExpression(0)
            try expectRightParen()
        case .function(let function):
            position += 1
            try parseCall(function)
        case .unknown:
            let name = tokens[position].text
            if kind(at: position + 1) == .leftParen { throw .unknownFunction(name) }
            throw .unknownIdentifier(name)
        default:
            throw .unexpectedToken(tokens[position].text)
        }
        return try parsePostfix()
    }

    /// `!`, 위첨자 지수, 각도 단위(`°`·`도`·`deg`·`rad`), `%`. `%` 바로 뒤에 피연산자가 오면 나머지 연산자로 남겨 둔다. 반환값: 마지막이 퍼센트인지.
    /// 각도 단위와 위첨자 지수는 한 피연산자에 한 번만 붙는다 (`45°°`, `2²⁻¹` 은 오류). 낱말로 적은 단위만 붙은 수(`45도`)는 연산으로 세지 않는다.
    private mutating func parsePostfix() throws(CalculatorError) -> Bool {
        var isPercentTerm = false
        var hasAngleMark = false
        var hasSuperscript = false
        while let kind = kind(at: position) {
            switch kind {
            case .superscript(let exponent):
                guard !hasSuperscript else { throw .unexpectedToken(tokens[position].text) }
                hasSuperscript = true
                instructions.append(.push(exponent))
                instructions.append(.binary(.power))
                isPercentTerm = false
                hasOperation = true
            case .factorial:
                instructions.append(.factorial)
                isPercentTerm = false
                hasOperation = true
            case .angleMark(let unit, let isWord):
                guard !hasAngleMark else { throw .unexpectedToken(tokens[position].text) }
                hasAngleMark = true
                instructions.append(.angleMark(unit))
                isPercentTerm = false
                if !isWord { hasOperation = true }
            case .percent:
                if position + 1 < tokens.count, tokens[position + 1].startsOperand { return isPercentTerm }
                instructions.append(.percent)
                isPercentTerm = true
                hasOperation = true
            default:
                return isPercentTerm
            }
            position += 1
        }
        return isPercentTerm
    }

    /// `name(a, b, …)` 또는 괄호 없는 `name 피연산자` (단항 수준 피연산자 하나: `sqrt 16 + 9` = 13)
    private mutating func parseCall(_ function: MathFunction) throws(CalculatorError) {
        var count = 0
        if kind(at: position) == .leftParen {
            position += 1
            if kind(at: position) == .rightParen {
                position += 1
            } else {
                while true {
                    _ = try parseExpression(0)
                    count += 1
                    if kind(at: position) == .comma {
                        position += 1
                        continue
                    }
                    try expectRightParen()
                    break
                }
            }
        } else {
            _ = try parseExpression(Precedence.unary)
            try extendBareArgument(of: function)
            count = 1
        }
        guard function.arity.contains(count) else {
            throw .wrongArgumentCount(function: function.rawValue, got: count)
        }
        instructions.append(.call(function, argumentCount: count))
        hasOperation = true
    }

    /// 괄호 없는 인수를 손으로 쓰는 표기대로 넓힌다.
    /// - 곱셈 기호 없이 바로 붙은 상수·괄호는 인수에 넣는다: `sin 2pi` = sin(2π), `sqrt 2(3+5)` = 4.
    ///   함수 이름은 넣지 않는다 (`sin 30° cos 30°` 는 두 함수의 곱). `*`·`/` 를 적은 곱은 전처럼 밖이다 (`sin 45 * 2`).
    /// - 삼각함수의 인수가 π·τ 로 끝나면 바로 뒤의 `/분모` 까지 한 각도다: `sin pi/2` = 1, `cos 3pi/2` = 0.
    ///   분모는 수나 괄호로 시작하는 단항 수준 피연산자 하나다 (`sin pi/3^2` = sin(π/9), `sin pi/(2)`, `sin pi/-2`).
    ///   분모 뒤에 적은 각도 단위는 각도 전체의 단위다 (`sin pi/2 rad` = sin(π/2 rad)).
    ///   라디안 각도를 적는 표기라서 이 꼴만 받는다 (`sqrt pi/2`, `sin 45/2` 는 전처럼 나눗셈이 밖).
    private mutating func extendBareArgument(of function: MathFunction) throws(CalculatorError) {
        while position > 0, tokens[position - 1].endsOperand, let next = kind(at: position), Self.joinsBareArgument(next) {
            _ = try parseExpression(Precedence.unary)
            instructions.append(.binary(.multiply))
        }
        guard function.takesAngle, position > 0, case .constant(_, isAngle: true) = tokens[position - 1].kind,
              kind(at: position) == .divide, let sign = angleDivisorSign(at: position + 1)
        else { return }
        position += sign == nil ? 1 : 2
        _ = try parseExpression(Precedence.unary)
        // 분모 바로 뒤에 적은 각도 단위(마지막으로 읽은 토큰이 단위)는 몫 전체로 옮긴다. 괄호 안의 단위(`pi/(2°)`)는 괄호 안 값의 것이라 그대로 둔다.
        var unit: AngleUnit?
        if case .angleMark = tokens[position - 1].kind, case .angleMark(let mark)? = instructions.last {
            instructions.removeLast()
            unit = mark
        }
        if sign == .minus { instructions.append(.negate) }
        instructions.append(.binary(.divide))
        if let unit { instructions.append(.angleMark(unit)) }
    }

    /// π 분수의 분모가 시작되는지: 수나 `(`, 또는 부호 뒤의 수나 `(`. 반환값의 안쪽은 분모 앞의 부호 토큰 (없으면 nil), 분모가 아니면 바깥이 nil.
    private func angleDivisorSign(at index: Int) -> TokenKind?? {
        func startsDivisor(_ kind: TokenKind?) -> Bool {
            switch kind {
            case .number?, .leftParen?: true
            default: false
            }
        }
        if startsDivisor(kind(at: index)) { return .some(nil) }
        if let sign = kind(at: index), sign == .minus || sign == .plus, startsDivisor(kind(at: index + 1)) { return .some(sign) }
        return nil
    }

    private static func joinsBareArgument(_ kind: TokenKind) -> Bool {
        switch kind {
        case .constant, .leftParen: true
        default: false
        }
    }
}
