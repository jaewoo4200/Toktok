import Foundation

/// 계산 결과를 보이는 숫자 문자열 (Calculator.format)
extension Calculator {
    /// `=` 로 이어 계산할 때 검색창에 넣는 문자열: 유효숫자 15자리.
    /// 표시용(소수점 아래 10자리)으로 이으면 `1/3` → `=` → `*3` 이 0.9999999999 가 되고 `sin 45°` → `=` → `asin` 이 45 로 돌아오지 않는다.
    /// 15자리에서는 부동소수 잡음(0.30000000000000004)이 사라져 `0.1+0.2` 는 그대로 `0.3` 이다. 지수 표기(`1e+20`)도 계산기가 다시 읽는다.
    /// 표시와 같이 1e-9 이상 1e15 미만은 고정 소수점이다 (`1/100000` → `0.00001`, `%.15g` 가 내는 `1e-05` 가 아니다).
    public static func continuationText(_ value: Double) -> String {
        guard value.isFinite, value != 0 else { return "0" }
        let general = String(format: "%.15g", value)
        let magnitude = Swift.abs(value)
        guard general.contains("e"), magnitude >= 1e-9, magnitude < 1e15 else { return general }
        // 유효숫자 15자리가 되는 소수 자릿수로 다시 쓰고 끝의 0 을 뗀다
        let decimals = Swift.max(0, 14 - Int(Foundation.log10(magnitude).rounded(.down)))
        var fixed = String(format: "%.\(decimals)f", value)
        if fixed.contains(".") {
            while fixed.hasSuffix("0") { fixed.removeLast() }
            if fixed.hasSuffix(".") { fixed.removeLast() }
        }
        return fixed
    }

    /// 결과 숫자 문자열. 현재 로케일과 무관하다 (소수점은 항상 ".", 천 단위 구분은 ",").
    ///
    /// - 부동소수 잡음 제거: 유효숫자 15자리, 소수점 아래 10자리까지 반올림하고 끝의 0 과 "." 을 지운다.
    ///   (`0.1+0.2` → "0.3", `1/3` → "0.3333333333")
    /// - |값| >= 1e15 이거나 0 < |값| < 1e-9 이면 지수 표기: 가수는 소수점 아래 최대 10자리, 지수는 부호 붙이고 앞의 0 없이
    ///   (`1e+20`, `1.5e+20`, `1.2345678901e-12`). 지수 표기에는 천 단위 구분을 넣지 않는다.
    /// - grouping 이 true 면 정수부에만 "," 를 넣는다. -0 은 "0", 음수는 "-1,234.5" 처럼 부호가 맨 앞이다.
    public static func format(_ value: Double, grouping: Bool) -> String {
        guard value.isFinite else { return value.isNaN ? "NaN" : (value < 0 ? "-∞" : "∞") }
        guard value != 0 else { return "0" }
        let magnitude = Swift.abs(value)
        let body: String
        if magnitude < 1e15, magnitude >= 1e-9, let fixed = fixedNotation(magnitude, grouping: grouping) {
            body = fixed
        } else {
            body = scientificNotation(magnitude)
        }
        return value < 0 ? "-" + body : body
    }

    /// 고정 소수점 표기. 반올림 뒤 1e15 이상이 되면 nil (지수 표기로 넘긴다).
    private static func fixedNotation(_ magnitude: Double, grouping: Bool) -> String? {
        // 먼저 유효숫자 15자리로 반올림해 이진 부동소수 잡음(0.30000000000000004)을 없앤다
        let parts = String(format: "%.14e", magnitude).split(separator: "e")
        guard parts.count == 2, var exponent = Int(parts[1]) else { return nil }
        var digits = parts[0].compactMap(\.wholeNumberValue)

        // 소수점 아래 10자리까지만 남긴다. digits[i] 의 자리값은 10^(exponent - i) 이다.
        let keep = exponent + 11
        if keep < digits.count {
            guard keep > 0 else { return nil }
            let roundUp = digits[keep] >= 5
            digits.removeSubrange(keep...)
            if roundUp {
                var index = keep - 1
                while index >= 0, digits[index] == 9 {
                    digits[index] = 0
                    index -= 1
                }
                if index >= 0 {
                    digits[index] += 1
                } else {
                    digits.insert(1, at: 0)
                    exponent += 1
                }
            }
        }
        guard exponent < 15 else { return nil }

        let integerDigits: [Int]
        var fractionDigits: [Int]
        if exponent >= 0 {
            while digits.count <= exponent { digits.append(0) }
            integerDigits = Array(digits[0...exponent])
            fractionDigits = Array(digits[(exponent + 1)...])
        } else {
            integerDigits = [0]
            fractionDigits = Array(repeating: 0, count: -exponent - 1) + digits
        }
        while fractionDigits.last == 0 { fractionDigits.removeLast() }

        var integerText = integerDigits.map(String.init).joined()
        if grouping { integerText = grouped(integerText) }
        guard !fractionDigits.isEmpty else { return integerText }
        return integerText + "." + fractionDigits.map(String.init).joined()
    }

    /// 지수 표기: 가수 소수점 아래 최대 10자리 (끝의 0 제거), 지수는 부호 + 앞의 0 없는 숫자
    private static func scientificNotation(_ magnitude: Double) -> String {
        let parts = String(format: "%.10e", magnitude).split(separator: "e")
        guard parts.count == 2 else { return String(magnitude) }
        var mantissa = String(parts[0])
        if mantissa.contains(".") {
            while mantissa.hasSuffix("0") { mantissa.removeLast() }
            if mantissa.hasSuffix(".") { mantissa.removeLast() }
        }
        let exponentText = parts[1]
        let sign = exponentText.first == "-" ? "-" : "+"
        let exponentDigits = exponentText.drop(while: { $0 == "+" || $0 == "-" || $0 == "0" })
        return "\(mantissa)e\(sign)\(exponentDigits.isEmpty ? "0" : String(exponentDigits))"
    }

    /// "1234567" → "1,234,567"
    private static func grouped(_ digits: String) -> String {
        var result = ""
        let count = digits.count
        for (offset, character) in digits.enumerated() {
            if offset > 0, (count - offset) % 3 == 0 { result.append(",") }
            result.append(character)
        }
        return result
    }
}
