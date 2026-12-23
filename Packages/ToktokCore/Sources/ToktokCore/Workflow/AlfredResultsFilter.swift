import Foundation

/// 목록 필터와 "Alfred filters results" 의 질의 매칭. 순수 함수.
///
/// 대소문자·발음 구별 부호를 무시하고 비교한다. 질의를 공백으로 나눈 단어마다 조건을 본다:
/// - `exactFromStartOrWhitespace`: 질의 전체가 대상의 처음 또는 공백 뒤에서 시작하는 부분 문자열
/// - `exactFromStart`: 대상의 처음에서 시작
/// - `wordsAnyOrder`: 각 단어가 대상 어딘가의 단어 시작에 (순서 무관)
/// - `wordsSequential`: 각 단어가 순서대로 단어 시작에
/// 점수는 FuzzyMatcher 로 매겨 `fixedOrder` 가 아니면 정렬에 쓴다. 매칭 안 되면 제외.
public enum AlfredResultsFilter {
    public struct Match<Element>: Sendable where Element: Sendable {
        public var element: Element
        public var score: Double
    }

    /// `items` 중 `query` 에 맞는 것. `text` 는 항목에서 비교할 문자열을 꺼낸다. 빈 질의면 전부 (점수 1).
    public static func filter<Element: Sendable>(
        _ items: [Element],
        query: String,
        mode: AlfredResultsMatchMode = .exactFromStartOrWhitespace,
        fixedOrder: Bool = true,
        text: (Element) -> String
    ) -> [Match<Element>] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items.map { Match(element: $0, score: 1) } }
        var results: [Match<Element>] = []
        for (index, item) in items.enumerated() {
            let target = text(item)
            guard Self.matches(query: trimmed, target: target, mode: mode) else { continue }
            let score = FuzzyMatcher.match(trimmed, in: target)?.score ?? 0.5
            // 고정 순서는 원래 위치를 점수로 쓴다 (안정 정렬 대용)
            results.append(Match(element: item, score: fixedOrder ? 1 - Double(index) * 1e-9 : score))
        }
        if !fixedOrder {
            results.sort { $0.score > $1.score }
        }
        return results
    }

    public static func matches(query: String, target: String, mode: AlfredResultsMatchMode) -> Bool {
        let q = fold(query)
        let t = fold(target)
        guard !q.isEmpty, !t.isEmpty else { return false }
        switch mode {
        case .exactFromStart:
            return t.hasPrefix(q)
        case .exactFromStartOrWhitespace:
            return startsAtWordBoundary(q, in: t)
        case .wordsAnyOrder:
            return q.split(whereSeparator: \.isWhitespace).allSatisfy { startsAtWordBoundary(String($0), in: t) }
        case .wordsSequential:
            var searchStart = t.startIndex
            for word in q.split(whereSeparator: \.isWhitespace) {
                guard let range = wordBoundaryRange(String(word), in: t, from: searchStart) else { return false }
                searchStart = range.upperBound
            }
            return true
        }
    }

    /// 소문자화 + 발음 구별 부호 제거 (한글은 그대로)
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func startsAtWordBoundary(_ needle: String, in haystack: String) -> Bool {
        wordBoundaryRange(needle, in: haystack, from: haystack.startIndex) != nil
    }

    /// `from` 이후에서 단어 경계(처음 또는 공백·구두점 뒤)에서 시작하는 `needle` 의 범위
    static func wordBoundaryRange(_ needle: String, in haystack: String, from: String.Index) -> Range<String.Index>? {
        var searchRange = from..<haystack.endIndex
        while let range = haystack.range(of: needle, options: [], range: searchRange) {
            if range.lowerBound == haystack.startIndex {
                return range
            }
            let previous = haystack[haystack.index(before: range.lowerBound)]
            if previous.isWhitespace || previous.isPunctuation || previous.isSymbol {
                return range
            }
            guard range.lowerBound < haystack.endIndex else { break }
            searchRange = haystack.index(after: range.lowerBound)..<haystack.endIndex
        }
        return nil
    }
}

/// 조건·필터 유틸리티의 비교. 순수 함수.
public enum AlfredConditionEvaluator {
    /// `input` 이 `condition` 에 맞는지. 정규식은 ICU(NSRegularExpression).
    public static func matches(input: String, matchString: String, mode: AlfredMatchMode, caseSensitive: Bool) -> Bool {
        let lhs = caseSensitive ? input : input.lowercased()
        let rhs = caseSensitive ? matchString : matchString.lowercased()
        switch mode {
        case .isEqual: return lhs == rhs
        case .isNotEqual: return lhs != rhs
        case .isGreaterThan: return compareNumbersOrStrings(lhs, rhs) == .orderedDescending
        case .isLessThan: return compareNumbersOrStrings(lhs, rhs) == .orderedAscending
        case .matchesRegex: return regexMatches(input, pattern: matchString, caseSensitive: caseSensitive)
        case .doesNotMatchRegex: return !regexMatches(input, pattern: matchString, caseSensitive: caseSensitive)
        // 빈 문자열은 모든 문자열에 "들어 있다" (Foundation 의 contains("") 는 false 라 따로 본다)
        case .contains: return rhs.isEmpty || lhs.contains(rhs)
        case .doesNotContain: return !(rhs.isEmpty || lhs.contains(rhs))
        case .exists: return !input.isEmpty
        case .doesNotExist: return input.isEmpty
        }
    }

    /// 조건들을 순서대로 보고 처음 맞는 조건의 uid. 없으면 nil (else).
    public static func firstMatchingCondition(_ conditional: AlfredConditionalUtility, query: String, variables: [String: String]) -> AlfredCondition? {
        conditional.conditions.first { condition in
            let input = AlfredTemplate.substitute(condition.inputString, query: query, variables: variables)
            let match = AlfredTemplate.substitute(condition.matchString, query: query, variables: variables)
            return matches(input: input, matchString: match, mode: condition.matchMode, caseSensitive: condition.isCaseSensitive)
        }
    }

    public static func passes(_ filter: AlfredFilterUtility, query: String, variables: [String: String]) -> Bool {
        let input = AlfredTemplate.substitute(filter.inputString, query: query, variables: variables)
        let match = AlfredTemplate.substitute(filter.matchString, query: query, variables: variables)
        return matches(input: input, matchString: match, mode: filter.matchMode, caseSensitive: filter.isCaseSensitive)
    }

    private static func compareNumbersOrStrings(_ a: String, _ b: String) -> ComparisonResult {
        if let x = Double(a.trimmingCharacters(in: .whitespaces)), let y = Double(b.trimmingCharacters(in: .whitespaces)) {
            return x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame)
        }
        return a.compare(b)
    }

    private static func regexMatches(_ input: String, pattern: String, caseSensitive: Bool) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseSensitive ? [] : [.caseInsensitive]) else { return false }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.firstMatch(in: input, options: [], range: range) != nil
    }
}
