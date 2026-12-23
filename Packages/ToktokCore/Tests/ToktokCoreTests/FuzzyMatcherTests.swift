import Foundation
import Testing
@testable import ToktokCore

@Suite("FuzzyMatcher")
struct FuzzyMatcherTests {
    // MARK: 정규화

    @Test func normalizeLowercasesAndFoldsDiacriticsAndWidth() {
        #expect(FuzzyMatcher.normalize("Safari") == "safari")
        #expect(FuzzyMatcher.normalize("Café") == "cafe")
        #expect(FuzzyMatcher.normalize("ＡＢＣ") == "abc")
    }

    @Test func normalizeKeepsHangulSyllablesComposed() {
        let normalized = FuzzyMatcher.normalize("한글")
        #expect(normalized == "한글")
        #expect(normalized.count == 2)
        #expect(normalized.unicodeScalars.count == 2)
    }

    @Test func normalizeComposesDecomposedHangul() {
        let decomposed = "한글".decomposedStringWithCanonicalMapping
        #expect(decomposed.unicodeScalars.count == 6)
        let normalized = FuzzyMatcher.normalize(decomposed)
        #expect(normalized.unicodeScalars.map(\.value) == [0xD55C, 0xAE00])
        #expect(normalized.count == 2)
    }

    /// 빠른 경로(ASCII·한글은 소문자화만)가 folding 결과와 같은지 전 범위로 확인
    @Test func fastPathAgreesWithFullFolding() {
        var sample = ""
        for value in Array(0x20...0x7E) + Array(0x3131...0x318E) + Array(0xAC00...0xD7A3) {
            sample.unicodeScalars.append(Unicode.Scalar(UInt32(value))!)
        }
        let folded = sample
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
        #expect(FuzzyMatcher.normalize(sample).unicodeScalars.elementsEqual(folded.unicodeScalars))
    }

    // MARK: 종류 판정

    @Test func exactMatchIgnoresCase() throws {
        let result = try #require(FuzzyMatcher.match("safari", in: "Safari"))
        #expect(result.kind == .exact)
        #expect(result.score == 1.0)
        #expect(result.ranges == [0..<6])
        #expect(result.keyIndex == 0)
    }

    @Test func diacriticsAreIgnoredBothWays() throws {
        let plainQuery = try #require(FuzzyMatcher.match("cafe", in: "Café"))
        #expect(plainQuery.kind == .exact)
        #expect(plainQuery.ranges == [0..<4])
        let accentedQuery = try #require(FuzzyMatcher.match("café", in: "Cafe"))
        #expect(accentedQuery.kind == .exact)
    }

    @Test func prefixMatch() throws {
        let result = try #require(FuzzyMatcher.match("saf", in: "Safari"))
        #expect(result.kind == .prefix)
        #expect(result.ranges == [0..<3])
        #expect(result.score >= 0.85 && result.score <= 0.95)
    }

    @Test func shorterTargetWinsAmongPrefixMatches() throws {
        let short = try #require(FuzzyMatcher.match("saf", in: "Safari"))
        let long = try #require(FuzzyMatcher.match("saf", in: "Safari Technology Preview"))
        #expect(short.kind == .prefix)
        #expect(long.kind == .prefix)
        #expect(short.score > long.score)
    }

    @Test func acronymIsWordStart() throws {
        let result = try #require(FuzzyMatcher.match("vsc", in: "Visual Studio Code"))
        #expect(result.kind == .wordStart)
        #expect(result.ranges == [0..<1, 7..<8, 14..<15])
        #expect(result.score >= 0.60 && result.score <= 0.80)
    }

    @Test func acronymMaySkipWordsButScoresLower() throws {
        let full = try #require(FuzzyMatcher.match("vsc", in: "Visual Studio Code"))
        let skipping = try #require(FuzzyMatcher.match("vc", in: "Visual Studio Code"))
        #expect(skipping.kind == .wordStart)
        #expect(skipping.ranges == [0..<1, 14..<15])
        #expect(full.score > skipping.score)
    }

    @Test func substringAtWordBoundaryIsWordStart() throws {
        let result = try #require(FuzzyMatcher.match("stu", in: "Visual Studio"))
        #expect(result.kind == .wordStart)
        #expect(result.ranges == [7..<10])
        let longer = try #require(FuzzyMatcher.match("studio", in: "Visual Studio"))
        #expect(longer.score > result.score)
    }

    @Test func mixedAcronymAndWordPrefixIsWordStart() throws {
        let result = try #require(FuzzyMatcher.match("vscode", in: "Visual Studio Code"))
        #expect(result.kind == .wordStart)
        #expect(result.ranges == [0..<1, 7..<8, 14..<18])
    }

