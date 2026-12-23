import Foundation

private typealias MathFunction = Calculator.MathFunction
private typealias BinaryOperator = Calculator.BinaryOperator
private typealias Instruction = Calculator.Instruction
private typealias Program = Calculator.Program

extension Calculator {
    /// 계산 중인 값. 수를 "어떤 단위로 적었는가" 에 따라 세 부분의 합으로 들고 다닌다: 단위 없이 적은 부분, 라디안으로 적은 부분, 도로 적은 부분.
    /// 덧셈·뺄셈이 부분별 합이라서, 단위가 섞인 식도 더하는 순서나 괄호 위치와 무관하게 같은 값이 된다.
    ///
    /// 읽는 규칙:
    /// - **각도 값** (`isQuantity`): 단위를 적은 수(`45°`, `45도`, `1.5 rad`)나 역삼각함수의 결과가 들어 있는 값. 통째로 각도다 —
    ///   단위 없는 부분은 설정 단위의 각도로 읽고(`45° + 15` 의 15), 삼각함수에는 각 부분의 단위대로, 다른 계산(`sinh 45°`, `45°^2`)에는
    ///   라디안 값으로, 결과로 보일 때는 설정 단위로 바꾼다. 그래서 단위를 적은 식은 설정과 무관하게 같은 값이 나온다.
    /// - **단위를 아는 수**: `π`·`τ` 와 `dtor`·`rtod` 의 결과만 든 값. 보일 때와 다른 계산에는 적힌 수 그대로이고(`dtor 45 + rtod 1`),
    ///   삼각함수만 그 단위를 본다 (`sin(pi/2)` 는 도 모드에서도 1, `sin dtor 45` 는 두 모드에서 같다).
    ///   각도 값과 섞이면 그때는 각도로 읽는다 (`90° + pi/2` = 180°).
    struct Value {
        /// 단위 없이 적은 부분
        var plain = 0.0
        /// 라디안으로 적은 부분 (π·τ, `rad`, dtor 의 결과, 라디안 모드의 역삼각함수)
        var radians = 0.0
        /// 도로 적은 부분 (`°`, rtod 의 결과, 도 모드의 역삼각함수)
        var degrees = 0.0
        /// 들어 있는 부분 (값이 0 이어도 그렇게 적었으면 들어 있다: `0°`)
        var parts: Parts = []
        /// 단위를 적은 각도 값이나 역삼각함수의 결과가 들어 있다
        var isQuantity = false

        struct Parts: OptionSet {
            let rawValue: Int
            static let plain = Parts(rawValue: 1)
            static let radians = Parts(rawValue: 2)
            static let degrees = Parts(rawValue: 4)
        }

        static func number(_ value: Double) -> Value {
            Value(plain: value, parts: .plain)
        }

        /// 한 단위로 적은 값. `isQuantity` 가 거짓이면 단위를 아는 수.
        static func angle(_ value: Double, _ unit: AngleUnit, isQuantity: Bool) -> Value {
            switch unit {
            case .radians: Value(radians: value, parts: .radians, isQuantity: isQuantity)
            case .degrees: Value(degrees: value, parts: .degrees, isQuantity: isQuantity)
            }
        }

        /// 적힌 수 그대로의 합
        var written: Double { plain + radians + degrees }
        /// 단위를 아는 부분이 있는지
        var hasUnit: Bool { !parts.isDisjoint(with: [.radians, .degrees]) }
        /// 도로 적은 수(rtod 의 결과)가 아닌지: 각도끼리의 곱·거듭제곱을 라디안 수로 남길 수 있는 값
        var isRadianNatured: Bool { isQuantity || !parts.contains(.degrees) }
        var isFinite: Bool { plain.isFinite && radians.isFinite && degrees.isFinite }

        func scaled(by factor: Double) -> Value {
            Value(plain: plain * factor, radians: radians * factor, degrees: degrees * factor, parts: parts, isQuantity: isQuantity)
        }

