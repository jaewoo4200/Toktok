import Foundation

/// 자리 표시자 변환자 (`{query.lowercase}`, `{var:name.uppercase}`, `{clipboard:3.reverse}`). workflows-13.
///
/// 문법은 `{자리표시자:변형.변환자.변환자}`: `.` 뒤의 이름이 변환자이고 여러 개면 적힌 순서대로 적용한다.
/// 공개 도움말(Dynamic Placeholders)에 따르면 `{query}`·`{clipboard}`·`{var:}` 에만 붙는다.
/// 이름은 도움말 표기(소문자) 그대로만 받는다. 모르는 이름이 끝에 오면 변환자가 아니라 이름의 일부로 본다 (`{var:file.name}` 은 변수 `file.name`).
public enum AlfredTextModifier: Sendable, Equatable, CaseIterable {
    case uppercase
    case lowercase
    /// 낱말마다 첫 글자를 대문자로 (`capitals`, `capitalcase`)
    case capitals
    /// 앞뒤 공백·줄바꿈 제거
    case trim
    /// 글자(자소 묶음) 순서를 뒤집는다. 한글 음절·이모지는 깨지지 않는다.
    case reverse
    /// 악센트 같은 결합 부호를 뗀다 (é → e). 한글은 그대로, 결과는 NFC 로 다시 합친다.
    case stripDiacritics
    /// 글자·숫자가 아닌 것(구두점·이모지·공백)을 뺀다. `[가정]` 도움말이 공백을 따로 말하지 않아 이름 그대로 공백도 뺀다.
    case stripNonAlphanumeric

    /// 도움말 표기 → 변환자. 모르는 이름은 nil.
    public init?(name: Substring) {
        switch name {
        case "uppercase": self = .uppercase
        case "lowercase": self = .lowercase
        case "capitals", "capitalcase": self = .capitals
        case "trim": self = .trim
        case "reverse": self = .reverse
        case "stripdiacritics": self = .stripDiacritics
        case "stripnonalphanumeric": self = .stripNonAlphanumeric
        default: return nil
        }
    }

    public func apply(to text: String) -> String {
        switch self {
        case .uppercase: return text.uppercased()
        case .lowercase: return text.lowercased()
        case .capitals: return text.capitalized
        case .trim: return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .reverse: return String(text.reversed())
        case .stripDiacritics:
            return text.folding(options: .diacriticInsensitive, locale: nil).precomposedStringWithCanonicalMapping
        case .stripNonAlphanumeric:
            return String(text.filter { $0.isLetter || $0.isNumber })
        }
    }

    /// 변환자를 순서대로 적용
    public static func apply(_ modifiers: [AlfredTextModifier], to text: String) -> String {
        modifiers.reduce(text) { partial, modifier in modifier.apply(to: partial) }
    }

    /// 자리 표시자 이름 끝에서 아는 변환자만 떼어 낸다. `"clipboard:3.trim.reverse"` → (`"clipboard:3"`, [.trim, .reverse]).
    public static func split(_ name: String) -> (base: String, modifiers: [AlfredTextModifier]) {
        var base = Substring(name)
        var modifiers: [AlfredTextModifier] = []
        while let dot = base.lastIndex(of: "."), let modifier = AlfredTextModifier(name: base[base.index(after: dot)...]) {
            modifiers.insert(modifier, at: 0)
            base = base[..<dot]
        }
        return (String(base), modifiers)
    }
}