    @Test func camelCaseAndDigitTransitionsAreBoundaries() throws {
        let camel = try #require(FuzzyMatcher.match("edit", in: "TextEdit"))
        #expect(camel.kind == .wordStart)
        #expect(camel.ranges == [4..<8])
        let digit = try #require(FuzzyMatcher.match("pass", in: "1Password"))
        #expect(digit.kind == .wordStart)
        #expect(digit.ranges == [1..<5])
        let acronym = try #require(FuzzyMatcher.match("server", in: "HTTPServer"))
        #expect(acronym.kind == .wordStart)
    }

    @Test func separatorsStartWords() throws {
        for target in ["my-app", "my_app", "my.app", "my/app", "my (app)", "my [app]"] {
            let result = try #require(FuzzyMatcher.match("app", in: target), "\(target)")
            #expect(result.kind == .wordStart, "\(target)")
        }
    }

    @Test func substringInsideWordIsFuzzy() throws {
        let result = try #require(FuzzyMatcher.match("fari", in: "Safari"))
        #expect(result.kind == .fuzzy)
        #expect(result.ranges == [2..<6])
        #expect(result.score >= 0.20 && result.score <= 0.58)
    }

    @Test func scatteredSubsequenceIsFuzzy() throws {
        let result = try #require(FuzzyMatcher.match("sfr", in: "Safari"))
        #expect(result.kind == .fuzzy)
        #expect(result.ranges == [0..<1, 2..<3, 4..<5])
    }

    @Test func fuzzyPrefersAdjacentAlignment() throws {
        // d 는 Studio 와 Code 에 모두 있지만 e 와 붙어 있는 Code 의 d 를 고른다
        let result = try #require(FuzzyMatcher.match("de", in: "Visual Studio Code"))
        #expect(result.kind == .fuzzy)
        #expect(result.ranges == [16..<18])
    }

    @Test func singleCharacterPrefersWordBoundary() throws {
        let result = try #require(FuzzyMatcher.match("s", in: "Visual Studio"))
        #expect(result.kind == .wordStart)
        #expect(result.ranges == [7..<8])
    }

    @Test func acronymBeatsFuzzyAndKindsNeverOverlap() throws {
        let samples: [(String, String)] = [
            ("safari", "Safari"), ("visual studio code", "Visual Studio Code"),
            ("s", "Safari"), ("saf", "Safari Technology Preview"), ("visual studio cod", "Visual Studio Code"),
            ("vsc", "Visual Studio Code"), ("vc", "Visual Studio Code"), ("code", "Visual Studio Code"),
            ("c", "A B C D E F G H I J K L M N O P Q R S T U V W X Y Z Code"),
            ("fari", "Safari"), ("sfr", "Safari"), ("de", "Visual Studio Code"),
            ("tfariaa", "safaritfariaa"), ("x", "abcdefghijklmnopqrstuvwx"),
        ]
        let results = try samples.map { query, target in
            try #require(FuzzyMatcher.match(query, in: target), "\(query) in \(target)")
        }
        let vsc = try #require(FuzzyMatcher.match("vsc", in: "Visual Studio Code"))
        let fuzzy = try #require(FuzzyMatcher.match("fari", in: "Safari"))
        #expect(vsc.score > fuzzy.score)
        for lhs in results {
            for rhs in results where lhs.kind > rhs.kind {
                #expect(lhs.score > rhs.score, "\(lhs) vs \(rhs)")
            }
        }
    }

    // MARK: 한글

    @Test func koreanSyllablePrefix() throws {
        let result = try #require(FuzzyMatcher.match("카카", in: "카카오톡"))
        #expect(result.kind == .prefix)
        #expect(result.ranges == [0..<2])
    }

    @Test func chosungKeyPrefix() throws {
        let result = try #require(FuzzyMatcher.match("ㅋㅋㅇ", in: "ㅋㅋㅇㅌ"))
        #expect(result.kind == .prefix)
        #expect(result.ranges == [0..<3])
    }

    @Test func koreanWordStartAndFuzzy() throws {
        let wordStart = try #require(FuzzyMatcher.match("톡", in: "카카오 톡"))
        #expect(wordStart.kind == .wordStart)
        #expect(wordStart.ranges == [4..<5])
        let fuzzy = try #require(FuzzyMatcher.match("카톡", in: "카카오톡"))
        #expect(fuzzy.kind == .fuzzy)
        #expect(fuzzy.ranges == [0..<1, 3..<4])
    }

    @Test func decomposedHangulTargetKeepsCharacterOffsets() throws {
        let target = "메모 한글".decomposedStringWithCanonicalMapping
        let result = try #require(FuzzyMatcher.match("한글", in: target))
        #expect(result.kind == .wordStart)
        #expect(result.ranges == [3..<5])
    }

    @Test func scriptTransitionIsBoundary() throws {
        let result = try #require(FuzzyMatcher.match("talk", in: "카카오Talk"))
        #expect(result.kind == .wordStart)
        #expect(result.ranges == [3..<7])
    }

