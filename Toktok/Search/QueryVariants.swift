import Foundation
import ToktokCore

/// 검색어를 매칭용 변형으로 펼친다. 프로바이더(후보 거르기)와 SearchCoordinator(점수 매기기)가 같은 규칙을 쓴다.
///
/// - `primary`: 원문, 그리고 원문에 한글 음절이 있으면 자모 분해형. 자모 분해형은 입력기 조합 중간 상태("캌" → ㅋㅏㅋ)도
///   "카카오톡"(ㅋㅏㅋㅏㅇㅗㅌㅗㄱ)의 접두로 맞추기 위한 것이라 원문과 같은 점수를 준다.
/// - `fallback`: 한영 자판 오타 보정 변형. 원문이 전혀 맞지 않을 때만 할인된 점수로 쓴다.
enum QueryVariants {
    struct Expanded {
        var primary: [String]
        var fallback: [String]
        var all: [String] { primary + fallback }
    }

    static func expand(_ text: String) -> Expanded {
        let variants = Hangul.queryVariants(text)
        var primary = [text]
        if text.contains(where: Hangul.isSyllable) {
            let decomposed = Hangul.decompose(text)
            if decomposed != text { primary.append(decomposed) }
        }
        return Expanded(primary: primary, fallback: Array(variants.dropFirst()))
    }

    /// 프로바이더가 matchKeys 를 만들 때 한글 키마다 덧붙일 보조 키: 초성 문자열과 자모 분해형 (원래 키와 다를 때만).
    static func hangulAuxiliaryKeys(for key: String) -> [String] {
        guard key.contains(where: Hangul.isSyllable) else { return [] }
        var extras: [String] = []
        let chosung = Hangul.chosungString(of: key)
        if chosung != key { extras.append(chosung) }
        let decomposed = Hangul.decompose(key)
        if decomposed != key, decomposed != chosung { extras.append(decomposed) }
        return extras
    }
}
