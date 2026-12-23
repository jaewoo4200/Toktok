import Foundation
import Testing
@testable import ToktokCore

private func value(_ expression: String, _ unit: AngleUnit) -> Double? {
    try? Calculator.evaluate(expression, angleUnit: unit).get()
}

private func failure(_ expression: String, _ unit: AngleUnit) -> CalculatorError? {
    if case .failure(let error) = Calculator.evaluate(expression, angleUnit: unit) { return error }
    return nil
}

private func isClose(_ actual: Double?, _ expected: Double, tolerance: Double = 1e-9) -> Bool {
    guard let actual else { return false }
    return abs(actual - expected) <= tolerance * max(1, abs(expected))
}

private let half = 0.5.squareRoot() // sin 45° = cos 45°

/// 각도 단위 추론: 사용자가 `sin 45` 에서 0.7071 을, `sin(pi/2)` 에서 1 을 기대한다는 데서 출발한다.
/// - 단위가 붙지 않은 수는 설정 단위(도 또는 라디안)로 본다.
/// - 도 모드에서도 π·τ 가 든 각도(`pi/2`, `2pi`, `45*pi/180`)는 라디안으로 본다. 수를 π 로 나눈 값(`180/pi`)은 그냥 수다.
/// - `°`·`도`·`deg`, `rad`·`라디안` 을 붙이면 어느 모드에서든 그 단위다.
/// - `dtor`·`rtod`·역삼각함수의 결과는 자기 단위를 기억한다 (`sin dtor 45` 가 두 모드에서 같다).
@Suite("Calculator 각도 단위 추론")
struct CalculatorAngleInferenceTests {
    @Test(arguments: [
        ("sin 45", 0.5.squareRoot()), ("cos 60", 0.5), ("tan 45", 1.0), ("sin 30", 0.5), ("sin 90", 1.0), ("cos 45", 0.5.squareRoot()),
    ])
    func plainNumbersAreDegreesInDegreeMode(expression: String, expected: Double) {
        #expect(isClose(value(expression, .degrees), expected))
    }

    @Test(arguments: [
        ("sin(pi/2)", 1.0), ("cos(pi)", -1.0), ("cos 2pi", 1.0), ("tan(pi/4)", 1.0), ("sin(pi/6)", 0.5),
        ("sin(45*pi/180)", 0.5.squareRoot()), ("sin(τ/4)", 1.0), ("cos(π/3)", 0.5), ("sin(-pi/2)", -1.0),
        ("sin(pi/2 + pi/2)", 0.0), ("cos(0.5pi)", 0.0), ("sin(pi*0.5)", 1.0),
    ])
    func anglesWrittenWithPiAreRadiansEvenInDegreeMode(expression: String, expected: Double) {
        #expect(isClose(value(expression, .degrees), expected), "도 모드")
        #expect(isClose(value(expression, .radians), expected), "라디안 모드")
    }

    @Test func piHintDoesNotLeakIntoPlainNumbers() {
        // π 로 나눈 값은 각도 환산 계수라 그냥 수다: 1 라디안을 도로 바꿔 넣은 것
        #expect(isClose(value("sin(180/pi)", .degrees), Foundation.sin(1)))
        // 근삿값으로 적은 수는 π 가 아니다
        #expect(isClose(value("sin(3.14159)", .degrees), Foundation.sin(3.14159 * .pi / 180)))
        // 각도의 비와 π 의 음수 거듭제곱(= π 로 나눈 값)도 그냥 수다
        #expect(isClose(value("sin(pi/pi)", .degrees), Foundation.sin(Double.pi / 180)))
        #expect(isClose(value("sin(180*pi^-1)", .degrees), Foundation.sin(1)))
        // 함수에 넣어 나온 값은 그냥 수다
        #expect(isClose(value("sin(sqrt(pi))", .degrees), Foundation.sin(Double.pi.squareRoot() * .pi / 180)))
        // 삼각함수 밖에서 π 는 그냥 수
        #expect(isClose(value("pi", .degrees), .pi))
        #expect(isClose(value("pi/2", .degrees), .pi / 2))
        #expect(isClose(value("2*pi*5", .degrees), 10 * .pi))
        #expect(isClose(value("sin(30)*pi", .degrees), 0.5 * .pi))
    }

