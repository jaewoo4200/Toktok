import Foundation

/// Fallback 목록 (SPEC F-09, Alfred 의 Fallback Searches 대응). 웹 검색 키워드 표와 따로, 결과가 없을 때 보여줄 항목과 순서를 정한다. 순수 함수.
///
/// 저장 값은 항목 id 의 순서 배열이다. 지금 항목은 웹 검색 엔진(기본·직접 추가한 검색 모두)이고 id 는 엔진 id 다.
/// (워크플로 Fallback 트리거를 넣게 되면 `workflow:` 접두 id 로 같은 배열에 넣는다. 엔진 id 는 이 접두로 시작하지 않는다.)
///
/// - `order` 가 nil(설정에 순서를 저장한 적 없음: 처음 실행, 이전 버전 설정)이면 `isFallback` 인 엔진을 표 순서대로 쓴다.
/// - 꺼진 엔진(`isEnabled == false`)과 목록에 없는 id 는 건너뛴다 (순서 배열에는 남겨 두어 다시 켜면 그 자리로 돌아온다).
public enum FallbackList {
    public static func engines(order: [String]?, engines: [WebSearchEngine]) -> [WebSearchEngine] {
        let ids = order ?? initialOrder(engines: engines)
        let byID = Dictionary(engines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return ids.compactMap { id in
            guard seen.insert(id).inserted, let engine = byID[id], engine.isEnabled else { return nil }
            return engine
        }
    }

    /// 순서를 저장한 적 없을 때의 목록: `isFallback` 엔진을 표 순서대로
    public static func initialOrder(engines: [WebSearchEngine]) -> [String] {
        engines.filter(\.isFallback).map(\.id)
    }

    /// 항목을 넣거나(맨 끝) 뺀 새 순서
    public static func setting(_ id: String, included: Bool, in order: [String]) -> [String] {
        let without = order.filter { $0 != id }
        return included ? without + [id] : without
    }

    /// 지운 엔진 id 를 순서에서 뺀다 (엔진 표에서 삭제했을 때)
    public static func pruned(_ order: [String], engines: [WebSearchEngine]) -> [String] {
        let ids = Set(engines.map(\.id))
        return order.filter { ids.contains($0) || $0.hasPrefix(workflowPrefix) }
    }

    /// 워크플로 Fallback 트리거 항목 id 의 접두 (예약)
    public static let workflowPrefix = "workflow:"
}
