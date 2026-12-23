import Foundation

/// 연락처 표시 이름 (SPEC F-07). 한글 이름은 성+이름을 붙여 쓰고, 그 밖은 "이름 성" 순서로 띄어 쓴다.
public enum PersonName {
    /// 성과 이름으로 표시 이름을 만든다. 둘 다 비면 nickname → organization 순으로 대신하고, 전부 비면 빈 문자열.
    public static func display(family: String, given: String, nickname: String = "", organization: String = "") -> String {
        let family = family.trimmingCharacters(in: .whitespacesAndNewlines)
        let given = given.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (family.isEmpty, given.isEmpty) {
        case (false, false):
            return isHangulName(family) && isHangulName(given) ? family + given : given + " " + family
        case (false, true):
            return family
        case (true, false):
            return given
        case (true, true):
            let nickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            if !nickname.isEmpty { return nickname }
            return organization.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// 공백을 제외한 모든 글자가 한글 음절인지
    private static func isHangulName(_ s: String) -> Bool {
        var sawSyllable = false
        for c in s where !c.isWhitespace {
            guard Hangul.isSyllable(c) else { return false }
            sawSyllable = true
        }
        return sawSyllable
    }
}
