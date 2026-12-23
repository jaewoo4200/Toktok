import Foundation
import Testing
@testable import ToktokCore

/// 결정적인 난수 (SplitMix64). 같은 씨앗이면 같은 수열.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// 유틸리티 객체의 순수 계산 (workflows-19)
@Suite("AlfredUtilities")
struct AlfredUtilitiesTests {
    // MARK: Transform

    @Test(arguments: [
        (AlfredTransformKind.trimWhitespace, "  a b \n", "a b"),
        (.upperCase, "Hello é", "HELLO É"),
        (.lowerCase, "Hello É", "hello é"),
        (.capitalCase, "hello world", "Hello World"),
        (.reverse, "abc한글", "글한cba"),
        (.stripDiacritics, "Crème Brûlée", "Creme Brulee"),
        (.stripDiacritics, "한글", "한글"),
        (.stripNonAlphanumeric, "a-b_c 1!한", "abc1한"),
    ])
    func transform(kind: AlfredTransformKind, input: String, expected: String) {
        #expect(AlfredUtilities.transform(input, kind: kind) == expected)
    }

    @Test func unknownTransformPassesThrough() {
        #expect(AlfredUtilities.transform(" x ", kind: nil) == " x ")
        #expect(AlfredUtilities.transform(" x ", with: AlfredTransformUtility(type: 99)) == " x ")
        #expect(AlfredUtilities.transform(" x ", with: AlfredTransformUtility(type: 0)) == "x")
    }

    // MARK: Replace

    struct ReplaceCase: Sendable, CustomTestStringConvertible {
        let input: String
        let utility: AlfredReplaceUtility
        let expected: String
        var testDescription: String { "\(utility.mode) \(utility.matchString) ← \(input)" }
    }

