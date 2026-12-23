import AppKit
import ToktokCore

/// ↩ (계산 결과): 구분 기호 없는 결과 복사 (예: "1234567.89")
@MainActor
final class CopyCalculationAction: ItemAction {
    static let actionID = "copyCalculation"
    let id = CopyCalculationAction.actionID
    let title = "결과 복사"
    let symbol = "doc.on.doc"
    let shortcutHint: String? = "↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[CalculatorPayload.plain] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let value = item.payload[CalculatorPayload.plain] else { throw ActionError.failed("결과가 없습니다") }
        Pasteboard.copy(value)
    }
}

/// ⌥↩ (계산 결과): 천 단위 구분 기호를 넣은 결과 복사 (예: "1,234,567.89")
@MainActor
final class CopyFormattedCalculationAction: ItemAction {
    let id = "copyFormattedCalculation"
    let title = "천 단위 구분해 복사"
    let symbol = "textformat.123"
    let shortcutHint: String? = "⌥↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[CalculatorPayload.formatted] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let value = item.payload[CalculatorPayload.formatted] else { throw ActionError.failed("결과가 없습니다") }
        Pasteboard.copy(value)
    }
}

/// ⌘↩ (계산 결과): "수식 = 결과" 복사
@MainActor
final class CopyEquationAction: ItemAction {
    let id = "copyEquation"
    let title = "수식과 결과 복사"
    let symbol = "equal.square"
    let shortcutHint: String? = "⌘↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[CalculatorPayload.expression] != nil && item.payload[CalculatorPayload.formatted] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let expression = item.payload[CalculatorPayload.expression],
              let value = item.payload[CalculatorPayload.formatted] else { throw ActionError.failed("결과가 없습니다") }
        Pasteboard.copy("\(expression) = \(value)")
    }
}

/// ↩ (안내 줄: 사용법, 권한 안내, 오류): 안내 문구를 검색창 아래 오류 띠로 보여준다. 패널은 닫지 않는다.
@MainActor
final class HintAction: ItemAction {
    static let actionID = "hint"
    let id = HintAction.actionID
    let title = "안내 보기"
    let symbol = "info.circle"
    let shortcutHint: String? = "↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[HintPayload.message] != nil
    }

    func perform(_ item: SearchItem) async throws {
        throw ActionError.failed(item.payload[HintPayload.message] ?? item.subtitle ?? item.title)
    }
}
