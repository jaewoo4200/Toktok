import Foundation
import Testing
@testable import ToktokCore

@Suite("DefinitionText")
struct DefinitionTextTests {
    @Test func englishNumberedSenses() {
        let text = "apple ap·ple | ˈap(ə)l | noun 1 the round fruit of a tree of the rose family. • an unrelated fruit. 2 (also apple tree) the tree which bears apples. PHRASES the apple of one's eye a person cherished. ORIGIN Old English æppel."
        let summary = DefinitionText.summarize(text)
        #expect(summary.head == "apple ap·ple | ˈap(ə)l | noun")
        #expect(summary.senses == [
            "the round fruit of a tree of the rose family. • an unrelated fruit.",
            "(also apple tree) the tree which bears apples.",
        ])
    }

    @Test func numbersInsideTextAreNotSenses() {
        let text = "serendipity ser·en·dip·i·ty | ˌserənˈdipədē | noun the occurrence of events by chance. ORIGIN 1754: coined by Horace Walpole."
        let summary = DefinitionText.summarize(text)
        #expect(summary.senses.isEmpty)
        #expect(summary.head == "serendipity ser·en·dip·i·ty | ˌserənˈdipədē | noun the occurrence of events by chance.")
    }

    @Test func outOfOrderNumbersAreIgnored() {
        let summary = DefinitionText.summarize("word noun 1 first meaning with 3 apples 2 second meaning")
        #expect(summary.senses == ["first meaning with 3 apples", "second meaning"])
    }

    @Test func restartedNumberingForAnotherPartOfSpeech() {
        let summary = DefinitionText.summarize("run verb 1 move fast 2 manage noun 1 an act of running")
        #expect(summary.head == "run verb")
        #expect(summary.senses == ["move fast", "manage noun", "an act of running"])
    }

    @Test func koreanBracketAndDotNumbers() {
        let bracketed = DefinitionText.summarize("가다 동사 「1」 한 곳에서 다른 곳으로 옮기다. 「2」 시간이 지나다.")
        #expect(bracketed.head == "가다 동사")
        #expect(bracketed.senses == ["한 곳에서 다른 곳으로 옮기다.", "시간이 지나다."])
        let dotted = DefinitionText.summarize("사과 명사 1. 사과나무의 열매. 2. 잘못을 빎.")
        #expect(dotted.senses == ["사과나무의 열매.", "잘못을 빎."])
    }

    @Test func unnumberedKoreanDefinitionStaysInHead() {
        let text = "컴퓨ː터 (computer) 명사〔electronic computer〕 전자 회로를 이용한 고속 자동 계산기.\n 셈틀. "
        let summary = DefinitionText.summarize(text)
        #expect(summary.senses.isEmpty)
        #expect(summary.head == "컴퓨ː터 (computer) 명사〔electronic computer〕 전자 회로를 이용한 고속 자동 계산기. 셈틀.")
    }

    @Test func collapsesWhitespace() {
        #expect(DefinitionText.collapseWhitespace("  a \n\n b\t c  ") == "a b c")
        #expect(DefinitionText.summarize("").head == "")
    }

    @Test func trailingNumberWithoutContentIsNotASense() {
        let summary = DefinitionText.summarize("version noun 2")
        #expect(summary.senses.isEmpty)
        #expect(summary.head == "version noun 2")
    }
}
