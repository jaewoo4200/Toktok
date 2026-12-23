import Foundation

/// 전화번호 정규화·검색 키·표시 (SPEC F-07). 순수 함수. 국가 코드는 한국(+82)만 특별 취급한다.
public enum PhoneNumber {
    /// 숫자만 남긴다. 맨 앞 `+` 는 유지. "+82 10-1234-5678" → "+821012345678", "(02) 123-4567" → "021234567".
    public static func normalize(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.utf8.count)
        var first = true
        for scalar in raw.unicodeScalars {
            if scalar.properties.numericType != nil, let digit = Int(String(scalar)) {
                result.append(String(digit))
                first = false
            } else if first, scalar == "+" {
                result.append("+")
                first = false
            }
        }
        return result
    }

    /// 국내 표기 숫자열: "+821012345678" → "01012345678", "821012345678" 은 그대로(국가 코드 없는 숫자열로 간주), 나머지는 normalize 결과에서 `+` 만 뗀다.
    public static func localDigits(_ raw: String) -> String {
        let normalized = normalize(raw)
        if normalized.hasPrefix("+82") {
            let rest = normalized.dropFirst(3)
            return rest.hasPrefix("0") ? String(rest) : "0" + rest
        }
        return normalized.hasPrefix("+") ? String(normalized.dropFirst()) : normalized
    }

    /// 검색 매칭에 넣을 키들 (중복 제거, 빈 값 제외): 정규화 번호, 국내 표기, 하이픈 표시형.
    public static func searchKeys(for raw: String) -> [String] {
        var keys: [String] = []
        for key in [normalize(raw), localDigits(raw), formatted(raw)] where !key.isEmpty && !keys.contains(key) {
            keys.append(key)
        }
        return keys
    }

    /// `tel:`/`sms:` URL 에 넣을 문자열 (정규화 번호). 빈 번호면 nil.
    public static func dialString(_ raw: String) -> String? {
        let normalized = normalize(raw)
        return normalized.isEmpty || normalized == "+" ? nil : normalized
    }

    /// 한국식 하이픈 표기. 010-1234-5678, 02-1234-5678, 02-123-4567, 031-123-4567, 1588-1234. 규칙에 안 맞으면 원문(공백 정리)을 돌려준다.
    public static func formatted(_ raw: String) -> String {
        let local = localDigits(raw)
        let fallback = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard local.allSatisfy(\.isNumber), !local.isEmpty else { return fallback }
        let groups: [Int]
        switch local.count {
        case 11 where local.hasPrefix("0"): groups = [3, 4, 4]
        case 10 where local.hasPrefix("02"): groups = [2, 4, 4]
        case 10 where local.hasPrefix("0"): groups = [3, 3, 4]
        case 9 where local.hasPrefix("02"): groups = [2, 3, 4]
        case 8: groups = [4, 4]
        default: return fallback
        }
        var parts: [String] = []
        var index = local.startIndex
        for size in groups {
            let next = local.index(index, offsetBy: size)
            parts.append(String(local[index..<next]))
            index = next
        }
        return parts.joined(separator: "-")
    }

    /// 질의가 전화번호 검색인지: 숫자·`+`·하이픈·공백·괄호만으로 되어 있고 숫자가 하나 이상.
    public static func isNumericQuery(_ text: String) -> Bool {
        var hasDigit = false
        for c in text {
            if c.isNumber { hasDigit = true; continue }
            guard c == "+" || c == "-" || c == " " || c == "(" || c == ")" || c == "." else { return false }
        }
        return hasDigit
    }
}
