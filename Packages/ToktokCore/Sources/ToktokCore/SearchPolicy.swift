import Foundation

/// 검색 파이프라인의 순수 판단 규칙. SearchCoordinator 가 어떤 프로바이더를 부를지 정할 때 쓴다.
public enum SearchPolicy {
    /// 파일 검색(Spotlight)을 건너뛸 질의인지.
    ///
    /// 규칙:
    /// 1. `.keyword` 모드(caf, >ls, =1+2, 워크플로 키워드)에는 파일이 무의미하다 → 건너뛴다.
    ///    (키워드만 친 "caf" 는 코디네이터가 `.default` 질의로 바꿔 보통 검색도 돌리므로 여기에는 오지 않는다.)
    /// 2. `.default` 모드에서 입력이 계산기 수식(`Calculator.isLikelyExpression`)이면 결과 줄이 맨 위에 고정되고 파일 이름이
    ///    "1+2" 인 경우는 없다시피 하므로 건너뛴다. Spotlight 는 첫 수집에 0.4~2초가 걸려 이런 질의의 응답을 막고 있었다.
    ///    다만 함수 이름에 수를 붙인 한 낱말(`exp1`, `log2023`, `round1`)은 파일·폴더 이름으로 흔해서 건너뛰지 않는다 (`isCalculatorOnlyQuery`).
    /// 3. `.files` 모드(앞 공백, `open `, `'`, `in `, `tags `)는 사용자가 파일을 찾겠다고 한 것이라 절대 건너뛰지 않는다 (" 1+2" 는 파일 검색).
    /// 4. 경로 탐색 질의(`isPathBrowseQuery`)는 그 폴더의 내용만 보이므로 건너뛴다.
    public static func skipsFileSearch(for query: ParsedQuery) -> Bool {
        switch query.mode {
        case .keyword:
            return true
        case .files:
            return false
        case .default:
            return isPathBrowseQuery(query) || isCalculatorOnlyQuery(query.text)
        }
    }

    /// 계산 결과만 보이면 되는 글인지: 수식이고(`Calculator.isLikelyExpression`), 파일·폴더 이름일 법한 한 낱말(`exp1`)은 아니다.
    public static func isCalculatorOnlyQuery(_ text: String) -> Bool {
        Calculator.isLikelyExpression(text) && !Calculator.isSingleWordExpression(text)
    }

    /// 파일 시스템 탐색 질의인지: `.default` 모드에서 원문이 `/`(루트)나 `~`(홈)로 시작한다 (`PathQuery.parse`).
    /// 이때 SearchCoordinator 는 탐색 프로바이더만 부르고(다른 결과·Fallback 없음) 그 순서를 그대로 쓴다.
    /// 앞 공백·`open ` 같은 파일 모드와 등록 키워드(기호 키워드 "/" 포함)가 먼저다.
    public static func isPathBrowseQuery(_ query: ParsedQuery) -> Bool {
        query.mode == .default && PathQuery.parse(query.raw) != nil
    }
}