    // MARK: 여러 토큰

    @Test func multiTokenQueryMatchesEachToken() throws {
        let result = try #require(FuzzyMatcher.match("sys set", in: "System Settings"))
        #expect(result.kind == .wordStart)
        #expect(result.ranges == [0..<3, 7..<10])
    }

    @Test func multiTokenRequiresEveryToken() {
        #expect(FuzzyMatcher.match("sys xyz", in: "System Settings") == nil)
    }

    @Test func multiTokenPhraseCanBeExactOrPrefix() throws {
        let exact = try #require(FuzzyMatcher.match("visual  studio code ", in: "Visual Studio Code"))
        #expect(exact.kind == .exact)
        #expect(exact.ranges == [0..<18])
        let prefix = try #require(FuzzyMatcher.match("safari tech", in: "Safari Technology Preview"))
        #expect(prefix.kind == .prefix)
        #expect(prefix.ranges == [0..<11])
    }

    @Test func multiTokenScoreIsAverageCappedAtWeakestKind() throws {
        // 토큰 순서가 대상과 달라도 각 토큰이 매칭되면 된다
        let result = try #require(FuzzyMatcher.match("code visual", in: "Visual Studio Code"))
        let code = try #require(FuzzyMatcher.match("code", in: "Visual Studio Code"))
        let visual = try #require(FuzzyMatcher.match("visual", in: "Visual Studio Code"))
        #expect(code.kind == .wordStart)
        #expect(visual.kind == .prefix)
        #expect(result.kind == .wordStart)
        #expect(result.score == min((code.score + visual.score) / 2, 0.80))
        #expect(result.ranges == [0..<6, 14..<18])
    }

    // MARK: 매칭 없음과 경계 조건

    @Test func noMatchReturnsNil() {
        #expect(FuzzyMatcher.match("xyz", in: "Safari") == nil)
        #expect(FuzzyMatcher.match("ifas", in: "Safari") == nil)
    }

    @Test func queryLongerThanTargetReturnsNil() {
        #expect(FuzzyMatcher.match("safarix", in: "Safari") == nil)
        #expect(FuzzyMatcher.match("a b", in: "ab") == nil)
    }

    @Test func emptyInputsReturnNil() {
        #expect(FuzzyMatcher.match("", in: "Safari") == nil)
        #expect(FuzzyMatcher.match("   ", in: "Safari") == nil)
        #expect(FuzzyMatcher.match("saf", in: "") == nil)
        #expect(FuzzyMatcher.bestMatch("saf", keys: []) == nil)
    }

    @Test func rangesAreEmptyWhenNormalizationChangesLength() throws {
        let result = try #require(FuzzyMatcher.match("strasse", in: "Straße"))
        #expect(result.kind == .exact)
        #expect(result.ranges.isEmpty)
    }

    @Test func rangesUseCharacterOffsetsOfOriginal() throws {
        let result = try #require(FuzzyMatcher.match("cafe", in: "👍🏽 Café"))
        #expect(result.kind == .wordStart)
        #expect(result.ranges == [2..<6])
    }

    @Test func multiScalarCharactersMatchOnlyThemselves() throws {
        let result = try #require(FuzzyMatcher.match("👍🏽", in: "👍🏽 Like"))
        #expect(result.kind == .prefix)
        #expect(result.ranges == [0..<1])
        #expect(FuzzyMatcher.match("👍🏿", in: "👍🏽 Like") == nil)
    }

    @Test func longTargetsStayCorrect() throws {
        let target = String(repeating: "ab ", count: 300) + "Zebra Cross"
        let result = try #require(FuzzyMatcher.match("zc", in: target))
        #expect(result.kind == .wordStart)
        #expect(result.ranges == [900..<901, 906..<907])
    }

    // MARK: bestMatch

    @Test func bestMatchPicksHighestScoringKey() throws {
        let result = try #require(FuzzyMatcher.bestMatch("code", keys: ["Visual Studio Code", "Code", "Xcode"]))
        #expect(result.kind == .exact)
        #expect(result.keyIndex == 1)
        #expect(result.ranges == [0..<4])
    }

    @Test func bestMatchSkipsNonMatchingKeys() throws {
        let result = try #require(FuzzyMatcher.bestMatch("ㅋㅋㅇ", keys: ["카카오톡", "KakaoTalk", "ㅋㅋㅇㅌ"]))
        #expect(result.kind == .prefix)
        #expect(result.keyIndex == 2)
        #expect(FuzzyMatcher.bestMatch("zzz", keys: ["Safari", "Notes"]) == nil)
    }

    @Test func bestMatchTieGoesToLowestIndex() throws {
        let result = try #require(FuzzyMatcher.bestMatch("saf", keys: ["Safari", "safari", "SAFARI"]))
        #expect(result.keyIndex == 0)
    }
}