        /// 각 부분을 나눈다 (역수를 곱하지 않는다: `10/3` 의 마지막 자리가 달라진다)
        func divided(by divisor: Double) -> Value {
            Value(plain: plain / divisor, radians: radians / divisor, degrees: degrees / divisor, parts: parts, isQuantity: isQuantity)
        }

        func adding(_ other: Value, sign: Double) -> Value {
            Value(
                plain: plain + sign * other.plain, radians: radians + sign * other.radians, degrees: degrees + sign * other.degrees,
                parts: parts.union(other.parts), isQuantity: isQuantity || other.isQuantity
            )
        }
    }

    /// 후위식을 값 스택으로 계산한다 (재귀 없음). 모든 중간값이 유한해야 한다 (무한대·NaN → notFinite).
    struct Evaluator {
        let angleUnit: AngleUnit

        func run(_ program: Program) throws(CalculatorError) -> Double {
            var stack: [Value] = []
            stack.reserveCapacity(16)
            // 파서가 올바른 후위식만 만들지만, 만일을 대비해 빈 스택은 NaN (→ notFinite) 으로 둔다
            func pop() -> Value { stack.popLast() ?? .number(.nan) }

            for instruction in program.instructions {
                let result: Value
                switch instruction {
                case .push(let number):
                    result = .number(number)
                case .pushRadians(let number):
                    result = .angle(number, .radians, isQuantity: false)
                case .negate:
                    result = pop().scaled(by: -1)
                case .percent:
                    // 각 부분을 100 으로 나눈다: 각도의 퍼센트는 각도다 (`4500°%` = 45°)
                    result = pop().divided(by: 100)
                case .angleMark(let unit):
                    // 이미 단위가 붙은 각도 값에 단위를 또 붙일 수는 없다 (`(45°) rad`, `(asin 1)°`). π 같은 단위를 아는 수는 그 수에 단위를 붙인다 (`pi rad`).
                    let value = pop()
                    guard !value.isQuantity else { throw .unexpectedToken(unit == .degrees ? "°" : "rad") }
                    result = .angle(value.written, unit, isQuantity: true)
                case .factorial:
                    result = .number(try Self.factorial(numeric(pop())))
                case .binary(let op):
                    let b = pop()
                    let a = pop()
                    result = try binary(op, a, b)
                case .percentOf(let add):
                    // a ± b%: 각 부분에 같은 비율을 곱한다 (각도면 각도로 남는다)
                    let percentage = numeric(pop())
                    result = pop().scaled(by: add ? 1 + percentage / 100 : 1 - percentage / 100)
                case .call(let function, let count):
                    var arguments = [Value](repeating: .number(0), count: count)
                    for index in stride(from: count - 1, through: 0, by: -1) { arguments[index] = pop() }
                    result = try call(function, arguments)
                }
                guard result.isFinite else { throw .notFinite }
                stack.append(result)
            }
            guard stack.count == 1 else { throw .notFinite }
            let shown = displayed(stack[0])
            guard shown.isFinite else { throw .notFinite }
            return shown
        }

        // MARK: - 값을 읽는 법

        private static func convert(_ number: Double, from: AngleUnit, to: AngleUnit) -> Double {
            guard from != to else { return number }
            return to == .radians ? number * .pi / 180 : number * 180 / .pi
        }

        /// 통째로 각도로 읽은 값: 단위 없는 부분은 설정 단위의 각도다
        private func angle(_ value: Value, in unit: AngleUnit) -> Double {
            Self.convert(value.radians, from: .radians, to: unit)
                + Self.convert(value.degrees, from: .degrees, to: unit)
                + Self.convert(value.plain, from: angleUnit, to: unit)
        }

        /// 결과로 보이는 수: 각도 값은 설정 단위로, 그 밖에는 적힌 수
        private func displayed(_ value: Value) -> Double {
            value.isQuantity ? angle(value, in: angleUnit) : value.written
        }

        /// 각도가 아닌 계산에 쓰는 수: 각도 값은 라디안, 그 밖에는 적힌 수
        private func numeric(_ value: Value) -> Double {
            value.isQuantity ? angle(value, in: .radians) : value.written
        }

