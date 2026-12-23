import Foundation
import Testing
@testable import ToktokCore

private func value(_ expression: String, _ unit: AngleUnit = .radians) -> Double? {
    try? Calculator.evaluate(expression, angleUnit: unit).get()
}

private func failure(_ expression: String, _ unit: AngleUnit = .radians) -> CalculatorError? {
    if case .failure(let error) = Calculator.evaluate(expression, angleUnit: unit) { return error }
    return nil
}

private func isClose(_ actual: Double?, _ expected: Double, tolerance: Double = 1e-9) -> Bool {
    guard let actual else { return false }
    return abs(actual - expected) <= tolerance * max(1, abs(expected))
}

/// 괄호 없이 쓴 함수 인수를 손으로 쓰는 표기대로 읽는다: `sin 2pi` 는 sin(2π), `sin pi/2` 는 sin(π/2).
@Suite("Calculator 괄호 없는 함수 인수")
struct CalculatorBareArgumentTests {
    @Test(arguments: [
        ("sin 2pi", 0.0), ("cos 2π", 1.0), ("cos 3pi", -1.0), ("sin 2 pi", 0.0),
        ("sqrt 2pi", (2 * Double.pi).squareRoot()), ("ln 2e", 1 + Foundation.log(2)), ("cos 2pi + 1", 2.0),
    ])
    func impliedProductWithAConstantStaysInsideTheArgument(expression: String, expected: Double) {
        #expect(isClose(value(expression), expected))
    }

    @Test func impliedProductWithParenthesesStaysInsideTheArgument() {
        #expect(value("sqrt 2(3+5)") == 4)
        for unit in AngleUnit.allCases {
            #expect(isClose(value("sin 2(30°)", unit), 0.75.squareRoot()), "\(unit)")
        }
    }

    @Test func writtenOperatorsAndOtherFunctionsStayOutside() {
        #expect(isClose(value("sin 2*pi"), Foundation.sin(2) * .pi))
        #expect(value("sqrt 16 + 9") == 13)
        #expect(isClose(value("sqrt 2 / 2"), 0.5.squareRoot()))
        #expect(isClose(value("2 sin 30°"), 1))
        #expect(isClose(value("sin 30° cos 30°"), 0.5 * 0.75.squareRoot()))
        #expect(isClose(value("sin 45 * 2", .degrees), 2.0.squareRoot()))
        #expect(isClose(value("sin 45 + 1", .degrees), 1 + 0.5.squareRoot()))
        // 괄호를 친 호출 뒤의 곱은 밖이다
        #expect(isClose(value("sin(30°)2"), 1))
        #expect(isClose(value("sqrt(16)pi"), 4 * .pi))
    }

    @Test(arguments: [
        ("sin pi/2", 1.0), ("cos pi/3", 0.5), ("tan pi/4", 1.0), ("sin 3pi/2", -1.0), ("cos -pi/3", 0.5),
        ("sin π/6", 0.5), ("cos τ/4", 0.0), ("sin pi/2 + 1", 2.0), ("2 sin pi/6", 1.0),
    ])
    func piFractionIsOneAngleForTrigFunctions(expression: String, expected: Double) {
        for unit in AngleUnit.allCases {
            #expect(isClose(value(expression, unit), expected), "\(unit)")
        }
    }

    @Test func piFractionRuleIsOnlyForAnglesWrittenWithPi() {
        #expect(isClose(value("sqrt pi/2"), Double.pi.squareRoot() / 2))
        #expect(isClose(value("ln pi/2"), Foundation.log(Double.pi) / 2))
        #expect(isClose(value("sin e/2"), Foundation.sin(M_E) / 2))
        #expect(isClose(value("sin 45/2", .degrees), 0.5.squareRoot() / 2))
        #expect(isClose(value("sin 1/2"), Foundation.sin(1) / 2))
        // 분모가 상수·함수로 시작하면 전처럼 나눗셈이 밖이다
        #expect(isClose(value("sin pi/e"), 0))
    }

