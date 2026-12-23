import Foundation
import Testing
@testable import ToktokCore

@Suite("AlfredResultsFilter")
struct AlfredResultsFilterTests {
    // MARK: matches()

    @Test(arguments: [
        ("saf", "Safari", true),
        ("SAF", "safari", true),
        ("safari tech", "Safari Technology Preview", true),
        ("fari", "Safari", false),
        ("tech", "Safari Technology Preview", false),
        ("네이", "네이버 지도", true),
        ("지도", "네이버 지도", false),
        ("eco", "École", true),
    ])
    func exactFromStart(query: String, target: String, expected: Bool) {
        #expect(AlfredResultsFilter.matches(query: query, target: target, mode: .exactFromStart) == expected)
    }

    @Test(arguments: [
        ("vis", "Visual Studio Code", true),
        ("stu", "Visual Studio Code", true),
        ("studio code", "Visual Studio Code", true),
        ("udio", "Visual Studio Code", false),
        ("code", "Xcode", false),
        // 구두점·기호 뒤도 단어 경계
        ("app", "my-app", true),
        ("bar", "foo_bar", true),
        ("bar", "foo.bar", true),
        ("bar", "foo+bar", true),
        ("bar", "(bar)", true),
        // 대소문자·발음 구별 부호 무시 (양쪽 다)
        ("ÉCO", "petite école", true),
        ("eco", "Petite École", true),
        ("cafe", "Le Café", true),
        // 한글
        ("지도", "네이버 지도", true),
        ("네이버", "네이버 지도", true),
        ("도", "네이버 지도", false),
        ("버", "네이버", false),
        // 처음 나온 위치가 경계가 아니어도 뒤에 경계 위치가 있으면 맞다
        ("ab", "xab ab", true),
        // 앞뒤 공백은 무시
        ("  saf  ", "Safari", true),
    ])
    func exactFromStartOrWhitespace(query: String, target: String, expected: Bool) {
        #expect(AlfredResultsFilter.matches(query: query, target: target, mode: .exactFromStartOrWhitespace) == expected)
    }

    @Test(arguments: [
        ("studio vis", "Visual Studio Code", true),
        ("code visual", "Visual Studio Code", true),
        ("vis   co", "Visual Studio Code", true),
        ("studio xyz", "Visual Studio Code", false),
        ("isual", "Visual Studio Code", false),
        ("지도 네이", "네이버 지도", true),
        ("도 네이", "네이버 지도", false),
        ("app my", "my-app", true),
    ])
    func wordsAnyOrder(query: String, target: String, expected: Bool) {
        #expect(AlfredResultsFilter.matches(query: query, target: target, mode: .wordsAnyOrder) == expected)
    }

    @Test(arguments: [
        ("vis code", "Visual Studio Code", true),
        ("vis stu co", "Visual Studio Code", true),
        ("code vis", "Visual Studio Code", false),
        ("vis vis", "Visual Studio", false),
        ("vis vis", "vis vis", true),
        ("네이 지도", "네이버 지도", true),
        ("지도 네이", "네이버 지도", false),
        ("udio code", "Visual Studio Code", false),
    ])
    func wordsSequential(query: String, target: String, expected: Bool) {
        #expect(AlfredResultsFilter.matches(query: query, target: target, mode: .wordsSequential) == expected)
    }

    @Test(arguments: [AlfredResultsMatchMode.exactFromStartOrWhitespace, .exactFromStart, .wordsAnyOrder, .wordsSequential])
    func emptyQueryOrTargetNeverMatches(mode: AlfredResultsMatchMode) {
        #expect(AlfredResultsFilter.matches(query: "", target: "Safari", mode: mode) == false)
        #expect(AlfredResultsFilter.matches(query: "   ", target: "Safari", mode: mode) == false)
        #expect(AlfredResultsFilter.matches(query: "saf", target: "", mode: mode) == false)
    }

    // MARK: filter()