    @Test func productsAndPowersOfPiStayRadians() {
        // π 를 곱하거나 거듭제곱한 값은 여전히 라디안으로 적은 수다: 어느 설정에서든 같은 값
        for unit in AngleUnit.allCases {
            #expect(isClose(value("sin(pi^2)", unit), Foundation.sin(Double.pi * Double.pi)), "\(unit)")
            #expect(isClose(value("sin(pi*pi)", unit), Foundation.sin(Double.pi * Double.pi)), "\(unit)")
            #expect(isClose(value("cos(2pi^2)", unit), Foundation.cos(2 * Double.pi * Double.pi)), "\(unit)")
        }
        // 보일 때는 그냥 수
        #expect(isClose(value("pi^2", .degrees), Double.pi * Double.pi))
        #expect(isClose(value("pi*pi", .degrees), Double.pi * Double.pi))
    }

    @Test func zeroCrossingsStayExactWithPiInDegreeMode() {
        #expect(value("sin pi", .degrees) == 0)
        #expect(value("sin(2pi)", .degrees) == 0)
        #expect(value("cos(pi/2)", .degrees) == 0)
        #expect(failure("tan(pi/2)", .degrees) == .notFinite)
    }
}

@Suite("Calculator 각도 단위 표기")
struct CalculatorAngleNotationTests {
    @Test(arguments: [
        "sin 45°", "sin 45도", "sin 45 도", "sin 45deg", "sin 45 deg", "sin 45 degrees", "sin(45 degree)", "sin(45도)",
        "sin 45º", "sin 45˚", "SIN 45 DEG",
    ])
    func degreeMarksWorkInBothModes(expression: String) {
        for unit in AngleUnit.allCases {
            #expect(isClose(value(expression, unit), half), "\(expression) \(unit)")
        }
    }

    @Test(arguments: [
        "sin 1.5rad", "sin 1.5 rad", "sin(1.5 radians)", "sin(1.5 radian)", "sin 1.5 라디안", "sin 1.5라디안",
    ])
    func radianMarksWorkInBothModes(expression: String) {
        for unit in AngleUnit.allCases {
            #expect(isClose(value(expression, unit), Foundation.sin(1.5)), "\(expression) \(unit)")
        }
    }

    @Test func markedAngleAloneIsShownInTheSettingUnit() {
        #expect(value("45도", .degrees) == 45)
        #expect(isClose(value("45도", .radians), .pi / 4))
        #expect(isClose(value("180 deg", .radians), .pi))
        #expect(value("1 rad", .radians) == 1)
        #expect(isClose(value("1 rad", .degrees), 180 / .pi))
        #expect(isClose(value("pi rad", .degrees), 180))
        #expect(isClose(value("pi 라디안", .degrees), 180))
    }

    @Test func mixedUnitsAreAddedInOneUnit() {
        #expect(isClose(value("90° + pi/2", .degrees), 180))
        #expect(isClose(value("90° + pi/2", .radians), .pi))
        #expect(isClose(value("pi/2 - 90°", .degrees), 0))
        for unit in AngleUnit.allCases {
            #expect(value("sin(90° + pi/2)", unit) == 0, "\(unit)")
            #expect(isClose(value("sin(2*45°)", unit), 1), "\(unit)")
            #expect(isClose(value("sin(90°/2)", unit), half), "\(unit)")
            #expect(isClose(value("sin(-45°)", unit), -half), "\(unit)")
            #expect(isClose(value("sin(30도 + 15도)", unit), half), "\(unit)")
            #expect(isClose(value("sin 45° + cos 45°", unit), 2 * half), "\(unit)")
        }
    }

    @Test func wordMarksNeedAnOperandBeforeThem() {
        #expect(failure("도+1", .degrees) == .unexpectedCharacter("도"))
        #expect(failure("deg", .degrees) == .unknownIdentifier("deg"))
        #expect(failure("2 + rad", .degrees) == .unknownIdentifier("rad"))
        #expect(failure("라디안", .degrees) == .unexpectedCharacter("라"))
        // 다른 한글은 여전히 쓸 수 없다
        #expect(failure("sin 45분", .degrees) == .unexpectedCharacter("분"))
    }