    @Test(arguments: [
        ("sin pi/3^2", Foundation.sin(Double.pi / 9)), ("cos pi/3²", Foundation.cos(Double.pi / 9)), ("sin pi/2²", 0.5.squareRoot()),
        ("sin pi/3!", 0.5), ("sin pi/(2)", 1.0), ("sin pi/-2", -1.0), ("sin -pi/2", -1.0), ("cos pi/(1+2)", 0.5),
    ])
    func piFractionDivisorIsAWholeOperand(expression: String, expected: Double) {
        for unit in AngleUnit.allCases {
            #expect(isClose(value(expression, unit), expected), "\(expression) \(unit)")
        }
    }

    @Test func unitAfterAPiFractionBelongsToTheAngle() {
        for unit in AngleUnit.allCases {
            #expect(isClose(value("sin pi/2 rad", unit), 1), "\(unit)")
            #expect(isClose(value("cos pi/3 rad", unit), 0.5), "\(unit)")
            // (π/2)° 의 사인: 삼각함수의 결과에 단위가 붙지 않는다
            #expect(isClose(value("sin pi/2°", unit), Foundation.sin(Double.pi / 2 * .pi / 180)), "\(unit)")
            #expect(isClose(value("sin pi/2 deg", unit), Foundation.sin(Double.pi / 2 * .pi / 180)), "\(unit)")
            // 부호 붙은 분모도 같은 규칙
            #expect(isClose(value("sin pi/-2 rad", unit), -1), "\(unit)")
            #expect(isClose(value("cos pi/-3 rad", unit), 0.5), "\(unit)")
            #expect(isClose(value("sin pi/-2°", unit), -Foundation.sin(Double.pi / 2 * .pi / 180)), "\(unit)")
            // 괄호 안의 단위는 괄호 안 값의 것: 괄호 없는 꼴과 괄호 친 호출이 같은 값
            #expect(isClose(value("sin pi/(2 rad)", unit), value("sin(pi/(2 rad))", unit) ?? .nan), "\(unit)")
            #expect(isClose(value("sin pi/(2°)", unit), value("sin(pi/(2°))", unit) ?? .nan), "\(unit)")
        }
    }
}

@Suite("Calculator 표기 변형")
struct CalculatorNotationVariantTests {
    @Test(arguments: [
        ("arcsin 1", Double.pi / 2), ("arccos 1", 0.0), ("arctan 1", Double.pi / 4), ("ARCSIN(1)", Double.pi / 2),
        ("lg 100", 2.0), ("∛27", 3.0), ("∛(8)", 2.0), ("2∛8", 4.0),
    ])
    func functionAliases(expression: String, expected: Double) {
        #expect(isClose(value(expression), expected))
    }

    @Test func reciprocalTrigFunctions() {
        #expect(isClose(value("cot 45", .degrees), 1))
        #expect(isClose(value("sec 60", .degrees), 2))
        #expect(isClose(value("csc 30", .degrees), 2))
        #expect(value("cot 90", .degrees) == 0)
        #expect(isClose(value("cot(pi/4)"), 1))
        #expect(isClose(value("sec 60°"), 2))
        #expect(failure("cot 0", .degrees) == .notFinite)
        #expect(failure("sec 90", .degrees) == .notFinite)
        #expect(failure("csc 180", .degrees) == .notFinite)
        #expect(failure("csc(pi)") == .notFinite)
    }

