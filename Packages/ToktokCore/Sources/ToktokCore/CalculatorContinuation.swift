import Foundation

/// 계산 뒤 `=` 로 이어 계산하기 (SPEC F-12, Alfred 계산기의 `=` 키). 순수 함수.
///
/// 검색창 글이 `previous` 에서 끝에 `=` 하나를 더한 `current` 가 됐고, `previous` 가 계산되는 식이면 검색창을 결과로 바꾼다.
/// - 기본 모드 (`2+3` → `2+3=`): 식이 `Calculator.isLikelyExpression` 이고 계산에 성공하면 결과 `5` (구분 기호 없이, 유효숫자 15자리: `Calculator.continuationText`).
/// - 계산기 키워드 모드 (`=2+3` → `=2+3=`, `calc 2+3` → `calc 2+3=`): 키워드 부분을 남기고 결과로 바꾼다 (`=5`, `calc 5`).
/// - 그 밖(식이 아님, 0으로 나누기 같은 계산 오류, 글이 늘어난 게 `=` 하나가 아님, 다른 기능의 키워드 질의)은 nil: 검색창을 그대로 둔다.
public enum CalculatorContinuation {
    /// - Parameters:
    ///   - keywords: 계산기 키워드 (예: `["="]`). 비어 있으면 기본 모드 식만 본다.
    ///   - otherKeywords: 다른 기능의 키워드. 이 키워드로 시작하는 질의(`log 2+3` 의 `log` 가 워크플로 키워드인 경우)는 계산식으로 보지 않는다.
    public static func rewrite(
        previous: String,
        current: String,
        keywords: Set<String>,
        otherKeywords: Set<String> = [],
        angleUnit: AngleUnit = .radians
    ) -> String? {
        guard current.hasSuffix("="), current.count == previous.count + 1, current.hasPrefix(previous) else { return nil }
        let parsed = QueryParser.parse(previous, keywords: keywords.union(otherKeywords))
        switch parsed.mode {
        case .keyword(let keyword) where keywords.contains(keyword):
            guard !parsed.text.isEmpty, case .success(let result) = Calculator.calculate(parsed.text, angleUnit: angleUnit),
                  let textRange = previous.range(of: parsed.text, options: .backwards)
            else { return nil }
            return String(previous[..<textRange.lowerBound]) + Calculator.continuationText(result.value)
        case .default:
            guard Calculator.isLikelyExpression(parsed.text),
                  case .success(let result) = Calculator.calculate(parsed.text, angleUnit: angleUnit)
            else { return nil }
            return Calculator.continuationText(result.value)
        default:
            return nil
        }
    }
}