    @Test func emptyQueryReturnsEverythingWithScoreOne() {
        let items = ["b", "a", "c"]
        for query in ["", "   ", "\n"] {
            let results = AlfredResultsFilter.filter(items, query: query, fixedOrder: false) { $0 }
            #expect(results.map(\.element) == items)
            #expect(results.allSatisfy { $0.score == 1 })
        }
    }

    @Test func fixedOrderPreservesOriginalOrder() {
        let items = ["Safari Technology Preview", "Firefox", "Safari"]
        let results = AlfredResultsFilter.filter(items, query: "saf", mode: .exactFromStart, fixedOrder: true) { $0 }
        #expect(results.map(\.element) == ["Safari Technology Preview", "Safari"])
        // 점수도 원래 순서대로 내려간다
        #expect(results[0].score > results[1].score)

        let exact = AlfredResultsFilter.filter(items, query: "safari", mode: .exactFromStart, fixedOrder: true) { $0 }
        #expect(exact.map(\.element) == ["Safari Technology Preview", "Safari"])
    }

    @Test func fixedOrderIsTheDefault() {
        let items = ["Safari Technology Preview", "Safari"]
        let results = AlfredResultsFilter.filter(items, query: "safari") { $0 }
        #expect(results.map(\.element) == ["Safari Technology Preview", "Safari"])
    }

    @Test func unfixedOrderSortsByScoreWithExactTitleFirst() {
        let items = ["Safari Technology Preview", "Firefox", "Safari"]
        let results = AlfredResultsFilter.filter(items, query: "safari", mode: .exactFromStart, fixedOrder: false) { $0 }
        #expect(results.map(\.element) == ["Safari", "Safari Technology Preview"])
        #expect(results[0].score == 1.0)
        #expect(results[0].score > results[1].score)

        let code = AlfredResultsFilter.filter(["Visual Studio Code", "Xcode", "Code"], query: "code", fixedOrder: false) { $0 }
        #expect(code.map(\.element) == ["Code", "Visual Studio Code"])
    }

    @Test func textClosureChoosesComparedString() {
        let items = [
            AlfredListItem(title: "카카오맵", arg: "kakao", match: "kakao map"),
            AlfredListItem(title: "Mapper", arg: "mapper"),
            AlfredListItem(title: "map ignored", arg: "ignored", match: "something else"),
        ]
        let results = AlfredResultsFilter.filter(items, query: "map", fixedOrder: true) { $0.matchText }
        #expect(results.map(\.element.arg) == ["kakao", "mapper"])

        let byTitle = AlfredResultsFilter.filter(items, query: "map", fixedOrder: true) { $0.title }
        #expect(byTitle.map(\.element.arg) == ["mapper", "ignored"])
    }

    @Test func filterUsesMode() {
        let items = ["Visual Studio Code", "Code Visual"]
        let sequential = AlfredResultsFilter.filter(items, query: "visual code", mode: .wordsSequential) { $0 }
        #expect(sequential.map(\.element) == ["Visual Studio Code"])
        let anyOrder = AlfredResultsFilter.filter(items, query: "visual code", mode: .wordsAnyOrder) { $0 }
        #expect(anyOrder.map(\.element) == ["Visual Studio Code", "Code Visual"])
        let none = AlfredResultsFilter.filter(items, query: "zzz") { $0 }
        #expect(none.isEmpty)
    }
}

@Suite("AlfredConditionEvaluator")
struct AlfredConditionEvaluatorTests {
    private func check(_ input: String, _ mode: AlfredMatchMode, _ match: String, caseSensitive: Bool = false) -> Bool {
        AlfredConditionEvaluator.matches(input: input, matchString: match, mode: mode, caseSensitive: caseSensitive)
    }

    @Test func rawValuesFollowAlfredMenuOrder() {
        #expect(AlfredMatchMode(rawValue: 0) == .isEqual)
        #expect(AlfredMatchMode(rawValue: 4) == .matchesRegex)
        #expect(AlfredMatchMode(rawValue: 9) == .doesNotExist)
        #expect(AlfredMatchMode(rawValue: 10) == nil)
    }