    @Test func wordMarkAloneIsNotALikelyExpression() {
        // 낱말 단위만 붙은 수는 검색어일 수 있어 키워드 없이는 계산 줄을 띄우지 않는다 (`= 45도` 로는 계산된다)
        for text in ["45도", "45 deg", "1.5 rad", "30 라디안", "도", "deg"] {
            #expect(!Calculator.isLikelyExpression(text), "\(text)")
        }
        for text in ["sin 45도", "sin 45 deg", "cos 1.5rad", "45도 + 45도", "45°"] {
            #expect(Calculator.isLikelyExpression(text), "\(text)")
        }
    }
}

@Suite("Calculator 각도 변환 함수")
struct CalculatorAngleConversionTests {
    @Test func conversionResultsRememberTheirUnit() {
        for unit in AngleUnit.allCases {
            #expect(isClose(value("sin dtor 45", unit), half), "\(unit)")
            #expect(isClose(value("sin(dtor(45))", unit), half), "\(unit)")
            #expect(value("sin rtod pi", unit) == 0, "\(unit)")
            #expect(isClose(value("cos(rtod(pi/3))", unit), 0.5), "\(unit)")
        }
    }

    @Test func conversionsDoNotConvertTwice() {
        for unit in AngleUnit.allCases {
            #expect(isClose(value("dtor(45°)", unit), .pi / 4), "\(unit)")
            #expect(isClose(value("rtod(45°)", unit), 45), "\(unit)")
            #expect(isClose(value("rtod(pi/2)", unit), 90), "\(unit)")
            #expect(isClose(value("rtod(asin 1)", unit), 90), "\(unit)")
            #expect(isClose(value("dtor(asin 1)", unit), .pi / 2), "\(unit)")
            #expect(isClose(value("dtor(1.5 rad)", unit), 1.5), "\(unit)")
        }
        // 단위가 없는 수는 전처럼 바꾼다
        #expect(isClose(value("dtor(180)", .degrees), .pi))
        #expect(isClose(value("rtod(1)", .radians), 180 / .pi))
    }

    @Test func inverseTrigResultsRoundTrip() {
        for unit in AngleUnit.allCases {
            #expect(isClose(value("sin(asin(0.5))", unit), 0.5), "\(unit)")
            #expect(isClose(value("cos(acos 0.5)", unit), 0.5), "\(unit)")
            #expect(isClose(value("tan atan 1", unit), 1), "\(unit)")
        }
        #expect(isClose(value("asin(1) + pi/2", .degrees), 180))
        #expect(isClose(value("asin(1) + 90°", .radians), .pi))
    }
}

@Suite("Calculator 각도 단위 안내")
struct CalculatorAngleNoteTests {
    @Test func noteAppearsOnlyWhenTheUnitChangesTheResult() {
        #expect(Calculator.angleNote(for: "sin 45", angleUnit: .degrees) == AngleNote(unit: .degrees, alternative: "0.8509035245"))
        #expect(Calculator.angleNote(for: "sin 45", angleUnit: .radians) == AngleNote(unit: .radians, alternative: "0.7071067812"))
        #expect(Calculator.angleNote(for: "asin 1", angleUnit: .degrees) == AngleNote(unit: .degrees, alternative: "1.5707963268"))
        #expect(Calculator.angleNote(for: "45°", angleUnit: .radians) == AngleNote(unit: .radians, alternative: "45"))
        // 단위와 무관한 식에는 붙지 않는다
        for expression in ["1+2", "sin 45°", "sin(pi/2)", "sin 1.5 rad", "sqrt 2", "sinh 1", "sin 0", "pi", "1/0", "foo"] {
            #expect(Calculator.angleNote(for: expression, angleUnit: .degrees) == nil, "\(expression)")
        }
    }

    @Test func noteCoversOneSidedErrors() {
        // 도 모드에서만 정의되지 않는 값: 다른 단위의 결과를 알려 준다
        #expect(Calculator.angleNote(for: "tan 90", angleUnit: .degrees) == AngleNote(unit: .degrees, alternative: "-1.9952004122"))
        // 다른 단위에서는 계산되지 않으면 대안 없이 단위만
        #expect(Calculator.angleNote(for: "tan 90", angleUnit: .radians) == AngleNote(unit: .radians, alternative: nil))
    }

    @Test func unitNamesAndOpposites() {
        #expect(AngleUnit.degrees.displayName == "도")
        #expect(AngleUnit.radians.displayName == "라디안")
        #expect(AngleUnit.degrees.opposite == .radians)
        #expect(AngleUnit.radians.opposite == .degrees)
    }
}