        /// 삼각함수 인수를 라디안으로. 단위 없는 부분은 각도 값이면 설정 단위, 단위를 아는 수 한 가지와만 섞였으면 그 단위(`pi/2 + 1` 의 1 은 라디안),
        /// 그 밖에는 설정 단위다. 도 부분은 360 으로 먼저 나눈 나머지(정확한 연산)를 바꿔 sin(3600°) 같은 오차를 줄인다.
        private func trigRadians(_ value: Value) -> Double {
            let plainUnit: AngleUnit
            if value.isQuantity || !value.hasUnit || value.parts.isSuperset(of: [.radians, .degrees]) {
                plainUnit = angleUnit
            } else {
                plainUnit = value.parts.contains(.radians) ? .radians : .degrees
            }
            let degreePart = value.degrees + (plainUnit == .degrees ? value.plain : 0)
            let radianPart = value.radians + (plainUnit == .radians ? value.plain : 0)
            return radianPart + degreePart.truncatingRemainder(dividingBy: 360) * .pi / 180
        }

        /// 설정 단위의 각도 값 (역삼각함수의 결과, 각도 값의 나머지·min·max·반올림)
        private func quantity(_ value: Double) -> Value {
            .angle(value, angleUnit, isQuantity: true)
        }

        /// 한 값에 대한 함수(abs, 반올림): 각도 값은 보이는 수(설정 단위)에, 단위를 아는 수 한 가지는 그 수에 적용하고 종류를 지킨다
        private func mapped(_ value: Value, _ transform: (Double) -> Double) -> Value {
            if value.isQuantity { return quantity(transform(angle(value, in: angleUnit))) }
            if value.parts == .radians { return .angle(transform(value.radians), .radians, isQuantity: false) }
            if value.parts == .degrees { return .angle(transform(value.degrees), .degrees, isQuantity: false) }
            return .number(transform(value.written))
        }

        // MARK: - 연산

        /// - 합·차: 부분별로 (순서·괄호와 무관).
        /// - 수를 곱하거나 수로 나누기: 각 부분에 (`2pi`, `90°/2`, `45*pi/180` 은 각도로 남는다).
        /// - 각도끼리의 곱과 각도의 양수 거듭제곱: 라디안 값으로 계산한 수이고 라디안으로 적은 수로 남는다 (`pi^2`, `45°^2`).
        /// - 각도의 비와 각도로 나눈 값: 그냥 수 (`90°/45°`, `180/pi`).
        /// - 나머지: 각도 값이 끼면 설정 단위의 각도로 맞춰 계산한다 (`370° mod 360`, `10 mod 45°`).
        /// 각도 값이 끼지 않은 계산은 모두 적힌 수로 한다.
        private func binary(_ op: BinaryOperator, _ a: Value, _ b: Value) throws(CalculatorError) -> Value {
            switch op {
            case .add:
                return a.adding(b, sign: 1)
            case .subtract:
                return a.adding(b, sign: -1)
            case .multiply:
                // 수(단위 없는 수, 또는 각도 값 옆의 π·dtor·rtod 결과)를 곱하면 각 부분에: `2pi`, `90°*pi/pi` = 90°
                if !b.hasUnit || (a.isQuantity && !b.isQuantity) { return a.scaled(by: b.written) }
                if !a.hasUnit || (b.isQuantity && !a.isQuantity) { return b.scaled(by: a.written) }
                return product(numeric(a) * numeric(b), of: a, b)
            case .divide:
                if !b.hasUnit || (a.isQuantity && !b.isQuantity) {
                    guard b.written != 0 else { throw .divisionByZero }
                    return a.divided(by: b.written)
                }
                guard a.hasUnit, b.isQuantity else {
                    // 수 ÷ 각도, 단위를 아는 수끼리의 비: 그냥 수 (`180/pi`, `1/45°`, `pi/pi`)
                    return .number(try Self.arithmetic(op, a.written, numeric(b)))
                }
                let ratio = try Self.arithmetic(op, angle(a, in: .radians), angle(b, in: .radians))
                // 각도 값의 비는 그냥 수 (`90°/45°`). 라디안 수(각도의 곱, π)를 각도 값으로 나눈 것은 라디안 수로 남는다 (`45°*45°/45°`).
                return a.isQuantity ? .number(ratio) : product(ratio, of: a, b)
            case .modulo:
                if a.isQuantity || b.isQuantity {
                    return quantity(try Self.arithmetic(op, angle(a, in: angleUnit), angle(b, in: angleUnit)))
                }
                let remainder = try Self.arithmetic(op, a.written, b.written)
                // 단위를 아는 수 한 가지를 나눈 나머지는 그 단위를 이어 간다 (`5pi mod 2pi`)
                return mapped(a) { _ in remainder }
            case .power:
                let exponent = numeric(b)
                let result = try Self.arithmetic(op, numeric(a), exponent)
                return a.hasUnit && exponent > 0 ? product(result, of: a, a) : .number(result)
            }
        }