    @Test func isEqualAndIsNotEqual() {
        #expect(check("Hello", .isEqual, "hello"))
        #expect(check("Hello", .isEqual, "hello", caseSensitive: true) == false)
        #expect(check("Hello", .isEqual, "Hello", caseSensitive: true))
        #expect(check("한글", .isEqual, "한글"))
        #expect(check("", .isEqual, ""))
        #expect(check("Hello", .isNotEqual, "hello") == false)
        #expect(check("Hello", .isNotEqual, "hello", caseSensitive: true))
        #expect(check("a", .isNotEqual, "b"))
    }

    @Test func greaterAndLessCompareNumbersWhenBothNumeric() {
        // 문자열로 비교하면 "10" < "9" 지만 숫자로는 10 > 9
        #expect(check("10", .isGreaterThan, "9"))
        #expect(check("9", .isGreaterThan, "10") == false)
        #expect(check("9", .isLessThan, "10"))
        #expect(check("10", .isLessThan, "9") == false)
        #expect(check("2.5", .isGreaterThan, "2.25"))
        #expect(check("-1", .isLessThan, "0"))
        #expect(check(" 10 ", .isGreaterThan, "9"))
        // 같은 값은 크지도 작지도 않다
        #expect(check("5", .isGreaterThan, "5.0") == false)
        #expect(check("5", .isLessThan, "5.0") == false)
    }

    @Test func greaterAndLessCompareStringsOtherwise() {
        #expect(check("b", .isGreaterThan, "a"))
        #expect(check("a", .isLessThan, "b"))
        #expect(check("abc", .isGreaterThan, "abd") == false)
        // 한쪽만 숫자면 문자열 비교: "10" < "9a"
        #expect(check("10", .isGreaterThan, "9a") == false)
        #expect(check("10", .isLessThan, "9a"))
        // 대소문자 무시면 "B" 는 "b" 로 비교된다
        #expect(check("B", .isGreaterThan, "a"))
        #expect(check("B", .isLessThan, "a") == false)
        #expect(check("b", .isGreaterThan, "B") == false)
    }

    @Test func regexIsCaseInsensitiveUnlessCaseSensitive() {
        #expect(check("Hello World", .matchesRegex, "^hello"))
        #expect(check("Hello World", .matchesRegex, "^hello", caseSensitive: true) == false)
        #expect(check("Hello World", .matchesRegex, "^Hello", caseSensitive: true))
        // 부분 일치면 충분하다
        #expect(check("abc", .matchesRegex, "b"))
        #expect(check("2026-10-21", .matchesRegex, #"^\d{4}-\d{2}-\d{2}$"#))
        #expect(check("한글 입력", .matchesRegex, "^한글"))
        #expect(check("abc", .doesNotMatchRegex, "^x"))
        #expect(check("abc", .doesNotMatchRegex, "^A") == false)
        #expect(check("abc", .doesNotMatchRegex, "^A", caseSensitive: true))
    }

    @Test func invalidRegexNeverMatches() {
        #expect(check("(", .matchesRegex, "(") == false)
        #expect(check("abc", .matchesRegex, "[a-") == false)
        // 현재 동작: doesNotMatchRegex 는 matchesRegex 의 부정이라 잘못된 정규식이면 true 가 된다
        #expect(check("abc", .doesNotMatchRegex, "[a-"))
    }

    @Test func containsAndDoesNotContain() {
        #expect(check("Hello World", .contains, "WORLD"))
        #expect(check("Hello World", .contains, "WORLD", caseSensitive: true) == false)
        #expect(check("네이버 지도", .contains, "지도"))
        // 빈 비교값은 모든 문자열에 들어 있다
        #expect(check("anything", .contains, ""))
        #expect(check("anything", .doesNotContain, "") == false)
        #expect(check("Hello World", .doesNotContain, "xyz"))
        #expect(check("Hello World", .doesNotContain, "world") == false)
        #expect(check("Hello World", .doesNotContain, "world", caseSensitive: true))
    }

