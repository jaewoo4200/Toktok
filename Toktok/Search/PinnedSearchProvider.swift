import Foundation
import ToktokCore

/// 기본 모드에서도 결과를 매칭 점수 없이 맨 위에 고정하는 프로바이더 (F-12 계산기: 입력이 수식이면 결과 줄이 항상 첫 줄).
/// SearchCoordinator 는 이 프로바이더가 돌려준 항목을 키워드 항목처럼 다룬다 (돌려준 순서 그대로, 보통 결과 위).
/// 해당 없는 입력에는 빈 배열을 돌려줘야 한다 (그래야 보통 검색 결과가 그대로 보인다).
@MainActor
protocol PinnedSearchProvider: SearchProvider {}

/// 안내 줄(사용법, 권한 안내, 오류 설명)의 payload 키. ↩ 하면 `HintAction` 이 이 문구를 오류 띠로 보여준다.
enum HintPayload {
    static let message = "hint"

    /// 안내 줄의 payload (문구 + ↩ 기본 액션)
    @MainActor
    static func payload(_ text: String) -> [String: String] {
        [message: text, ActionRegistry.defaultActionPayloadKey: HintAction.actionID]
    }
}

/// 큰 글자(Large Type)로 보여줄 문구를 항목이 직접 정할 때 쓰는 payload 키. 없으면 제목.
enum LargeTypePayload {
    static let text = "largeType"
}