        /// 각도끼리 곱한 결과: 라디안으로 적은 수. 도로 적은 수(rtod 의 결과)가 끼었으면 그냥 수.
        private func product(_ number: Double, of a: Value, _ b: Value) -> Value {
            a.isRadianNatured && b.isRadianNatured ? .angle(number, .radians, isQuantity: false) : .number(number)
        }

        private static func arithmetic(_ op: BinaryOperator, _ a: Double, _ b: Double) throws(CalculatorError) -> Double {
            switch op {
            case .add: return a + b
            case .subtract: return a - b
            case .multiply: return a * b
            case .divide:
                guard b != 0 else { throw .divisionByZero }
                return a / b
            case .modulo:
                guard b != 0 else { throw .divisionByZero }
                // floored 나머지: 결과 부호가 제수를 따른다 (-7 mod 3 = 2)
                let remainder = a.truncatingRemainder(dividingBy: b)
                return remainder != 0 && (remainder < 0) != (b < 0) ? remainder + b : remainder
            case .power:
                return Foundation.pow(a, b)
            }
        }

        /// 0 이상 170 이하 정수만 (171! 은 Double 범위를 넘는다). 정수와 1e-9 이내 차이는 정수로 본다.
        private static func factorial(_ value: Double) throws(CalculatorError) -> Double {
            let n = value.rounded()
            guard Swift.abs(value - n) < 1e-9, n >= 0, n <= 170 else { throw .notFinite }
            var result = 1.0
            var k = 2.0
            while k <= n {
                result *= k
                k += 1
            }
            return result
        }

        // MARK: - 함수

        private func call(_ function: MathFunction, _ arguments: [Value]) throws(CalculatorError) -> Value {
            let first = arguments.first ?? .number(.nan)
            let x = numeric(first)
            switch function {
            case .sqrt: return .number(x.squareRoot())
            case .cbrt: return .number(Foundation.cbrt(x))
            case .abs: return mapped(first) { Swift.abs($0) }
            case .sin, .cos, .tan, .cot, .sec, .csc: return .number(try Self.trigonometric(function, radians: trigRadians(first)))
            case .asin: return quantity(Self.convert(Foundation.asin(x), from: .radians, to: angleUnit))
            case .acos: return quantity(Self.convert(Foundation.acos(x), from: .radians, to: angleUnit))
            case .atan: return quantity(Self.convert(Foundation.atan(x), from: .radians, to: angleUnit))
            case .sinh: return .number(Foundation.sinh(x))
            case .cosh: return .number(Foundation.cosh(x))
            case .tanh: return .number(Foundation.tanh(x))
            case .asinh: return .number(Foundation.asinh(x))
            case .acosh: return .number(Foundation.acosh(x))
            case .atanh: return .number(Foundation.atanh(x))
            case .ln: return .number(Foundation.log(x))
            case .log:
                guard arguments.count == 2 else { return .number(Foundation.log10(x)) }
                return .number(Foundation.log(x) / Foundation.log(numeric(arguments[1])))
            case .log2: return .number(Foundation.log2(x))
            case .log10: return .number(Foundation.log10(x))
            case .exp: return .number(Foundation.exp(x))
            case .floor: return mapped(first) { $0.rounded(.down) }
            case .ceil: return mapped(first) { $0.rounded(.up) }
            case .round: return mapped(first) { $0.rounded(.toNearestOrAwayFromZero) }
            case .trunc: return mapped(first) { $0.rounded(.towardZero) }
            // rint·near: 가장 가까운 정수, 딱 중간이면 짝수 쪽 (2.5 → 2, 3.5 → 4)
            case .rint, .near: return mapped(first) { $0.rounded(.toNearestOrEven) }
            // 각도 변환: 각도 값(`45°`, `asin 1`)은 그 각도를, 그 밖의 수는 이름대로(도 → 라디안, 라디안 → 도) 바꾼다. 결과는 자기 단위를 아는 수다.
            case .dtor:
                return .angle(first.isQuantity ? angle(first, in: .radians) : first.written * .pi / 180, .radians, isQuantity: false)
            case .rtod:
                return .angle(first.isQuantity ? angle(first, in: .degrees) : first.written * 180 / .pi, .degrees, isQuantity: false)
            case .min: return extreme(of: arguments, isBetter: <)
            case .max: return extreme(of: arguments, isBetter: >)
            case .pow: return .number(Foundation.pow(x, arguments.count > 1 ? numeric(arguments[1]) : .nan))
            }
        }

