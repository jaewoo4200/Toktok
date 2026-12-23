import Foundation
import Testing
@testable import ToktokCore

@Suite("CalculatorContinuation")
struct CalculatorContinuationTests {
    private let keywords: Set<String> = ["="]

    @Test(arguments: [
        ("2+3", "5"),
        ("10/4", "2.5"),
        ("1,000*3", "3000"),
        ("2-5", "-3"),
        ("$1,200*3", "3600"),
    ])
    func defaultModeExpressionBecomesResult(previous: String, expected: String) {
        #expect(CalculatorContinuation.rewrite(previous: previous, current: previous + "=", keywords: keywords) == expected)
    }

    @Test func keywordModeKeepsTheKeyword() {
        #expect(CalculatorContinuation.rewrite(previous: "=2+3", current: "=2+3=", keywords: keywords) == "=5")
        #expect(CalculatorContinuation.rewrite(previous: "= 2^10", current: "= 2^10=", keywords: keywords) == "= 1024")
        #expect(CalculatorContinuation.rewrite(previous: "calc 2*3 ", current: "calc 2*3 =", keywords: ["calc"]) == "calc 6")
        // 키워드 모드는 수 하나도 이어 계산할 수 있다
        #expect(CalculatorContinuation.rewrite(previous: "=5", current: "=5=", keywords: keywords) == "=5")
    }

    @Test func leavesOtherInputAlone() {
        // 식이 아님, 계산 오류, 키워드만, 수 하나(기본 모드), = 를 끝에 하나 더한 게 아님
        #expect(CalculatorContinuation.rewrite(previous: "safari", current: "safari=", keywords: keywords) == nil)
        #expect(CalculatorContinuation.rewrite(previous: "1/0", current: "1/0=", keywords: keywords) == nil)
        #expect(CalculatorContinuation.rewrite(previous: "=", current: "==", keywords: keywords) == nil)
        #expect(CalculatorContinuation.rewrite(previous: "", current: "=", keywords: keywords) == nil)
        #expect(CalculatorContinuation.rewrite(previous: "42", current: "42=", keywords: keywords) == nil)
        #expect(CalculatorContinuation.rewrite(previous: "2+3", current: "2+3==", keywords: keywords) == nil)
        #expect(CalculatorContinuation.rewrite(previous: "2+3=5", current: "2+3=", keywords: keywords) == nil)
        #expect(CalculatorContinuation.rewrite(previous: "2+", current: "2+3", keywords: keywords) == nil)
        #expect(CalculatorContinuation.rewrite(previous: " 2+3", current: " 2+3=", keywords: keywords) == nil)
        #expect(CalculatorContinuation.rewrite(previous: "n 2+3", current: "n 2+3=", keywords: keywords) == nil)
    }

    @Test func usesAngleUnit() {
        #expect(CalculatorContinuation.rewrite(previous: "sin(90)", current: "sin(90)=", keywords: keywords, angleUnit: .degrees) == "1")
    }

    @Test func otherFeaturesKeywordQueriesAreLeftAlone() {
        // log 가 다른 기능(워크플로 등)의 키워드면 "log 2+3" 은 계산식이 아니다
        #expect(CalculatorContinuation.rewrite(previous: "log 2+3", current: "log 2+3=", keywords: keywords) != nil)
        #expect(CalculatorContinuation.rewrite(previous: "log 2+3", current: "log 2+3=", keywords: keywords, otherKeywords: ["log"]) == nil)
        #expect(CalculatorContinuation.rewrite(previous: "=2+3", current: "=2+3=", keywords: keywords, otherKeywords: ["log", "n"]) == "=5")
    }

}
