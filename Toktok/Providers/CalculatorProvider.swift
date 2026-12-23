import Foundation
import ToktokCore

/// F-12 계산기. 기본 모드에서 입력이 수식이면 결과 줄 하나를 맨 위에 고정하고(PinnedSearchProvider), `=` 키워드로는 항상 계산한다.
///
/// 계약:
/// - 기본 모드: `Calculator.isLikelyExpression` 이 참일 때만 응답한다 (숫자 하나, 전화번호·날짜 모양, 낱말은 무시). 평가 오류(0으로 나누기)는 오류 줄.
/// - `=` 키워드 (`= 2^10`, `=sqrt(2)`): 해석 오류도 오류 줄로 보여준다. 수식이 없으면 사용법 줄.
/// - 결과 줄: id "calculator:result", kind .calculation, 제목 = 천 단위 구분 결과. ↩ 결과 복사(구분 기호 없이), ⌥↩ 구분 기호 포함 복사, ⌘↩ "수식 = 결과" 복사.
/// - 결과가 각도 단위 설정에 달려 있으면(`sin 45`, `asin 1`) 부제에 쓴 단위와 다른 단위의 결과를 보인다 (`Calculator.angleNote`).
@MainActor
final class CalculatorProvider: KeywordSearchProvider, PinnedSearchProvider {
    let id = "calculator"
    private let features: FeatureSettings

    init(features: FeatureSettings) {
        self.features = features
    }

    var keywords: Set<String> {
        features.calculatorEnabled ? FeatureSettings.keywords(features.calculatorKeyword) : []
    }

    var respondsOutsideKeywordMode: Bool { true }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard features.calculatorEnabled else { return [] }
        switch query.mode {
        case .keyword(let keyword) where keywords.contains(keyword):
            guard !query.text.isEmpty else { return [Self.usageItem(keyword: keyword)] }
            return [item(for: query.text, strict: true)].compactMap { $0 }
        case .default:
            guard Calculator.isLikelyExpression(query.text) else { return [] }
            return [item(for: query.text, strict: false)].compactMap { $0 }
        default:
            return []
        }
    }

    /// 계산 뒤 `=` 로 이어 계산 (Alfred 계산기의 `=` 키): 검색창 글이 `previous` 끝에 `=` 를 더한 `current` 가 됐고 `previous` 가
    /// 계산되는 식이면 검색창에 넣을 결과 (`2+3=` → `5`, `=2+3=` → `=5`). 계산기를 껐거나 해당 없으면 nil (`CalculatorContinuation`).
    /// - Parameter otherKeywords: 다른 기능의 키워드 (검색 코디네이터의 전체 키워드). 그 키워드 질의는 바꾸지 않는다.
    static func continuedQuery(previous: String, current: String, features: FeatureSettings = .shared, otherKeywords: Set<String>) -> String? {
        guard current.hasSuffix("="), features.calculatorEnabled else { return nil }
        return CalculatorContinuation.rewrite(
            previous: previous,
            current: current,
            keywords: FeatureSettings.keywords(features.calculatorKeyword),
            otherKeywords: otherKeywords,
            angleUnit: features.calculatorAngleUnit
        )
    }

    private func item(for text: String, strict: Bool) -> SearchItem? {
        // 계산은 입력 그대로(계산기가 끝의 `=` 하나를 뗀다), 보이는 식만 그렇게 뗀 글로: 부제 "2+3 = 5". 두 번 떼지 않는다 (`2+3==` 는 오류).
        let expression = Calculator.trimmedExpression(text)
        let unit = features.calculatorAngleUnit
        let note = Calculator.angleNote(for: text, angleUnit: unit)
        switch Calculator.calculate(text, angleUnit: unit) {
        case .success(let result):
            return Self.resultItem(expression: expression, result: result, angleNote: note)
        case .failure(let error):
            // 기본 모드에서 해석 자체가 안 되는 입력은 isLikelyExpression 이 이미 걸렀다. 남는 것은 평가 오류(0으로 나누기 등).
            if !strict, error == .empty { return nil }
            return Self.errorItem(expression: expression, error: error, angleNote: note)
        }
    }

    /// 부제에 넣는 각도 단위 안내: "도 기준 · 라디안 단위로는 0.8509035245". 다른 단위에서는 계산되지 않으면 단위만.
    static func angleText(_ note: AngleNote) -> String {
        let basis = "\(note.unit.displayName) 기준"
        guard let alternative = note.alternative else { return basis }
        switch note.unit.opposite {
        case .radians: return "\(basis) · 라디안 단위로는 \(alternative)"
        case .degrees: return "\(basis) · 도 단위로는 \(alternative)"
        }
    }

    static func resultItem(expression: String, result: CalculationResult, angleNote: AngleNote? = nil) -> SearchItem {
        let parts = ["\(expression) = \(result.formatted)", angleNote.map(angleText), "↩ 결과 복사"].compactMap { $0 }
        return SearchItem(
            id: "calculator:result",
            title: result.formatted,
            subtitle: parts.joined(separator: " · "),
            kind: .calculation,
            matchKeys: [expression],
            icon: .systemSymbol("plus.forwardslash.minus"),
            payload: [
                CalculatorPayload.plain: result.plain,
                CalculatorPayload.formatted: result.formatted,
                CalculatorPayload.expression: expression,
                ActionRegistry.defaultActionPayloadKey: CopyCalculationAction.actionID,
                LargeTypePayload.text: result.formatted,
            ],
            kindPriority: 100
        )
    }

    static func errorItem(expression: String, error: CalculatorError, angleNote: AngleNote? = nil) -> SearchItem {
        let parts = [expression, error.message, angleNote.map(angleText)].compactMap { $0 }
        return SearchItem(
            id: "calculator:error",
            title: "계산할 수 없습니다",
            subtitle: parts.joined(separator: " · "),
            kind: .calculation,
            matchKeys: [expression],
            icon: .systemSymbol("exclamationmark.triangle"),
            payload: HintPayload.payload(error.message),
            kindPriority: 100
        )
    }

    static func usageItem(keyword: String) -> SearchItem {
        let message = "\(keyword) 뒤에 수식을 적으세요 · 예: \(keyword) 2^10, \(keyword) sqrt(2)*3, \(keyword) 200+10%, \(keyword) sin 45°"
        return SearchItem(
            id: "calculator:usage",
            title: "계산기",
            subtitle: message,
            kind: .calculation,
            icon: .systemSymbol("plus.forwardslash.minus"),
            payload: HintPayload.payload(message),
            kindPriority: 100
        )
    }
}

/// 계산 결과 항목의 payload 키
enum CalculatorPayload {
    static let plain = "calc.plain"
    static let formatted = "calc.formatted"
    static let expression = "calc.expression"
}
