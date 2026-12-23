import Foundation

/// 결과가 각도 단위 설정에 달려 있다는 안내. 결과 줄이 "도 기준 · 라디안으로는 0.8509…" 처럼 보이는 데 쓴다.
public struct AngleNote: Equatable, Sendable {
    /// 계산에 쓴 설정 단위
    public let unit: AngleUnit
    /// 다른 단위였다면 나왔을 결과 (표시용 문자열). 그 단위에서는 계산되지 않으면 nil
    public let alternative: String?

    public init(unit: AngleUnit, alternative: String?) {
        self.unit = unit
        self.alternative = alternative
    }
}

extension Calculator {
    /// 식의 결과가 각도 단위 설정에 따라 달라지면 안내를 돌려준다 (`sin 45`, `asin 1`, 라디안 모드의 `45°`).
    /// 단위를 적었거나(`sin 45°`, `sin(pi/2)`) 각도와 무관한 식, 어느 단위에서도 계산되지 않는 식은 nil.
    /// 표시 문자열(소수점 아래 10자리)로 비교하므로 부동소수 잡음만 다른 결과는 같은 것으로 본다.
    public static func angleNote(for expression: String, angleUnit: AngleUnit) -> AngleNote? {
        let chosen = calculate(expression, angleUnit: angleUnit)
        let other = calculate(expression, angleUnit: angleUnit.opposite)
        switch (chosen, other) {
        case (.success(let result), .success(let alternative)):
            return result.formatted == alternative.formatted ? nil : AngleNote(unit: angleUnit, alternative: alternative.formatted)
        case (.failure, .success(let alternative)):
            return AngleNote(unit: angleUnit, alternative: alternative.formatted)
        case (.success, .failure):
            return AngleNote(unit: angleUnit, alternative: nil)
        case (.failure, .failure):
            return nil
        }
    }
}