        /// sin·cos·tan 과 역수(cot = cos/sin, sec = 1/cos, csc = 1/sin). 분모가 0 인 자리(tan 90°, cot 0°)는 정의되지 않는다.
        private static func trigonometric(_ function: MathFunction, radians: Double) throws(CalculatorError) -> Double {
            let sine = snap(Foundation.sin(radians), input: radians)
            let cosine = snap(Foundation.cos(radians), input: radians)
            switch function {
            case .sin: return sine
            case .cos: return cosine
            case .tan:
                guard cosine != 0 else { throw .notFinite }
                return snap(Foundation.tan(radians), input: radians)
            case .cot:
                guard sine != 0 else { throw .notFinite }
                return cosine / sine
            case .sec:
                guard cosine != 0 else { throw .notFinite }
                return 1 / cosine
            case .csc:
                guard sine != 0 else { throw .notFinite }
                return 1 / sine
            default:
                return .nan
            }
        }

        /// min·max: 각도 값이 하나라도 있으면 모두 설정 단위의 각도로 읽어 비교하고(`max(45°, 1)` 의 1 은 각도, `max(30°, pi/2)` 는 90°),
        /// 없으면 적힌 수로 비교해 고른 인수를 그대로 돌려준다 (단위를 아는 수는 그 단위를 지킨다).
        private func extreme(of arguments: [Value], isBetter: (Double, Double) -> Bool) -> Value {
            guard let first = arguments.first else { return .number(.nan) }
            if arguments.contains(where: \.isQuantity) {
                let angles = arguments.map { angle($0, in: angleUnit) }
                return quantity(angles.dropFirst().reduce(angles[0]) { isBetter($1, $0) ? $1 : $0 })
            }
            // 적힌 수가 같으면 단위를 아는 쪽을 고른다 (인수 순서와 무관하게: `max(180, rtod pi)`)
            return arguments.dropFirst().reduce(first) { best, candidate in
                if isBetter(candidate.written, best.written) { return candidate }
                return candidate.written == best.written && candidate.hasUnit && !best.hasUnit ? candidate : best
            }
        }

        /// π 의 표현 오차 때문에 생기는 sin(π) = 1.22e-16 같은 값을 0 으로 맞춘다.
        /// 입력 크기 대비 1e-15 보다 작은 결과는 반올림 잡음으로 본다 (작은 입력의 작은 결과는 그대로 둔다).
        /// 아주 큰 입력(cos(1e20))까지 0 으로 뭉개지 않도록 기준은 1e-10 에서 멈춘다.
        private static func snap(_ result: Double, input: Double) -> Double {
            Swift.abs(result) < Swift.min(Swift.abs(input), 1e5) * 1e-15 ? 0 : result
        }
    }
}
