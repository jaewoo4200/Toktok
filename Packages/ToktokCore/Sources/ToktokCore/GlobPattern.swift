import Foundation

/// 셸 와일드카드 일치. 글자(Character) 단위라 한글 한 글자에도 `?` 하나가 맞는다. 패턴과 이름은 NFC 로 맞춘 뒤 비교한다
/// (HFS+·exFAT 볼륨 이름이 NFD 로 와도 NFC 로 친 패턴과 맞게). 대소문자 구분. 순수 함수.
///
/// - `*`: 아무 글자 0개 이상, `?`: 아무 글자 하나
/// - `[abc]`·`[a-z]`·`[가-힣]`: 그 가운데 한 글자, `[!abc]`·`[^abc]`: 그 밖의 한 글자. 닫는 `]` 가 없으면 `[` 를 글자 그대로 본다.
/// - `\x`: x 를 글자 그대로
public enum GlobPattern {
    public static func matches(_ pattern: String, _ name: String) -> Bool {
        let tokens = tokenize(Array(pattern.precomposedStringWithCanonicalMapping))
        let text = Array(name.precomposedStringWithCanonicalMapping)
        return match(tokens[...], text[...])
    }

    private enum Token {
        case literal(Character)
        case any
        case star
        case set(ranges: [ClosedRange<Character>], negated: Bool)
    }

    private static func tokenize(_ pattern: [Character]) -> [Token] {
        var tokens: [Token] = []
        var index = 0
        while index < pattern.count {
            let character = pattern[index]
            switch character {
            case "*":
                if case .star? = tokens.last {} else { tokens.append(.star) }
                index += 1
            case "?":
                tokens.append(.any)
                index += 1
            case "\\" where index + 1 < pattern.count:
                tokens.append(.literal(pattern[index + 1]))
                index += 2
            case "[":
                if let (token, next) = parseSet(pattern, from: index + 1) {
                    tokens.append(token)
                    index = next
                } else {
                    tokens.append(.literal("["))
                    index += 1
                }
            default:
                tokens.append(.literal(character))
                index += 1
            }
        }
        return tokens
    }

    /// `[` 다음부터 읽어 글자 묶음과 `]` 다음 위치. 닫는 `]` 가 없으면 nil.
    private static func parseSet(_ pattern: [Character], from start: Int) -> (Token, Int)? {
        var index = start
        var negated = false
        if index < pattern.count, pattern[index] == "!" || pattern[index] == "^" {
            negated = true
            index += 1
        }
        var ranges: [ClosedRange<Character>] = []
        var first = true
        while index < pattern.count {
            let character = pattern[index]
            if character == "]", !first {
                return (.set(ranges: ranges, negated: negated), index + 1)
            }
            first = false
            if index + 2 < pattern.count, pattern[index + 1] == "-", pattern[index + 2] != "]" {
                let low = character, high = pattern[index + 2]
                if low <= high { ranges.append(low...high) }
                index += 3
            } else {
                ranges.append(character...character)
                index += 1
            }
        }
        return nil
    }

    private static func match(_ tokens: ArraySlice<Token>, _ text: ArraySlice<Character>) -> Bool {
        guard let token = tokens.first else { return text.isEmpty }
        let rest = tokens.dropFirst()
        switch token {
        case .star:
            if rest.isEmpty { return true }
            var suffix = text
            while true {
                if match(rest, suffix) { return true }
                guard !suffix.isEmpty else { return false }
                suffix = suffix.dropFirst()
            }
        case .any:
            guard !text.isEmpty else { return false }
            return match(rest, text.dropFirst())
        case .literal(let character):
            guard text.first == character else { return false }
            return match(rest, text.dropFirst())
        case .set(let ranges, let negated):
            guard let character = text.first else { return false }
            let inSet = ranges.contains { $0.contains(character) }
            guard inSet != negated else { return false }
            return match(rest, text.dropFirst())
        }
    }
}
