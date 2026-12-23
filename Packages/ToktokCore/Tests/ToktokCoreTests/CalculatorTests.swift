import Foundation
import Testing
@testable import ToktokCore

/// 계산 값 (실패하면 nil)
private func value(_ expression: String, _ unit: AngleUnit = .radians) -> Double? {
    try? Calculator.evaluate(expression, angleUnit: unit).get()
}

/// 계산 오류 (성공하면 nil)
private func failure(_ expression: String, _ unit: AngleUnit = .radians) -> CalculatorError? {
    if case .failure(let error) = Calculator.evaluate(expression, angleUnit: unit) { return error }
    return nil
}

/// 무리수 결과 비교 (상대 오차, 1 미만은 절대 오차)
private func isClose(_ actual: Double?, _ expected: Double, tolerance: Double = 1e-9) -> Bool {
    guard let actual else { return false }
    return abs(actual - expected) <= tolerance * max(1, abs(expected))
}

@Suite("Calculator 연산 순서")
struct CalculatorPrecedenceTests {
    @Test(arguments: [
        ("2+3*4", 14.0),
        ("(2+3)*4", 20.0),
        ("10-4-3", 3.0),
        ("100/10/5", 2.0),
        ("2*3+4*5", 26.0),
        ("8/2*4", 16.0),
        ("1+2*3-4/2", 5.0),
        ("  1 +   2  ", 3.0),
    ])
    func precedenceAndAssociativity(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test(arguments: [
        ("-2^2", -4.0),
        ("2^-2", 0.25),
        ("-(2)^2", -4.0),
        ("(-2)^2", 4.0),
        ("--5", 5.0),
        ("+3", 3.0),
        ("2*-3", -6.0),
        ("2--3", 5.0),
        ("-3!", -6.0),
    ])
    func unaryMinusVersusPower(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test func powerIsRightAssociative() {
        #expect(value("2^3^2") == 512)
        #expect(value("2**3**2") == 512)
        #expect(value("2**10") == 1024)
        #expect(value("(2^3)^2") == 64)
        #expect(value("2^3!") == 64)
    }

    @Test func nestedParentheses() {
        #expect(value("((1+2)*(3+4))") == 21)
        #expect(value("(((((5)))))") == 5)
        #expect(value("2*(3+(4-(1+1)))") == 10)
    }

    @Test(arguments: [
        ("2(3+4)", 14.0),
        ("(1+2)(3+4)", 21.0),
        ("3 sqrt(4)", 6.0),
        ("(2)3", 6.0),
        ("2 sqrt 16", 8.0),
        ("3!(2)", 12.0),
    ])
    func implicitMultiplication(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test func implicitMultiplicationWithConstants() {
        #expect(isClose(value("2pi"), 2 * .pi))
        #expect(isClose(value("1/2pi"), .pi / 2))
        #expect(isClose(value("pi e"), .pi * M_E))
        #expect(isClose(value("2e"), 2 * M_E))
        #expect(isClose(value("pi(2)"), 2 * .pi))
        // 수 뒤에 바로 수는 곱셈이 아니다
        #expect(failure("2 3") == .unexpectedToken("3"))
    }

    @Test(arguments: [
        ("3x4", 12.0),
        ("3 x 4", 12.0),
        ("(1+2)x3", 9.0),
        ("3X4", 12.0),
        ("2 x 3 x 4", 24.0),
    ])
    func xMultiplication(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test func xInsideIdentifiersIsNotAnOperator() {
        #expect(isClose(value("exp(1)"), M_E))
        #expect(value("max(1,2)") == 2)
        #expect(isClose(value("2xpi"), 2 * .pi))
        #expect(value("2xsqrt(9)") == 6)
        #expect(failure("3x") == .unexpectedToken("x"))
        #expect(failure("x3") == .unexpectedToken("x"))
        #expect(failure("xcode") == .unknownIdentifier("xcode"))
    }

    @Test(arguments: [
        ("10 mod 3", 1.0),
        ("10mod3", 1.0),
        ("10 MOD 4", 2.0),
        ("5.5 mod 2", 1.5),
        ("2 + 10 mod 4", 4.0),
    ])
    func modKeyword(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test func moduloIsFloored() {
        #expect(value("-7 mod 3") == 2)
        #expect(value("7 mod -3") == -2)
        #expect(value("-7 % 3") == 2)
        #expect(value("-6 mod 3") == 0)
        #expect(Calculator.format(value("-6 mod 3") ?? .nan, grouping: true) == "0")
    }

    @Test(arguments: [
        ("6×7", 42.0),
        ("8÷2", 4.0),
        ("5−3", 2.0),
        ("−5+8", 3.0),
        ("3·4", 12.0),
        ("3⋅4", 12.0),
        ("√16", 4.0),
        ("2√16", 8.0),
    ])
    func unicodeOperators(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test func unicodeConstants() {
        #expect(isClose(value("2π"), 2 * .pi))
        #expect(isClose(value("τ"), 2 * .pi))
        #expect(isClose(value("sin(90°)"), 1))
    }

    @Test(arguments: [
        ("SQRT(16)", 4.0),
        ("Sqrt(16)", 4.0),
        ("LOG10(1000)", 3.0),
        ("1E3", 1000.0),
        ("Max(1, 5, 3)", 5.0),
    ])
    func caseInsensitive(expression: String, expected: Double) {
        #expect(isClose(value(expression), expected))
    }

    @Test func caseInsensitiveConstants() {
        #expect(isClose(value("PI"), .pi))
        #expect(isClose(value("Ln(E)"), 1))
        #expect(isClose(value("TAU/2"), .pi))
    }
}

@Suite("Calculator 퍼센트")
struct CalculatorPercentTests {
    @Test func postfixPercent() {
        #expect(value("50%") == 0.5)
        #expect(value("(50)%") == 0.5)
        #expect(isClose(value("200*10%"), 20))
        #expect(isClose(value("200/10%"), 2000))
        #expect(isClose(value("10%+5"), 5.1))
        #expect(value("2,500%") == 25)
    }

    @Test(arguments: [
        ("200 + 10%", 220.0),
        ("200 - 10%", 180.0),
        ("200+10%", 220.0),
        ("100 + 10% + 10%", 121.0),
        ("50 + 50%", 75.0),
    ])
    func additivePercentRule(expression: String, expected: Double) {
        #expect(isClose(value(expression), expected))
    }

    @Test func additiveRuleNeedsBarePercentTerm() {
        // 괄호나 곱셈이 끼면 보통 퍼센트 값으로 더한다
        #expect(isClose(value("200 + (10%)"), 200.1))
        #expect(isClose(value("200 + 10% * 2"), 200.2))
    }

    @Test(arguments: [
        ("10 % 3", 1.0),
        ("10%3", 1.0),
        ("10% 3", 1.0),
        ("10%(3)", 1.0),
        ("10%x3", 0.3),
        ("10%-5", -4.9),
        ("10%*3", 0.3),
        ("2^10%3", 1.0),
    ])
    func moduloVersusPercent(expression: String, expected: Double) {
        #expect(isClose(value(expression), expected))
    }

    @Test func percentInsideFunctionArguments() {
        #expect(value("max(10%, 0.2)") == 0.2)
        #expect(isClose(value("sqrt 16%"), 0.4))
    }
}

@Suite("Calculator 함수")
struct CalculatorFunctionTests {
    @Test func rootsAndAbsolute() {
        #expect(value("sqrt(16)") == 4)
        #expect(value("cbrt(27)") == 3)
        #expect(value("cbrt(-8)") == -2)
        #expect(value("abs(-5)") == 5)
        #expect(value("abs(5)") == 5)
        #expect(failure("sqrt(-1)") == .notFinite)
    }

    @Test func logarithms() {
        #expect(isClose(value("ln(e)"), 1))
        #expect(isClose(value("log(1000)"), 3))
        #expect(isClose(value("log(8, 2)"), 3))
        #expect(isClose(value("log(81, 3)"), 4))
        #expect(value("log2(8)") == 3)
        #expect(value("log10(100)") == 2)
        #expect(failure("ln(0)") == .notFinite)
        #expect(failure("ln(-1)") == .notFinite)
        #expect(failure("log(0)") == .notFinite)
    }

    @Test func exponentialAndRounding() {
        #expect(value("exp(0)") == 1)
        #expect(isClose(value("exp(1)"), M_E))
        #expect(value("floor(2.7)") == 2)
        #expect(value("floor(-2.5)") == -3)
        #expect(value("ceil(2.1)") == 3)
        #expect(value("round(2.5)") == 3)
        #expect(value("round(-2.5)") == -3)
        #expect(value("round(2.4)") == 2)
        #expect(value("trunc(-2.7)") == -2)
        #expect(value("trunc(2.7)") == 2)
    }

    @Test func minMaxPow() {
        #expect(value("min(3, 1, 2)") == 1)
        #expect(value("max(3, 1, 2)") == 3)
        #expect(value("max(5)") == 5)
        #expect(value("pow(2, 10)") == 1024)
        #expect(isClose(value("pow(2, 0.5)"), 2.0.squareRoot()))
    }

    @Test func hyperbolic() {
        #expect(value("sinh(0)") == 0)
        #expect(value("cosh(0)") == 1)
        #expect(value("tanh(0)") == 0)
        #expect(isClose(value("sinh(1)"), sinh(1)))
        #expect(isClose(value("cosh(1)"), cosh(1)))
        #expect(isClose(value("tanh(1)"), tanh(1)))
    }

    @Test(arguments: [
        ("sqrt 16", 4.0),
        ("sqrt 16 + 9", 13.0),
        ("ln e", 1.0),
        ("sqrt 2^2", 2.0),
        ("log2 8", 3.0),
        ("log 100", 2.0),
        ("abs -3", 3.0),
    ])
    func prefixCallWithoutParentheses(expression: String, expected: Double) {
        #expect(isClose(value(expression), expected))
    }

    @Test func prefixSinOfPiSnapsToZero() {
        #expect(value("sin pi") == 0)
        #expect(value("sin(pi)") == 0)
        #expect(Calculator.calculate("sin pi").map(\.formatted) == .success("0"))
    }

    @Test(arguments: [
        ("sqrt(1, 2)", CalculatorError.wrongArgumentCount(function: "sqrt", got: 2)),
        ("pow(2)", .wrongArgumentCount(function: "pow", got: 1)),
        ("pow(1, 2, 3)", .wrongArgumentCount(function: "pow", got: 3)),
        ("max()", .wrongArgumentCount(function: "max", got: 0)),
        ("log(1, 2, 3)", .wrongArgumentCount(function: "log", got: 3)),
        ("sin()", .wrongArgumentCount(function: "sin", got: 0)),
        ("SQRT(1,2)", .wrongArgumentCount(function: "sqrt", got: 2)),
    ])
    func wrongArgumentCount(expression: String, expected: CalculatorError) {
        #expect(failure(expression) == expected)
    }

    @Test func unknownNames() {
        #expect(failure("foo(1)") == .unknownFunction("foo"))
        #expect(failure("2 * bar(3)") == .unknownFunction("bar"))
        #expect(failure("foo") == .unknownIdentifier("foo"))
        #expect(failure("2 + bar") == .unknownIdentifier("bar"))
        #expect(failure("2y") == .unknownIdentifier("y"))
    }
}

@Suite("Calculator 각도")
struct CalculatorAngleTests {
    @Test func trigInRadians() {
        #expect(isClose(value("sin(pi/2)"), 1))
        #expect(isClose(value("cos(0)"), 1))
        #expect(isClose(value("cos(pi)"), -1))
        #expect(isClose(value("tan(pi/4)"), 1))
        #expect(isClose(value("sin(pi/6)"), 0.5))
        #expect(value("cos(pi/2)") == 0)
        // 큰 입력은 잡음 보정으로 0 이 되지 않는다
        #expect(isClose(value("cos(1e20)"), cos(1e20)))
        #expect(value("cos(1e20)") != 0)
    }

    @Test func trigInDegrees() {
        #expect(isClose(value("sin(90)", .degrees), 1))
        #expect(isClose(value("cos(180)", .degrees), -1))
        #expect(isClose(value("tan(45)", .degrees), 1))
        #expect(isClose(value("sin(30)", .degrees), 0.5))
        #expect(value("sin(180)", .degrees) == 0)
        #expect(value("cos(90)", .degrees) == 0)
        #expect(value("sin(3600)", .degrees) == 0)
        #expect(isClose(value("sin(-90)", .degrees), -1))
    }

    @Test func inverseTrigFollowsUnit() {
        #expect(isClose(value("asin(1)"), .pi / 2))
        #expect(isClose(value("acos(0)"), .pi / 2))
        #expect(isClose(value("atan(1)"), .pi / 4))
        #expect(isClose(value("asin(1)", .degrees), 90))
        #expect(isClose(value("acos(0)", .degrees), 90))
        #expect(isClose(value("atan(1)", .degrees), 45))
        #expect(isClose(value("acos(-1)", .degrees), 180))
        #expect(failure("asin(2)") == .notFinite)
    }

    @Test func degreeSymbolWorksInBothModes() {
        for unit in AngleUnit.allCases {
            #expect(isClose(value("sin(90°)", unit), 1), "\(unit)")
            #expect(isClose(value("sin(30°)", unit), 0.5), "\(unit)")
            #expect(isClose(value("cos 60°", unit), 0.5), "\(unit)")
        }
        #expect(isClose(value("180°"), .pi))
        #expect(value("180°", .degrees) == 180)
    }

    @Test func tangentIsUndefinedAtRightAngles() {
        #expect(failure("tan(90)", .degrees) == .notFinite)
        #expect(failure("tan(270)", .degrees) == .notFinite)
        #expect(failure("tan(pi/2)") == .notFinite)
        #expect(value("tan(180)", .degrees) == 0)
    }

    @Test func angleUnitRoundTripsThroughCodable() throws {
        let data = try JSONEncoder().encode(AngleUnit.allCases)
        #expect(try JSONDecoder().decode([AngleUnit].self, from: data) == [.radians, .degrees])
        #expect(AngleUnit(rawValue: "degrees") == .degrees)
    }
}

@Suite("Calculator 상수와 계승")
struct CalculatorConstantFactorialTests {
    @Test func constants() {
        #expect(value("pi") == .pi)
        #expect(value("π") == .pi)
        #expect(value("e") == M_E)
        #expect(value("tau") == 2 * .pi)
        #expect(isClose(value("e^2"), M_E * M_E))
    }

    @Test func factorialValues() {
        #expect(value("0!") == 1)
        #expect(value("1!") == 1)
        #expect(value("5!") == 120)
        #expect(value("3!!") == 720)
        #expect(value("10!") == 3_628_800)
        #expect(value("(0.1*30)!") == 6)
        #expect(isClose(value("170!"), 7.257415615307994e306, tolerance: 1e-12))
    }

    @Test(arguments: ["171!", "(-1)!", "3.5!", "1e9!", "(0-3)!"])
    func factorialDomainErrors(expression: String) {
        #expect(failure(expression) == .notFinite)
    }
}

@Suite("Calculator 수 읽기")
struct CalculatorNumberTests {
    @Test(arguments: [
        ("1e3", 1000.0),
        ("1.5E-3", 0.0015),
        ("2e+4", 20000.0),
        ("2e-1", 0.2),
        ("1e3+1", 1001.0),
        ("2E2*2", 400.0),
    ])
    func scientificInput(expression: String, expected: Double) {
        #expect(isClose(value(expression), expected))
    }

    @Test func letterEAfterNumberWithoutDigitsIsConstant() {
        #expect(isClose(value("2e"), 2 * M_E))
        #expect(isClose(value("2e+1"), 20))
        #expect(isClose(value("2e + 1"), 2 * M_E + 1))
        #expect(isClose(value("2exp(0)"), 2))
        #expect(failure("1e400") == .notFinite)
    }

    @Test(arguments: [
        ("1,234,567*2", 2469134.0),
        ("1,234.5+0.5", 1235.0),
        ("1,234", 1234.0),
        ("(1,234)+1", 1235.0),
        ("min((1,234), 2000)", 1234.0),
        ("sqrt 1,000,000", 1000.0),
    ])
    func groupingCommasInInput(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test func commasInsideFunctionCallsSeparateArguments() {
        #expect(value("max(1,234)") == 234)
        #expect(value("max(1,234,567)") == 567)
        #expect(value("min(1, 234)") == 1)
        #expect(value("pow(2,3)") == 8)
        #expect(value("max(2(1,500), 3)") == 3000)
    }

    @Test func malformedGroupingIsAnError() {
        #expect(failure("1,23") == .unexpectedToken(","))
        #expect(failure("1,2345") == .unexpectedToken(","))
        #expect(failure("1, 234") == .unexpectedToken(","))
        #expect(failure("1,234,56") == .unexpectedToken(","))
    }

    @Test func decimalForms() {
        #expect(value(".5") == 0.5)
        #expect(value("5.") == 5)
        #expect(value(".5*2") == 1)
        #expect(value("5.+1") == 6)
        #expect(value("3.14") == 3.14)
        #expect(failure("1.2.3") == .unexpectedToken(".3"))
        #expect(failure(".") == .unexpectedCharacter("."))
    }
}

@Suite("Calculator 오류")
struct CalculatorErrorTests {
    @Test(arguments: ["", "   ", "\n\t "])
    func emptyInput(expression: String) {
        #expect(failure(expression) == .empty)
    }

    @Test(arguments: [
        ("1+", CalculatorError.unexpectedEnd),
        ("2*", .unexpectedEnd),
        ("-", .unexpectedEnd),
        ("sqrt", .unexpectedEnd),
        ("10 mod", .unexpectedEnd),
        ("*3", .unexpectedToken("*")),
        ("1 2", .unexpectedToken("2")),
        ("()", .unexpectedToken(")")),
        ("mod 3", .unexpectedToken("mod")),
        ("x", .unexpectedToken("x")),
        ("1,2", .unexpectedToken(",")),
        ("max(1 2)", .unexpectedToken("2")),
        ("2 & 3", .unexpectedCharacter("&")),
        ("1+1은", .unexpectedCharacter("은")),
        ("10:30", .unexpectedCharacter(":")),
    ])
    func syntaxErrors(expression: String, expected: CalculatorError) {
        #expect(failure(expression) == expected)
    }

    @Test(arguments: ["(1+2", "1+2)", ")(", "((1)", "sqrt(4", "max(1,2", ")"])
    func unbalancedParentheses(expression: String) {
        #expect(failure(expression) == .unbalancedParentheses)
    }

    @Test(arguments: ["1/0", "0/0", "5 mod 0", "5 % 0", "1/(2-2)", "10 % (3-3)"])
    func divisionByZero(expression: String) {
        #expect(failure(expression) == .divisionByZero)
    }

    @Test(arguments: ["sqrt(-1)", "ln(0)", "2^1024", "1e308*10", "171!", "(-8)^(1/3)", "acos(2)", "log(8, 1)"])
    func notFinite(expression: String) {
        #expect(failure(expression) == .notFinite)
    }

    @Test func errorMessagesAreKorean() {
        let errors: [CalculatorError] = [
            .empty, .unexpectedCharacter("$"), .unexpectedEnd, .unexpectedToken("*"), .unexpectedToken(Calculator.limitToken),
            .unbalancedParentheses, .unknownFunction("foo"), .unknownIdentifier("bar"),
            .wrongArgumentCount(function: "pow", got: 1), .divisionByZero, .notFinite,
        ]
        for error in errors {
            let message = error.message
            #expect(!message.isEmpty, "\(error)")
            #expect(message.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }, "\(error): \(message)")
        }
        #expect(CalculatorError.divisionByZero.message == "0으로 나눌 수 없습니다")
        #expect(CalculatorError.unknownFunction("foo").message == "알 수 없는 함수: foo")
        #expect(CalculatorError.unknownIdentifier("bar").message.contains("bar"))
        #expect(CalculatorError.wrongArgumentCount(function: "pow", got: 1).message.contains("pow"))
        #expect(CalculatorError.unexpectedCharacter("$").message.contains("$"))
    }

    @Test func inputLengthLimit() {
        let atLimit = String(repeating: "1+", count: 249) + "11"
        #expect(atLimit.count == Calculator.maxInputLength)
        #expect(value(atLimit) == 260)
        let tooLong = String(repeating: "1+", count: 300) + "1"
        #expect(failure(tooLong) == .unexpectedToken(Calculator.limitToken))
        #expect(!Calculator.isLikelyExpression(tooLong))
        // 앞뒤 공백은 길이에 넣지 않는다
        #expect(value(String(repeating: " ", count: 600) + "1+1") == 2)
    }

    @Test func nestingDepthLimit() {
        let shallow = String(repeating: "(", count: Calculator.maxDepth - 1) + "1" + String(repeating: ")", count: Calculator.maxDepth - 1)
        #expect(value(shallow) == 1)
        let deep = String(repeating: "(", count: 150) + "1" + String(repeating: ")", count: 150)
        #expect(failure(deep) == .unexpectedToken(Calculator.limitToken))
        #expect(failure(String(repeating: "-", count: 200) + "1") == .unexpectedToken(Calculator.limitToken))
        #expect(failure(String(repeating: "2^", count: 150) + "2") == .unexpectedToken(Calculator.limitToken))
        #expect(failure(String(repeating: "√", count: 150) + "1") == .unexpectedToken(Calculator.limitToken))
        #expect(value(String(repeating: "sqrt ", count: 50) + "1") == 1)
    }

    @Test func longFlatChainsDoNotOverflow() {
        let sum = String(repeating: "1+", count: 249) + "1"
        #expect(value(sum) == 250)
        let product = String(repeating: "1*", count: 249) + "1"
        #expect(value(product) == 1)
        let mixed = String(repeating: "2*3-", count: 124) + "1"
        #expect(value(mixed) == -733)  // 6 - 6×123 - 1
    }

    /// 아무렇게나 이어 붙인 조각으로 멈춤(인덱스 범위 초과·스택 넘침) 없이 값 또는 오류가 나오는지
    @Test func randomTokenSoupNeverCrashes() {
        let pieces = ["1", "0", "9", ".", ",", "e", "x", "mod", "pi", "π", "sqrt", "√", "max", "log2", "sin", "(", ")",
                      "+", "-", "−", "*", "**", "/", "^", "%", "!", "°", " ", "×", "foo", "1,234", "1e3", "xpi", ",5"]
        var state: UInt64 = 0x5EED
        func next() -> Int {
            // SplitMix64 (결정적 의사 난수)
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int(truncatingIfNeeded: (z ^ (z >> 31)) >> 1)
        }
        for _ in 0..<3000 {
            let text = (0..<(next() % 12 + 1)).map { _ in pieces[next() % pieces.count] }.joined()
            switch Calculator.calculate(text, angleUnit: next() % 2 == 0 ? .radians : .degrees) {
            case .success(let result):
                #expect(result.value.isFinite, "\(text)")
                #expect(result.formatted.replacingOccurrences(of: ",", with: "") == result.plain, "\(text)")
            case .failure(let error):
                #expect(!error.message.isEmpty, "\(text)")
            }
            _ = Calculator.isLikelyExpression(text)
        }
    }
}

@Suite("Calculator 표시 형식")
struct CalculatorFormatTests {
    @Test func removesFloatingPointNoise() {
        #expect(Calculator.format(0.1 + 0.2, grouping: true) == "0.3")
        #expect(Calculator.format(1.0 / 3, grouping: true) == "0.3333333333")
        #expect(Calculator.format(2.0 / 3, grouping: true) == "0.6666666667")
        #expect(Calculator.format(2.0.squareRoot(), grouping: true) == "1.4142135624")
        #expect(Calculator.format(0.99999999999, grouping: true) == "1")
        #expect(Calculator.format(9.99999999999, grouping: true) == "10")
        #expect(Calculator.format(1.1 * 1.1, grouping: true) == "1.21")
    }

    @Test(arguments: [
        (0.0, "0"),
        (42.0, "42"),
        (100.0, "100"),
        (999.0, "999"),
        (1000.0, "1,000"),
        (1234567.891, "1,234,567.891"),
        (123456789012345.0, "123,456,789,012,345"),
        (0.5, "0.5"),
        (1e-9, "0.000000001"),
        (0.0000123, "0.0000123"),
    ])
    func groupedFormatting(input: Double, expected: String) {
        #expect(Calculator.format(input, grouping: true) == expected)
    }

    @Test func plainFormattingHasNoSeparators() {
        #expect(Calculator.format(1234567.891, grouping: false) == "1234567.891")
        #expect(Calculator.format(1000, grouping: false) == "1000")
        #expect(Calculator.format(-1234.5, grouping: false) == "-1234.5")
        #expect(Calculator.format(1234.56789012345, grouping: false) == "1234.5678901235")
    }

    @Test func negativeAndNegativeZero() {
        #expect(Calculator.format(-0.0, grouping: true) == "0")
        #expect(Calculator.format(-1234.5, grouping: true) == "-1,234.5")
        #expect(Calculator.format(-0.25, grouping: true) == "-0.25")
        #expect(Calculator.format(-123.0, grouping: true) == "-123")
        #expect(Calculator.format(-1.5e20, grouping: true) == "-1.5e+20")
        #expect(value("-0") == 0)
        #expect(value("-0")?.sign == .plus)
    }

    @Test(arguments: [
        (1e20, "1e+20"),
        (1.5e20, "1.5e+20"),
        (1e15, "1e+15"),
        (2.5e100, "2.5e+100"),
        (1.234567890123e18, "1.2345678901e+18"),
        (7.257415615307994e306, "7.2574156153e+306"),
    ])
    func scientificForLargeValues(input: Double, expected: String) {
        #expect(Calculator.format(input, grouping: true) == expected)
        #expect(Calculator.format(input, grouping: false) == expected)
    }

    @Test(arguments: [
        (1e-12, "1e-12"),
        (1.23456789012e-12, "1.2345678901e-12"),
        (5e-10, "5e-10"),
        (1.5e-300, "1.5e-300"),
    ])
    func scientificForSmallValues(input: Double, expected: String) {
        #expect(Calculator.format(input, grouping: true) == expected)
    }

    @Test func roundingUpToThresholdSwitchesToScientific() {
        #expect(Calculator.format(999_999_999_999_999.9, grouping: true) == "1e+15")
        #expect(Calculator.format(999_999_999_999_999, grouping: true) == "999,999,999,999,999")
    }

    @Test func calculateBuildsBothStrings() throws {
        let result = try Calculator.calculate("1,000,000/8 + 0.5").get()
        #expect(result == CalculationResult(value: 125000.5, formatted: "125,000.5", plain: "125000.5"))
        let noisy = try Calculator.calculate("0.1+0.2").get()
        #expect(noisy.value == 0.1 + 0.2)
        #expect(noisy.formatted == "0.3")
        #expect(noisy.plain == "0.3")
        #expect(Calculator.calculate("1/0") == .failure(.divisionByZero))
        #expect(try Calculator.calculate("asin(1)", angleUnit: .degrees).get().formatted == "90")
        #expect(try Calculator.calculate("2^70").get().formatted == "1.1805916207e+21")
    }
}

@Suite("Calculator 수식 판별")
struct CalculatorLikelyExpressionTests {
    @Test(arguments: [
        "1+1", "2*3", "10-3", "100-25", "1/2", "0.5*2", "1.5-0.5", "sqrt(16)", "sqrt 16", "2pi",
        "50%", "5!", "90°", "10 mod 3", "3x4", "-(2+3)", "1,234*2", "2^10", "max(1,2)", "2(3)",
        "200 + 10%", "  7 * 6  ", "0-1",
    ])
    func likelyExpressions(text: String) {
        #expect(Calculator.isLikelyExpression(text))
    }

    @Test(arguments: ["1/0", "sqrt(-1)", "171!", "10 mod 0"])
    func evaluationErrorsStillCountAsLikely(text: String) {
        #expect(Calculator.isLikelyExpression(text))
        #expect(failure(text) != nil)
    }

    @Test(arguments: ["", "   ", "42", "-5", "+3", "(5)", "-(5)", "pi", "e", "π", "1e3", "1,234", "3.14"])
    func bareValuesAreNotLikely(text: String) {
        #expect(!Calculator.isLikelyExpression(text))
    }

    @Test(arguments: [
        "010-1234-5678", "010-1234", "02-123", "2026-10-21", "2026-1-5", "010 1234 5678", "05 - 3", "123-456-7890",
        "10/21/2026", "2026/10/21", "1.2.3", "2026.10.21",
    ])
    func phoneNumbersDatesAndVersionsAreNotLikely(text: String) {
        #expect(!Calculator.isLikelyExpression(text))
    }

    /// 하이픈이 여럿이어도 날짜·전화번호 모양이 아니면 뺄셈이다
    @Test(arguments: ["10-3-2", "10 - 3 - 2", "100-20-5", "1-2-3", "2026 - 10 - 21"])
    func chainedSubtractionIsLikely(text: String) {
        #expect(Calculator.isLikelyExpression(text))
    }

    @Test(arguments: [
        "safari", "xcode", "max", "sin", "mod", "x", "hello world", "3d", "1password", "Calculator",
        "(1+2", "1+", "카카오톡", "foo(1)",
    ])
    func wordsAndBrokenInputAreNotLikely(text: String) {
        #expect(!Calculator.isLikelyExpression(text))
    }
}

@Suite("Calculator 통화 기호와 추가 함수")
struct CalculatorCurrencyAndFunctionTests {
    @Test(arguments: [
        ("$1,200*3", 3600.0),
        ("₩5,000+3,000", 8000.0),
        ("€10 + £5", 15.0),
        ("¥100/4", 25.0),
        ("5,000원+3,000원", 8000.0),
        ("$ 2 + $ 3", 5.0),
        ("(₩1,000)*2", 2000.0),
    ])
    func currencySymbolsAreIgnored(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test func currencyExpressionsAreLikelyButBareAmountsAreNot() {
        #expect(Calculator.isLikelyExpression("$1,200*3"))
        #expect(Calculator.isLikelyExpression("₩5,000+3,000원"))
        #expect(!Calculator.isLikelyExpression("$5"))
        #expect(!Calculator.isLikelyExpression("5,000원"))
    }

    @Test func wonIsOnlySkippedRightAfterANumber() {
        // 수 뒤가 아닌 "원"은 여전히 쓸 수 없는 문자다 (낱말 "원" 이 든 글을 계산식으로 보지 않게)
        #expect(failure("원+1") == .unexpectedCharacter("원"))
        #expect(!Calculator.isLikelyExpression("원"))
    }

    @Test func inverseHyperbolicFunctions() {
        #expect(isClose(value("asinh(1)"), Foundation.asinh(1)))
        #expect(isClose(value("acosh(2)"), Foundation.acosh(2)))
        #expect(isClose(value("atanh(0.5)"), Foundation.atanh(0.5)))
        // 역쌍곡함수는 각도가 아니라 도 모드에서도 같다
        #expect(isClose(value("asinh(1)", .degrees), Foundation.asinh(1)))
        #expect(failure("acosh(0)") == .notFinite)
    }

    @Test(arguments: [
        ("rint(2.5)", 2.0), ("rint(3.5)", 4.0), ("rint(-2.5)", -2.0), ("rint(2.4)", 2.0),
        ("near(0.5)", 0.0), ("near(1.5)", 2.0), ("near 7.6", 8.0),
    ])
    func roundsHalfToEven(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test func degreeRadianConversionIgnoresAngleUnit() {
        #expect(isClose(value("dtor(180)"), Double.pi))
        #expect(isClose(value("rtod(pi)"), 180))
        #expect(isClose(value("dtor(90)", .degrees), Double.pi / 2))
        #expect(isClose(value("rtod(1)", .degrees), 180 / Double.pi))
        #expect(Calculator.isLikelyExpression("dtor 45"))
    }
}