    @Test func existsAndDoesNotExistIgnoreMatchString() {
        #expect(check("x", .exists, ""))
        #expect(check("x", .exists, "unrelated"))
        #expect(check(" ", .exists, ""))
        #expect(check("", .exists, "x") == false)
        #expect(check("", .doesNotExist, "x"))
        #expect(check("x", .doesNotExist, "") == false)
    }

    // MARK: 조건 분기

    private let conditional = AlfredConditionalUtility(conditions: [
        AlfredCondition(uid: "A", inputString: "{query}", matchString: "a", matchMode: .isEqual),
        AlfredCondition(uid: "B", inputString: "{query}", matchString: "b", matchMode: .contains),
        AlfredCondition(uid: "C", inputString: "{query}", matchString: "a", matchMode: .contains),
    ], elseLabel: "else")

    @Test func firstMatchingConditionReturnsFirstInOrder() {
        // "a" 는 A 와 C 둘 다 맞지만 앞의 것
        #expect(AlfredConditionEvaluator.firstMatchingCondition(conditional, query: "a", variables: [:])?.uid == "A")
        // "ab" 는 B 와 C 가 맞는다
        #expect(AlfredConditionEvaluator.firstMatchingCondition(conditional, query: "ab", variables: [:])?.uid == "B")
        #expect(AlfredConditionEvaluator.firstMatchingCondition(conditional, query: "xa", variables: [:])?.uid == "C")
        #expect(AlfredConditionEvaluator.firstMatchingCondition(conditional, query: "zzz", variables: [:]) == nil)
        #expect(AlfredConditionEvaluator.firstMatchingCondition(AlfredConditionalUtility(), query: "a", variables: [:]) == nil)
    }

    @Test func conditionTemplatesUseQueryAndVariables() {
        let utility = AlfredConditionalUtility(conditions: [
            AlfredCondition(uid: "dark", inputString: "{var:mode}", matchString: "{query}", matchMode: .isEqual),
            AlfredCondition(uid: "big", inputString: "{var:count}", matchString: "{var:limit}", matchMode: .isGreaterThan),
            AlfredCondition(uid: "ko", inputString: "{var:lang}-{query}", matchString: "^ko-", matchMode: .matchesRegex, isCaseSensitive: true),
        ])
        #expect(AlfredConditionEvaluator.firstMatchingCondition(utility, query: "DARK", variables: ["mode": "dark"])?.uid == "dark")
        #expect(AlfredConditionEvaluator.firstMatchingCondition(utility, query: "light", variables: ["mode": "dark", "count": "12", "limit": "9"])?.uid == "big")
        #expect(AlfredConditionEvaluator.firstMatchingCondition(utility, query: "x", variables: ["mode": "dark", "count": "1", "limit": "9", "lang": "ko"])?.uid == "ko")
        #expect(AlfredConditionEvaluator.firstMatchingCondition(utility, query: "x", variables: ["lang": "KO"]) == nil)
    }

    // MARK: 필터 유틸리티

    @Test func filterUtilityPasses() {
        let filter = AlfredFilterUtility(inputString: "{query}", matchString: "abc", matchMode: .contains, isCaseSensitive: true)
        #expect(AlfredConditionEvaluator.passes(filter, query: "xxabcxx", variables: [:]))
        #expect(AlfredConditionEvaluator.passes(filter, query: "ABC", variables: [:]) == false)

        let exists = AlfredFilterUtility(inputString: "{var:token}", matchMode: .exists)
        #expect(AlfredConditionEvaluator.passes(exists, query: "q", variables: ["token": "1"]))
        #expect(AlfredConditionEvaluator.passes(exists, query: "q", variables: ["token": ""]) == false)
        #expect(AlfredConditionEvaluator.passes(exists, query: "q", variables: [:]) == false)

        let templated = AlfredFilterUtility(inputString: "{query}", matchString: "{var:expected}", matchMode: .isEqual)
        #expect(AlfredConditionEvaluator.passes(templated, query: "Yes", variables: ["expected": "yes"]))
        #expect(AlfredConditionEvaluator.passes(templated, query: "no", variables: ["expected": "yes"]) == false)
    }
}