    static let replaceCases: [ReplaceCase] = [
        // 문자열: 모두 바꾸고 대소문자를 가린다
        ReplaceCase(input: "dl=0&dl=0", utility: AlfredReplaceUtility(mode: .string, matchString: "dl=0", replaceString: "dl=1"), expected: "dl=1&dl=1"),
        ReplaceCase(input: "ABC abc", utility: AlfredReplaceUtility(mode: .string, matchString: "abc", replaceString: "x"), expected: "ABC x"),
        ReplaceCase(input: "a.b", utility: AlfredReplaceUtility(mode: .string, matchString: ".", replaceString: "-"), expected: "a-b"),
        ReplaceCase(input: "그대로", utility: AlfredReplaceUtility(mode: .string, matchString: "", replaceString: "x"), expected: "그대로"),
        // 정규식: $1 캡처, 대소문자 무시, 줄 단위 앵커
        ReplaceCase(
            input: "https://github.com/owner/repo/issues",
            utility: AlfredReplaceUtility(mode: .regex, matchString: #".*github.com\/([^\/?]*\/[^\/?]*).*"#, replaceString: "$1"),
            expected: "owner/repo"
        ),
        ReplaceCase(input: "camelCaseName", utility: AlfredReplaceUtility(mode: .regex, matchString: "(?<!^)([A-Z])(?!$)", replaceString: "-$1"), expected: "camel-Case-Name"),
        ReplaceCase(input: "Hello hello", utility: AlfredReplaceUtility(mode: .regex, matchString: "hello", replaceString: "x", regexCaseInsensitive: true), expected: "x x"),
        ReplaceCase(input: "Hello hello", utility: AlfredReplaceUtility(mode: .regex, matchString: "hello", replaceString: "x"), expected: "Hello x"),
        ReplaceCase(input: "a\nb", utility: AlfredReplaceUtility(mode: .regex, matchString: "^", replaceString: "- ", regexMultiline: true), expected: "- a\n- b"),
        ReplaceCase(input: "a\nb", utility: AlfredReplaceUtility(mode: .regex, matchString: "^", replaceString: "- "), expected: "- a\nb"),
        ReplaceCase(input: "line\n\n", utility: AlfredReplaceUtility(mode: .regex, matchString: #"\n+$"#, replaceString: ""), expected: "line"),
        ReplaceCase(input: "그대로", utility: AlfredReplaceUtility(mode: .regex, matchString: "", replaceString: "x"), expected: "그대로"),
        // 빈 입력일 때만
        ReplaceCase(input: "", utility: AlfredReplaceUtility(mode: .emptyInput, replaceString: "기본값"), expected: "기본값"),
        ReplaceCase(input: "있음", utility: AlfredReplaceUtility(mode: .emptyInput, replaceString: "기본값"), expected: "있음"),
        ReplaceCase(input: " ", utility: AlfredReplaceUtility(mode: .emptyInput, replaceString: "기본값"), expected: " "),
    ]

    @Test(arguments: replaceCases)
    func replace(_ case: ReplaceCase) {
        #expect(AlfredUtilities.replace(`case`.input, with: `case`.utility) == .success(`case`.expected))
    }

    @Test func invalidRegexFails() {
        let result = AlfredUtilities.replace("x", with: AlfredReplaceUtility(mode: .regex, matchString: "(", replaceString: ""))
        #expect(result == .failure(.invalidRegex("(")))
        #expect(!AlfredUtilityError.invalidRegex("(").message.isEmpty)
    }

    // MARK: Split / Join

    @Test func splitIntoVariablesKeepsArgument() {
        let utility = AlfredSplitUtility(delimiter: "x", output: .variables, variablePrefix: "size")
        let result = AlfredUtilities.split("800 x 600", with: utility)
        #expect(result.arguments == ["800 x 600"])
        #expect(result.variables == ["size1": "800", "size2": "600"])
    }

    @Test func splitIntoArguments() {
        let utility = AlfredSplitUtility(delimiter: "\t", output: .arguments, trimsArguments: false)
        let result = AlfredUtilities.split("a\t b\t\t", with: utility)
        #expect(result.arguments == ["a", " b", "", ""])
        #expect(result.variables.isEmpty)
    }

    @Test(arguments: [
        ("a, b ,,c", ",", true, false, ["a", "b", "", "c"]),
        ("a, b ,,c", ",", true, true, ["a", "b", "c"]),
        ("a, b , ,c", ",", false, true, ["a", " b ", " ", "c"]),
        ("10:30", ":", true, false, ["10", "30"]),
        ("하나||둘", "||", true, false, ["하나", "둘"]),
        ("abc", "", true, false, ["abc"]),
        ("", ",", true, false, [""]),
        ("", ",", true, true, []),
    ])
    func splitParts(input: String, delimiter: String, trims: Bool, discardsEmpty: Bool, expected: [String]) {
        let utility = AlfredSplitUtility(delimiter: delimiter, output: .arguments, trimsArguments: trims, discardsEmptyArguments: discardsEmpty)
        #expect(AlfredUtilities.split(input, with: utility).arguments == expected)
    }

    @Test(arguments: [
        (["a", "b", "c"], "\n", "a\nb\nc"),
        (["a", "b"], ", ", "a, b"),
        (["a", "b"], "", "ab"),
        (["하나"], ",", "하나"),
        ([], ",", ""),
    ])
    func join(arguments: [String], delimiter: String, expected: String) {
        #expect(AlfredUtilities.join(arguments, with: AlfredJoinUtility(delimiter: delimiter)) == expected)
    }

    @Test func splitThenJoinRoundTrips() {
        let parts = AlfredUtilities.split("a,b,c", with: AlfredSplitUtility(delimiter: ",", output: .arguments)).arguments
        #expect(AlfredUtilities.join(parts, with: AlfredJoinUtility(delimiter: ",")) == "a,b,c")
    }

    // MARK: Random

    @Test func randomNumberStaysInInclusiveRange() {
        var generator = SeededGenerator(state: 1)
        var seen = Set<String>()
        for _ in 0..<200 {
            let result = AlfredUtilities.random(AlfredRandomUtility(kind: .number, minNumber: " -2 ", maxNumber: "2"), using: &generator)
            guard case .success(let text) = result, let value = Int(text) else {
                Issue.record("정수가 아니다: \(result)")
                return
            }
            #expect((-2...2).contains(value))
            seen.insert(text)
        }
        #expect(seen == ["-2", "-1", "0", "1", "2"], "양 끝을 포함한다")
    }

    @Test func randomNumberEdgeCases() {
        var generator = SeededGenerator(state: 7)
        #expect(AlfredUtilities.random(AlfredRandomUtility(kind: .number, minNumber: "5", maxNumber: "5"), using: &generator) == .success("5"))
        // 거꾸로 적어도 범위로 본다, 정수로 떨어지는 소수 표기도 받는다
        let swapped = AlfredUtilities.random(AlfredRandomUtility(kind: .number, minNumber: "10", maxNumber: "8.0"), using: &generator)
        #expect(["8", "9", "10"].map { Result<String, AlfredUtilityError>.success($0) }.contains(swapped))
        #expect(AlfredUtilities.random(AlfredRandomUtility(kind: .number, minNumber: "a", maxNumber: "3"), using: &generator) == .failure(.invalidNumber("a")))
        #expect(AlfredUtilities.random(AlfredRandomUtility(kind: .number, minNumber: "1", maxNumber: "2.5"), using: &generator) == .failure(.invalidNumber("2.5")))
        #expect(AlfredUtilities.random(AlfredRandomUtility(kind: .number, minNumber: "", maxNumber: "3"), using: &generator) == .failure(.invalidNumber("")))
    }

    @Test func randomWordFromNewlineOrCommaList() {
        var generator = SeededGenerator(state: 3)
        var seen = Set<String>()
        for _ in 0..<100 {
            let result = AlfredUtilities.random(AlfredRandomUtility(kind: .word, words: "사과, 배\n\n 감 ,"), using: &generator)
            guard case .success(let word) = result else {
                Issue.record("\(result)")
                return
            }
            seen.insert(word)
        }
        #expect(seen == ["사과", "배", "감"], "빈 항목은 뺀다")
        #expect(AlfredUtilities.random(AlfredRandomUtility(kind: .word, words: " ,\n"), using: &generator) == .failure(.emptyWordList))
    }

    @Test func randomUUIDIsVersion4AndDeterministicForSeed() throws {
        var first = SeededGenerator(state: 42)
        var second = SeededGenerator(state: 42)
        let a = try AlfredUtilities.random(AlfredRandomUtility(kind: .uuid), using: &first).get()
        let b = try AlfredUtilities.random(AlfredRandomUtility(kind: .uuid), using: &second).get()
        #expect(a == b)
        let uuid = try #require(UUID(uuidString: a))
        #expect(uuid.uuidString == a, "대문자 표준 표기")
        let characters = Array(a)
        #expect(characters[14] == "4", "버전 4")
        #expect(["8", "9", "A", "B"].contains(characters[19]), "RFC 4122 변형")
        let c = try AlfredUtilities.random(AlfredRandomUtility(kind: .uuid), using: &first).get()
        #expect(c != a)
    }

    // MARK: Expression

    @Test(arguments: [
        ("5 * 60", "300"),
        ("10 / 4", "2.5"),
        ("1/3", "0.3333333333"),
        ("1000 * 1000", "1000000"),
        ("2^10 + 1", "1025"),
        (" 7 ", "7"),
        ("-3 + 1", "-2"),
    ])
    func expression(input: String, expected: String) {
        #expect(AlfredUtilities.evaluate(AlfredExpressionUtility(expression: input)) == .success(expected))
    }

    @Test func expressionErrors() {
        #expect(AlfredUtilities.evaluate(AlfredExpressionUtility(expression: "1/0")) == .failure(.expression(.divisionByZero)))
        guard case .failure(.expression) = AlfredUtilities.evaluate(AlfredExpressionUtility(expression: "2 +")) else {
            Issue.record("구문 오류가 실패로 오지 않았다")
            return
        }
        #expect(!AlfredUtilityError.expression(.divisionByZero).message.isEmpty)
    }
}
