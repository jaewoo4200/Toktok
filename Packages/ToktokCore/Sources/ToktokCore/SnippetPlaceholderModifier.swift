import Foundation

/// 자리 표시자 값에 붙는 변환 수식어 (`{clipboard.trim.uppercase}`). 적힌 순서대로 적용한다.
enum SnippetTextModifier: Equatable {
    case lowercase
    case uppercase
    /// 단어마다 첫 글자만 대문자 (`capitals`, `capitalcase`)
    case capitals
    /// 앞뒤 공백·줄바꿈 제거
    case trim
    /// 글자(Character) 단위로 뒤집기 — 한글 음절·이모지가 쪼개지지 않는다
    case reverse
    /// 결합 발음 부호 제거 (é → e). 한글 음절과 이모지 표시 선택자는 그대로.
    case stripDiacritics
    /// 글자(모든 문자 체계, 한글 포함)와 숫자만 남긴다. 공백·문장 부호·기호·이모지는 지운다.
    case stripNonAlphanumeric

    /// 수식어 이름 (대소문자 무시). 모르는 이름이면 nil.
    init?(name: Substring) {
        switch name.lowercased() {
        case "lowercase": self = .lowercase
        case "uppercase": self = .uppercase
        case "capitals", "capitalcase": self = .capitals
        case "trim": self = .trim
        case "reverse": self = .reverse
        case "stripdiacritics": self = .stripDiacritics
        case "stripnonalphanumeric": self = .stripNonAlphanumeric
        default: return nil
        }
    }

    func apply(to text: String) -> String {
        switch self {
        case .lowercase: text.lowercased()
        case .uppercase: text.uppercased()
        case .capitals: text.capitalized
        case .trim: text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .reverse: String(text.reversed())
        case .stripDiacritics: Self.strippingDiacritics(text)
        case .stripNonAlphanumeric: text.filter { $0.isLetter || $0.isNumber }
        }
    }

    /// 정준 분해(NFD) → 발음 부호 결합 문자 제거 → 정준 합성(NFC).
    /// 한글 음절은 NFD 에서 자모(Lo)로 풀렸다가 NFC 에서 그대로 다시 합쳐지므로 깨지지 않는다.
    private static func strippingDiacritics(_ text: String) -> String {
        let kept = text.decomposedStringWithCanonicalMapping.unicodeScalars.filter { !isDiacriticMark($0) }
        return String(kept).precomposedStringWithCanonicalMapping
    }

    /// 발음 부호인 비간격 결합 문자. 이모지의 표시 선택자(U+FE0F 등)는 발음 부호가 아니므로 남긴다.
    private static func isDiacriticMark(_ scalar: Unicode.Scalar) -> Bool {
        let properties = scalar.properties
        return properties.generalCategory == .nonspacingMark && properties.isDiacritic && !properties.isVariationSelector
    }
}