    @Test(arguments: [
        ("2²", 4.0), ("2³", 8.0), ("2¹⁰", 1024.0), ("3²+4²", 25.0), ("-2²", -4.0), ("2⁻¹", 0.5), ("(1+2)²", 9.0), ("10⁰", 1.0),
    ])
    func superscriptExponents(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test func superscriptNeedsABase() {
        #expect(value("²") == nil)
        #expect(value("+²") == nil)
    }

    @Test func superscriptIsAClosedExponent() {
        // 뒤의 후위 연산자는 거듭제곱 결과에 붙는다 (`^` 로 적은 `2^2!` = 2^(2!) 와 다르다)
        #expect(value("2²!") == 24)
        #expect(value("3²!") == 362_880)
        #expect(isClose(value("2²%"), 0.04))
        #expect(value("2²³") == 8_388_608)
        #expect(value("2^3²") == 512)
        #expect(value("2²(3)") == 12)
        // 위첨자를 이어 쓴 `²⁻¹` 은 뜻이 분명하지 않아 오류
        #expect(failure("2²⁻¹") == .unexpectedToken("⁻¹"))
    }

    @Test(arguments: [
        ("１＋２", 3.0), ("２＊３", 6.0), ("（２＋３）×４", 20.0), ("１，０００＋１", 1001.0), ("８／２", 4.0), ("２＾１０", 1024.0),
        ("2–1", 1.0), ("2∗3", 6.0),
    ])
    func fullWidthAndLookAlikeCharacters(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test func fullWidthFunctionNames() {
        #expect(isClose(value("ｓｉｎ（９０°）"), 1))
    }

    @Test(arguments: [
        ("0x10", 16.0), ("0xff", 255.0), ("0XFF + 1", 256.0), ("0x1F", 31.0), ("2*0x10", 32.0), ("0x0", 0.0),
        ("10x10", 100.0), ("0 x 10", 0.0), ("0x 10", 0.0),
        // 곱셈 x 를 이어 쓴 글의 0 은 그냥 0 이다
        ("3x0x5", 0.0), ("10x0x10", 0.0), ("2x3x0x4", 0.0), ("1x0x1", 0.0),
        // 띄어 쓴 곱셈 뒤의 0x.. 는 16진수다
        ("2 x 0x10", 32.0), ("0x10 x 0x10", 256.0), ("0x10x2", 32.0),
    ])
    func hexadecimalNumbers(expression: String, expected: Double) {
        #expect(value(expression) == expected)
    }

    @Test func hexNumberAloneIsNotALikelyExpression() {
        #expect(!Calculator.isLikelyExpression("0x10"))
        #expect(Calculator.isLikelyExpression("0x10+1"))
    }

    @Test(arguments: [
        ("log(1,000)", 3.0), ("max(1,000,2)", 1000.0), ("sqrt(1,000,000)", 1000.0), ("sqrt(1,024)", 32.0), ("max(sqrt(1,024), 2)", 32.0),
        ("max(1,234)", 234.0), ("log(8,2)", 3.0), ("min(5,0)", 0.0), ("max(2,100)", 100.0), ("1,000+1", 1001.0),
    ])
    func groupingCommaInsideCallParentheses(expression: String, expected: Double) {
        #expect(isClose(value(expression), expected))
    }

    @Test func trailingEqualsSignIsIgnored() {
        #expect(value("2+2=") == 4)
        #expect(value("2+2 = ") == 4)
        #expect(isClose(value("sin 90° ="), 1))
        #expect(Calculator.isLikelyExpression("2+2="))
        #expect(failure("=") == .unexpectedCharacter("="))
        #expect(failure("2+2==") == .unexpectedCharacter("="))
        #expect(failure("2=2") == .unexpectedCharacter("="))
        // 결과 줄에 보일 식에서도 끝의 = 를 뗀다
        #expect(Calculator.trimmedExpression(" 2+3= ") == "2+3")
        #expect(Calculator.trimmedExpression("2+3 ＝") == "2+3")
        #expect(Calculator.trimmedExpression("=") == "=")
        #expect(Calculator.trimmedExpression("2+3") == "2+3")
    }

    @Test(arguments: ["010–1234–5678", "０１０-１２３４-５６７８", "２０２６－１０－２１", "2026–10–21", "１０/２１/２０２６", "010−1234−5678"])
    func phoneNumbersAndDatesInLookAlikeCharactersAreNotExpressions(text: String) {
        #expect(!Calculator.isLikelyExpression(text))
    }

    @Test func angleMarkCannotBeRepeated() {
        for unit in AngleUnit.allCases {
            #expect(failure("45°°", unit) == .unexpectedToken("°"), "\(unit)")
            #expect(failure("sin 45° deg", unit) == .unexpectedToken("deg"), "\(unit)")
            // 괄호로 감싸도 이미 단위가 붙은 각도에는 다시 붙일 수 없다
            #expect(failure("(45°) rad", unit) == .unexpectedToken("rad"), "\(unit)")
            #expect(failure("(1 rad)도", unit) == .unexpectedToken("°"), "\(unit)")
            #expect(failure("(asin 1)°", unit) == .unexpectedToken("°"), "\(unit)")
            #expect(failure("(45°)°", unit) == .unexpectedToken("°"), "\(unit)")
        }
        // 단위를 아는 수(π, dtor 의 결과)에는 단위를 붙일 수 있다: 그 수를 그 단위로 읽는다
        #expect(isClose(value("(pi/2)°", .degrees), .pi / 2))
        #expect(isClose(value("(pi) rad", .degrees), 180))
        #expect(isClose(value("(dtor 45)°", .degrees), .pi / 4))
    }
}

/// 단위를 적은 식은 각도 단위 설정과 무관하게 같은 값이어야 한다.
@Suite("Calculator 단위를 적은 식")
struct CalculatorExplicitUnitTests {
    @Test(arguments: [
        "sinh 45°", "cosh 90°", "sin 45°^2", "sqrt 45°", "45°^2", "exp(30도)", "sin 1e20°", "cos 1e20°", "sin 720°",
        "sin(45° + 45°)", "tan(pi/4)", "sin 1.5 rad", "90°/45°", "cos(60 deg) * 2", "sin dtor 45", "ln(180° / pi)",
    ])
    func resultDoesNotDependOnTheSetting(expression: String) throws {
        let inRadians = try #require(value(expression, .radians), "\(expression) 라디안")
        let inDegrees = try #require(value(expression, .degrees), "\(expression) 도")
        #expect(isClose(inDegrees, inRadians), "\(expression): 도 \(inDegrees) 라디안 \(inRadians)")
    }

    @Test func knownValues() {
        #expect(isClose(value("sinh 45°", .degrees), Foundation.sinh(.pi / 4)))
        #expect(isClose(value("45°^2", .degrees), (Double.pi / 4) * (Double.pi / 4)))
        #expect(isClose(value("sin 45°^2", .degrees), Foundation.sin((Double.pi / 4) * (Double.pi / 4))))
        #expect(isClose(value("90°/45°", .degrees), 2))
        // 큰 도 각도는 360 으로 나눈 나머지로 계산한다: 10^20 mod 360 = 280
        #expect(isClose(value("sin 1e20°", .radians), Foundation.sin(280 * .pi / 180)))
    }

    @Test func angleValuesAreShownInTheSettingUnit() {
        #expect(value("30° + 15°", .degrees) == 45)
        #expect(isClose(value("30° + 15°", .radians), .pi / 4))
        #expect(value("2 * 45°", .degrees) == 90)
        #expect(value("45° + 15", .degrees) == 60)
        #expect(value("370° mod 360", .degrees) == 10)
        #expect(value("round(45.4°)", .degrees) == 45)
        #expect(value("abs(-45°)", .degrees) == 45)
        #expect(value("max(30°, 45°)", .degrees) == 45)
        // 각도 값이 끼면 모두 한 단위의 각도로 맞춰 비교한다 (단위 없는 수는 설정 단위의 각도)
        #expect(isClose(value("max(30°, pi/2)", .degrees), 90))
        #expect(isClose(value("max(30°, pi/2)", .radians), .pi / 2))
        #expect(value("max(45°, 1)", .degrees) == 45)
        #expect(value("max(45°, -1)", .degrees) == 45)
        #expect(isClose(value("min(45°, pi)", .degrees), 45))
        #expect(isClose(value("max(1 rad, 45°)", .degrees), 180 / .pi))
        #expect(isClose(value("sin(max(45°, 1))", .degrees), 0.5.squareRoot()))
        #expect(isClose(value("10 mod 45°", .degrees), 10))
        #expect(isClose(value("100 mod 45°", .degrees), 10))
        #expect(isClose(value("15 + 45°", .degrees), 60))
    }

    @Test func numbersThatKnowTheirUnitCalculateAsWritten() {
        // dtor·rtod 의 결과와 π 는 삼각함수 밖에서는 그냥 수다: 서로 계산할 때 단위를 맞추지 않는다 (두 설정에서 같다)
        for unit in AngleUnit.allCases {
            #expect(isClose(value("dtor dtor 45", unit), 45 * .pi / 180 * .pi / 180), "\(unit)")
            #expect(isClose(value("rtod rtod 1", unit), 180 / .pi * 180 / .pi), "\(unit)")
            #expect(isClose(value("dtor pi", unit), .pi * .pi / 180), "\(unit)")
            #expect(isClose(value("dtor 45 + rtod 1", unit), .pi / 4 + 180 / .pi), "\(unit)")
            #expect(isClose(value("dtor 90 / rtod 1", unit), (.pi / 2) / (180 / .pi)), "\(unit)")
            #expect(isClose(value("rtod 1 + pi", unit), 180 / .pi + .pi), "\(unit)")
            #expect(isClose(value("rtod 1 / pi", unit), 180 / .pi / .pi), "\(unit)")
            #expect(isClose(value("pi / rtod 1", unit), .pi / (180 / .pi)), "\(unit)")
            #expect(isClose(value("max(dtor 45, rtod 1)", unit), 180 / .pi), "\(unit)")
            #expect(isClose(value("rtod 2 mod dtor 1", unit), (360 / Double.pi).truncatingRemainder(dividingBy: .pi / 180)), "\(unit)")
            #expect(isClose(value("max(rtod 1, dtor 90)", unit), 180 / .pi), "\(unit)")
        }
    }

    /// 단위가 섞인 합·min·max 는 항의 순서나 괄호 위치와 무관하게 같은 값이어야 한다.
    @Test(arguments: [
        ["pi/4 + 1 + 45°", "1 + 45° + pi/4", "pi/4 + (1 + 45°)", "(pi/4 + 1) + 45°", "45° + pi/4 + 1"],
        ["dtor 45 + rtod 1 + 45°", "45° + dtor 45 + rtod 1", "rtod 1 + 45° + dtor 45", "45° + (dtor 45 + rtod 1)"],
        ["90° + pi/2", "pi/2 + 90°"],
        ["max(max(pi/4, 1), 45°)", "max(pi/4, 1, 45°)", "max(45°, 1, pi/4)", "max(pi/4, max(1, 45°))"],
        ["min(pi, 90°, 100)", "min(100, pi, 90°)", "min(min(pi, 100), 90°)"],
        ["90° + (1 mod pi)", "(1 mod pi) + 90°", "90° + 1"],
        ["max(pi/4, 1) + 45°", "45° + max(pi/4, 1)", "1 + 45°"],
        ["45° - pi/4 - 1", "45° - (pi/4 + 1)", "-1 - pi/4 + 45°"],
    ])
    func mixedUnitExpressionsDoNotDependOnOrderOrGrouping(expressions: [String]) throws {
        for unit in AngleUnit.allCases {
            let reference = try #require(value(expressions[0], unit), "\(expressions[0]) \(unit)")
            for expression in expressions.dropFirst() {
                #expect(isClose(value(expression, unit), reference), "\(expression) vs \(expressions[0]) (\(unit)): \(String(describing: value(expression, unit))) vs \(reference)")
            }
        }
    }

    @Test func scalingAnAngleKeepsItAnAngle() {
        // 각도의 퍼센트, 각도에 π 를 곱했다 나눈 것, 각도의 곱을 다시 각도로 나눈 것: 단위를 적은 식이라 설정과 무관하다
        #expect(value("4500°%", .degrees) == 45)
        #expect(isClose(value("90°*pi/pi", .degrees), 90))
        #expect(isClose(value("90°*(pi/pi)", .degrees), 90))
        #expect(isClose(value("45°/pi*pi", .degrees), 45))
        for unit in AngleUnit.allCases {
            #expect(isClose(value("sin(4500°%)", unit), 0.5.squareRoot()), "\(unit)")
            #expect(isClose(value("cos(18000°%)", unit), -1), "\(unit)")
            #expect(isClose(value("sin(90°*pi/pi)", unit), 1), "\(unit)")
            #expect(isClose(value("sin(180°*pi/pi)", unit), 0), "\(unit)")
            #expect(isClose(value("sin(45°*45°/45°)", unit), 0.5.squareRoot()), "\(unit)")
            // min·max 의 동점은 인수 순서와 무관하다
            #expect(value("sin(max(180, rtod pi))", unit) == value("sin(max(rtod pi, 180))", unit), "\(unit)")
        }
        // 보통 퍼센트·나눗셈은 그대로다
        #expect(value("50%") == 0.5)
        #expect(value("200*10%") == 20)
        #expect(value("10/3") == 10.0 / 3.0)
        #expect(value("7/100") == 0.07)
    }

    @Test func mixedUnitKnownValues() {
        // 도 모드: 각도 값이 끼면 단위 없는 수는 도, π 는 라디안 각도로 읽는다
        #expect(isClose(value("pi/4 + 1 + 45°", .degrees), 91))
        #expect(isClose(value("dtor 45 + rtod 1 + 45°", .degrees), 45 + 180 / .pi + 45))
        #expect(isClose(value("max(pi/4, 1, 45°)", .degrees), 45))
        #expect(isClose(value("90° + (1 mod pi)", .degrees), 91))
        // 각도 값이 없으면 적힌 수 그대로다
        #expect(isClose(value("pi/4 + 1", .degrees), .pi / 4 + 1))
        #expect(isClose(value("max(pi/4, 1)", .degrees), 1))
        // 삼각함수는 π 와만 섞인 단위 없는 수를 라디안으로 읽는다
        for unit in AngleUnit.allCases {
            #expect(isClose(value("sin(pi/2 + 1)", unit), Foundation.sin(.pi / 2 + 1)), "\(unit)")
            #expect(isClose(value("sin((5pi) mod (2pi))", unit), 0), "\(unit)")
        }
    }
}

@Suite("Calculator 한 낱말 수식과 이어 계산")
struct CalculatorSingleWordAndContinuationTests {
    @Test func functionGluedToANumberIsASingleWord() {
        for text in ["exp1", "log2023", "round1", "max2", "sin45", "sqrt3", "abs1", " exp1 ", "ln2.5"] {
            #expect(Calculator.isSingleWordExpression(text), "\(text)")
            #expect(Calculator.isLikelyExpression(text), "\(text)")
        }
        for text in ["sin 45", "exp(1)", "1+2", "sin45+1", "log2 8", "2pi", "exp", "2024", "", "sin45°"] {
            #expect(!Calculator.isSingleWordExpression(text), "\(text)")
        }
    }

    @Test func singleWordExpressionsKeepFileSearch() {
        func skips(_ text: String) -> Bool {
            SearchPolicy.skipsFileSearch(for: ParsedQuery(raw: text, mode: .default, text: text))
        }
        #expect(!skips("exp1"))
        #expect(!skips("log2023"))
        #expect(!skips("round1"))
        #expect(skips("sin 45"))
        #expect(skips("exp(1)"))
        #expect(skips("1+2"))
        #expect(SearchPolicy.isCalculatorOnlyQuery("sin 45"))
        #expect(!SearchPolicy.isCalculatorOnlyQuery("sin45"))
        #expect(!SearchPolicy.isCalculatorOnlyQuery("hello"))
    }

    @Test(arguments: [
        ("2+3", "5"), ("0.1+0.2", "0.3"), ("1/3", "0.333333333333333"), ("sqrt 2", "1.4142135623731"), ("1234000*1", "1234000"),
        ("10^20", "1e+20"), ("1/3e9", "3.33333333333333e-10"), ("-5/2", "-2.5"), ("2-2", "0"),
        ("1/100000", "0.00001"), ("2/300000", "0.00000666666666666667"), ("-1/100000", "-0.00001"), ("5/10^9", "0.000000005"),
    ])
    func continuationKeepsFifteenSignificantDigits(expression: String, expected: String) throws {
        let result = try #require(try? Calculator.evaluate(expression).get())
        #expect(Calculator.continuationText(result) == expected)
        // 계산기가 그 문자열을 다시 읽는다
        #expect(isClose(value(expected), result, tolerance: 1e-14))
    }

    @Test func continuedCalculationsComeBackToTheExactValue() throws {
        let third = try #require(CalculatorContinuation.rewrite(previous: "1/3", current: "1/3=", keywords: ["="]))
        #expect(try Calculator.calculate(third + "*3").get().formatted == "1")
        let root = try #require(CalculatorContinuation.rewrite(previous: "= sqrt 2", current: "= sqrt 2=", keywords: ["="]))
        #expect(root.hasPrefix("= "))
        #expect(try Calculator.calculate(String(root.dropFirst(2)) + "^2").get().formatted == "2")
        let sine = try #require(CalculatorContinuation.rewrite(previous: "sin 45", current: "sin 45=", keywords: ["="], angleUnit: .degrees))
        #expect(try Calculator.calculate("asin " + sine, angleUnit: .degrees).get().formatted == "45")
        // 딱 떨어지는 값은 전과 같다
        #expect(CalculatorContinuation.rewrite(previous: "2+3", current: "2+3=", keywords: ["="]) == "5")
    }
}
