import Foundation
import Testing
@testable import ToktokCore

@Suite("SnippetExpansion")
struct SnippetExpansionTests {
    private let triggers = [
        SnippetTrigger(snippetID: "addr", keyword: "addr"),
        SnippetTrigger(snippetID: "sig", keyword: "sig"),
        SnippetTrigger(snippetID: "sig2", keyword: "sig2"),
        SnippetTrigger(snippetID: "padded", keyword: "  pad  "),
        SnippetTrigger(snippetID: "blank", keyword: "   "),
    ]

    // MARK: - TypingBuffer

    @Test func bufferKeepsOnlyTheLastCapacityCharacters() {
        var buffer = TypingBuffer(capacity: 4)
        buffer.append("ab")
        buffer.append("cde")
        #expect(buffer.text == "bcde")
        buffer.append("")
        #expect(buffer.text == "bcde")
        buffer.deleteBackward()
        #expect(buffer.text == "bcd")
        buffer.clear()
        #expect(buffer.isEmpty)
        buffer.deleteBackward()
        #expect(buffer.isEmpty, "빈 버퍼의 백스페이스는 무시")
        #expect(TypingBuffer(capacity: 0).capacity == 1)
    }

    @Test func bufferHandlesHangulAndEmoji() {
        var buffer = TypingBuffer(capacity: 3)
        buffer.append("한글😀x")
        #expect(buffer.text == "한글😀x".suffix(3).description)
        buffer.deleteBackward()
        #expect(buffer.text == "글😀")
    }

    // MARK: - 매칭

    @Test func matchesPrefixedKeywordAtEndOfBuffer() throws {
        let match = try #require(SnippetTriggerMatcher.match(buffer: "hello ;addr", triggers: triggers, prefix: ";"))
        #expect(match.snippetID == "addr")
        #expect(match.typedText == ";addr")
        #expect(match.typedLength == 5)
    }

    @Test(arguments: ["hello addr", ";add", ";addrx", "", ";Addr", "addr;"])
    func doesNotMatchWithoutCompletePrefixedKeyword(buffer: String) {
        #expect(SnippetTriggerMatcher.match(buffer: buffer, triggers: triggers, prefix: ";") == nil)
    }

    @Test func longestKeywordWins() {
        #expect(SnippetTriggerMatcher.match(buffer: "x;sig2", triggers: triggers, prefix: ";")?.snippetID == "sig2")
        #expect(SnippetTriggerMatcher.match(buffer: "x;sig", triggers: triggers, prefix: ";")?.snippetID == "sig")
    }

    @Test func keywordsAreTrimmedAndBlankOnesIgnored() {
        #expect(SnippetTriggerMatcher.match(buffer: ";pad", triggers: triggers, prefix: ";")?.snippetID == "padded")
        #expect(SnippetTriggerMatcher.match(buffer: ";", triggers: triggers, prefix: ";") == nil)
        #expect(SnippetTriggerMatcher.match(buffer: ";   ", triggers: triggers, prefix: ";") == nil)
    }

    @Test func emptyPrefixRequiresWordBoundary() {
        #expect(SnippetTriggerMatcher.match(buffer: "addr", triggers: triggers, prefix: "")?.snippetID == "addr")
        #expect(SnippetTriggerMatcher.match(buffer: "my addr", triggers: triggers, prefix: "")?.snippetID == "addr")
        #expect(SnippetTriggerMatcher.match(buffer: "(addr", triggers: triggers, prefix: "")?.snippetID == "addr")
        #expect(SnippetTriggerMatcher.match(buffer: "myaddr", triggers: triggers, prefix: "") == nil)
        #expect(SnippetTriggerMatcher.match(buffer: "1addr", triggers: triggers, prefix: "") == nil)
        #expect(SnippetTriggerMatcher.match(buffer: "주소addr", triggers: triggers, prefix: "") == nil)
    }

    @Test func multiCharacterPrefixWorks() {
        #expect(SnippetTriggerMatcher.match(buffer: "x!!addr", triggers: triggers, prefix: "!!")?.typedText == "!!addr")
        #expect(SnippetTriggerMatcher.match(buffer: "x!addr", triggers: triggers, prefix: "!!") == nil)
    }

    @Test func prefixNormalizationDropsWhitespace() {
        #expect(SnippetTriggerMatcher.normalizedPrefix(" ; ") == ";")
        #expect(SnippetTriggerMatcher.normalizedPrefix("") == "")
        #expect(SnippetTriggerMatcher.normalizedPrefix("\t\n") == "")
        #expect(SnippetTriggerMatcher.normalizedPrefix("!!") == "!!")
    }

    @Test func requiredCapacityCoversLongestTrigger() {
        #expect(SnippetTriggerMatcher.requiredCapacity(triggers: triggers, prefix: ";") == 6)
        #expect(SnippetTriggerMatcher.requiredCapacity(triggers: [], prefix: ";") == 1)
    }

    // MARK: - 문장 중간 확장 모드 (clipboard-snippets-ui-16)

    /// 모드 × 접두 문자(있음/없음) × 자리(낱말 중간/낱말 시작/버퍼 시작) → 일치하는지
    private static let midStringCases: [(mode: SnippetMidStringMode, prefix: String, buffer: String, matches: Bool)] = [
        (.automatic, ";", "x;addr", true),
        (.automatic, ";", "x ;addr", true),
        (.automatic, ";", ";addr", true),
        (.automatic, "", "myaddr", false),
        (.automatic, "", "my addr", true),
        (.automatic, "", "addr", true),
        (.always, ";", "x;addr", true),
        (.always, ";", "x ;addr", true),
        (.always, ";", ";addr", true),
        (.always, "", "myaddr", true),
        (.always, "", "my addr", true),
        (.always, "", "addr", true),
        (.wordStart, ";", "x;addr", false),
        (.wordStart, ";", "x ;addr", true),
        (.wordStart, ";", ";addr", true),
        (.wordStart, "", "myaddr", false),
        (.wordStart, "", "my addr", true),
        (.wordStart, "", "addr", true),
    ]

    @Test func midStringModesDecideWordBoundary() {
        for testCase in Self.midStringCases {
            let match = SnippetTriggerMatcher.match(buffer: testCase.buffer, triggers: triggers, prefix: testCase.prefix, midStringMode: testCase.mode)
            #expect((match?.snippetID == "addr") == testCase.matches, "\(testCase.mode) 접두 \"\(testCase.prefix)\" 버퍼 \"\(testCase.buffer)\"")
        }
    }

    @Test func wordStartTreatsHangulAndDigitsAsWordCharacters() {
        #expect(SnippetTriggerMatcher.match(buffer: "주소;addr", triggers: triggers, prefix: ";", midStringMode: .wordStart) == nil)
        #expect(SnippetTriggerMatcher.match(buffer: "1;addr", triggers: triggers, prefix: ";", midStringMode: .wordStart) == nil)
        #expect(SnippetTriggerMatcher.match(buffer: "(;addr", triggers: triggers, prefix: ";", midStringMode: .wordStart)?.snippetID == "addr")
        #expect(SnippetTriggerMatcher.match(buffer: "\n;addr", triggers: triggers, prefix: ";", midStringMode: .wordStart)?.snippetID == "addr")
    }

    @Test func midStringDefaultIsAutomatic() {
        #expect(SnippetTriggerMatcher.match(buffer: "myaddr", triggers: triggers, prefix: "") == nil)
        #expect(SnippetExpansionEngine(triggers: triggers, prefix: ";").midStringMode == .automatic)
        #expect(SnippetMidStringMode.allCases == [.automatic, .always, .wordStart])
        #expect(SnippetMidStringMode(rawValue: "wordStart") == .wordStart)
    }

    @Test func requiresWordStartFollowsMode() {
        #expect(SnippetMidStringMode.automatic.requiresWordStart(leadingText: ""))
        #expect(!SnippetMidStringMode.automatic.requiresWordStart(leadingText: ";"))
        #expect(!SnippetMidStringMode.always.requiresWordStart(leadingText: ""))
        #expect(SnippetMidStringMode.wordStart.requiresWordStart(leadingText: ";"))
    }

    @Test func engineUsesMidStringMode() {
        var always = SnippetExpansionEngine(triggers: triggers, prefix: "", midStringMode: .always)
        #expect(type("myaddr", into: &always)?.snippetID == "addr")

        var wordStart = SnippetExpansionEngine(triggers: triggers, prefix: ";", midStringMode: .wordStart)
        #expect(type("x;addr", into: &wordStart) == nil)
        #expect(type(" ;addr", into: &wordStart)?.snippetID == "addr")
    }

    @Test func changingMidStringModeClearsBufferAndPending() {
        // Arrange: 버퍼에 글자가 있고 sig 를 보류 중
        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";")
        _ = type(";sig", into: &engine)
        #expect(engine.pendingMatch?.snippetID == "sig")

        // Act: 같은 값은 아무 일도 없다
        engine.midStringMode = .automatic
        #expect(engine.pendingMatch?.snippetID == "sig")
        #expect(engine.bufferedText == ";sig")

        // Act: 다른 값이면 비운다
        engine.midStringMode = .wordStart
        #expect(engine.pendingMatch == nil)
        #expect(engine.bufferedText.isEmpty)
        #expect(engine.flushPending() == nil)
    }

    // MARK: - 엔진

    private func type(_ text: String, into engine: inout SnippetExpansionEngine) -> SnippetTriggerMatch? {
        var result: SnippetTriggerMatch?
        for character in text {
            if let match = engine.feed(.characters(String(character))) { result = match }
        }
        return result
    }

    @Test func engineMatchesWhenKeywordCompletesAndClearsBuffer() {
        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";")
        #expect(type("hello ;add", into: &engine) == nil)
        #expect(engine.bufferedText == "hello ;add")
        let match = engine.feed(.characters("r"))
        #expect(match?.snippetID == "addr")
        #expect(engine.bufferedText.isEmpty, "일치한 뒤에는 버퍼를 비운다")
        #expect(engine.feed(.characters("r")) == nil, "같은 글자를 다시 쳐도 다시 터지지 않는다")
    }

    @Test func engineBackspaceRemovesLastCharacter() {
        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";")
        _ = type(";adx", into: &engine)
        #expect(engine.feed(.deleteBackward) == nil)
        #expect(engine.bufferedText == ";ad")
        #expect(type("dr", into: &engine)?.snippetID == "addr")
    }

    @Test func engineInterruptionClearsBuffer() {
        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";")
        _ = type(";ad", into: &engine)
        #expect(engine.feed(.interruption) == nil)
        #expect(engine.bufferedText.isEmpty)
        #expect(type("dr", into: &engine) == nil)
        engine.reset()
        #expect(engine.bufferedText.isEmpty)
    }

    @Test func engineCapacityGrowsWithTriggersAndDropsOldInput() {
        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";", capacity: 2)
        _ = type("0123456789", into: &engine)
        #expect(engine.bufferedText == "456789", "최소 용량(2)보다 긴 트리거(6)에 맞춘 버퍼")
        engine.triggers = [SnippetTrigger(snippetID: "long", keyword: "verylongkeyword")]
        #expect(engine.bufferedText.isEmpty, "트리거가 바뀌면 버퍼를 새로 만든다")
        #expect(type("x;verylongkeyword", into: &engine)?.snippetID == "long")
    }

    @Test func engineWithoutTriggersNeverMatches() {
        var engine = SnippetExpansionEngine(triggers: [], prefix: ";")
        #expect(type(";addr;sig", into: &engine) == nil)
    }

    // MARK: - 보류 (다른 트리거의 앞부분인 트리거)

    /// 글자마다 넣으며 돌아온 일치를 모두 모은다
    private func collect(_ text: String, into engine: inout SnippetExpansionEngine) -> [SnippetTriggerMatch] {
        text.compactMap { engine.feed(.characters(String($0))) }
    }

    @Test func engineLongerKeywordSharingPrefixStillExpands() {
        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";")
        let matches = collect(";sig2", into: &engine)
        #expect(matches.map(\.snippetID) == ["sig2"], "짧은 sig 가 먼저 터지지 않는다")
        #expect(matches.first?.typedLength == 5)
        #expect(matches.first?.trailingText == "")
        #expect(engine.pendingMatch == nil)
        #expect(engine.bufferedText.isEmpty)
    }

    @Test func engineShorterKeywordExpandsWhenNextCharacterBreaksLonger() throws {
        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";")
        #expect(type(";sig", into: &engine) == nil, "sig2 가 있으므로 바로 확정하지 않는다")
        #expect(engine.pendingMatch?.snippetID == "sig")
        let fed = engine.feed(.characters(" "))
        let match = try #require(fed)
        #expect(match.snippetID == "sig")
        #expect(match.typedText == ";sig")
        #expect(match.trailingText == " ")
        #expect(match.typedLength == 5, "보류 뒤 친 글자까지 지운다")
        #expect(engine.pendingMatch == nil)
        #expect(engine.bufferedText.isEmpty)
    }

    @Test func enginePendingIsDroppedByInterruptionAndBackspace() {
        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";")
        _ = type(";sig", into: &engine)
        #expect(engine.feed(.interruption) == nil)
        #expect(engine.pendingMatch == nil)
        #expect(engine.bufferedText.isEmpty)
        #expect(engine.flushPending() == nil)

        _ = type(";sig", into: &engine)
        #expect(engine.feed(.deleteBackward) == nil)
        #expect(engine.pendingMatch == nil, "⌫ 는 보류를 버린다")
        #expect(engine.bufferedText == ";si")
        #expect(engine.feed(.characters("g")) == nil, "다시 치면 다시 보류한다")
        #expect(engine.pendingMatch?.snippetID == "sig")

        engine.reset()
        #expect(engine.pendingMatch == nil)
    }

    @Test func engineFlushPendingConfirmsHeldMatch() throws {
        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";")
        _ = type(";sig", into: &engine)
        let flush = engine.flushPending()
        let flushed = try #require(flush)
        #expect(flushed == SnippetTriggerMatch(snippetID: "sig", typedText: ";sig"))
        #expect(engine.pendingMatch == nil)
        #expect(engine.bufferedText.isEmpty)
        #expect(engine.flushPending() == nil)
        #expect(engine.feed(.characters("2")) == nil, "확정한 뒤의 글자는 이어 붙지 않는다")
    }

    @Test func enginePendingFollowsLongerKeywordAcrossSeveralCharacters() throws {
        let triggers = [
            SnippetTrigger(snippetID: "date", keyword: "date"),
            SnippetTrigger(snippetID: "datetime", keyword: "datetime"),
            SnippetTrigger(snippetID: "sig", keyword: "sig"),
            SnippetTrigger(snippetID: "sig2", keyword: "sig2"),
            SnippetTrigger(snippetID: "sig23", keyword: "sig23"),
        ]
        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";")
        #expect(collect(";datetime", into: &engine).map(\.snippetID) == ["datetime"])

        // 더 긴 쪽의 앞부분("t")까지 친 뒤 벗어나면 짧은 쪽을 확정하고, 그 사이 글자를 모두 trailing 으로 돌려준다
        let brokenMatches = collect(";datetx", into: &engine)
        let broken = try #require(brokenMatches.first)
        #expect(broken.snippetID == "date")
        #expect(broken.trailingText == "tx")
        #expect(broken.typedLength == 7)

        // 보류 중에 완성된 더 긴 트리거가 다시 더 긴 트리거의 앞부분이면 또 보류한다
        #expect(collect(";sig2", into: &engine).isEmpty)
        #expect(engine.pendingMatch?.snippetID == "sig2")
        #expect(engine.feed(.characters("3"))?.snippetID == "sig23")
    }

    @Test func enginePendingWorksWithoutPrefixAndInAnyTriggerOrder() {
        let reversed = [SnippetTrigger(snippetID: "sig2", keyword: "sig2"), SnippetTrigger(snippetID: "sig", keyword: "sig")]
        var engine = SnippetExpansionEngine(triggers: reversed, prefix: "")
        #expect(collect("sig2", into: &engine).map(\.snippetID) == ["sig2"])
        #expect(collect("my sig.", into: &engine).map(\.trailingText) == ["."])
        #expect(collect("mysig ", into: &engine).isEmpty, "경계 조건은 그대로다")
    }

    @Test func triggerWithoutLongerSiblingStillExpandsImmediately() {
        var engine = SnippetExpansionEngine(triggers: triggers, prefix: ";")
        #expect(type(";add", into: &engine) == nil)
        #expect(engine.feed(.characters("r"))?.trailingText == "")
        #expect(engine.pendingMatch == nil)
        #expect(SnippetTriggerMatcher.hasLongerTrigger(startingWith: ";sig", triggers: triggers, prefix: ";"))
        #expect(!SnippetTriggerMatcher.hasLongerTrigger(startingWith: ";sig2", triggers: triggers, prefix: ";"))
        #expect(!SnippetTriggerMatcher.hasLongerTrigger(startingWith: ";addr", triggers: triggers, prefix: ";"))
        #expect(!SnippetTriggerMatcher.hasLongerTrigger(startingWith: "", triggers: triggers, prefix: ";"))
    }

    // MARK: - 트리거 affix (clipboard-snippets-ui-13)

    /// 전역 접두 ";" 스니펫, 모음 접두 "!" 스니펫(o, owl), 접미만 있는 모음 스니펫(sig + ";;")
    private let affixTriggers = [
        SnippetTrigger(snippetID: "addr", keyword: "addr"),
        SnippetTrigger(snippetID: "o", keyword: "o", prefix: "!"),
        SnippetTrigger(snippetID: "owl", keyword: " owl ", prefix: "!"),
        SnippetTrigger(snippetID: "sig", keyword: "sig", prefix: "", suffix: ";;"),
    ]

    @Test func comparisonTextCombinesAffixesWithTrimmedKeyword() {
        #expect(affixTriggers[0].comparisonText(globalPrefix: ";") == ";addr")
        #expect(affixTriggers[2].comparisonText(globalPrefix: ";") == "!owl")
        #expect(affixTriggers[3].comparisonText(globalPrefix: ";") == "sig;;")
        #expect(SnippetTrigger(snippetID: "x", keyword: "  ", prefix: "!").comparisonText(globalPrefix: ";") == nil)
        #expect(affixTriggers[0].leadingText(globalPrefix: ";") == ";")
        #expect(affixTriggers[3].leadingText(globalPrefix: ";") == "", "빈 접두 글자는 nil 과 다르다")
        #expect(SnippetTrigger(snippetID: "a", keyword: "a") == SnippetTrigger(snippetID: "a", keyword: "a", prefix: nil, suffix: ""))
    }

    @Test func matcherUsesEachTriggersOwnAffix() {
        #expect(SnippetTriggerMatcher.match(buffer: "x ;addr", triggers: affixTriggers, prefix: ";")?.snippetID == "addr")
        #expect(SnippetTriggerMatcher.match(buffer: "x !addr", triggers: affixTriggers, prefix: ";") == nil, "전역 스니펫은 모음 접두로 안 터진다")
        #expect(SnippetTriggerMatcher.match(buffer: "x ;owl", triggers: affixTriggers, prefix: ";") == nil, "모음 스니펫은 전역 접두로 안 터진다")
        #expect(SnippetTriggerMatcher.match(buffer: "x !owl", triggers: affixTriggers, prefix: ";")?.typedText == "!owl")
        #expect(SnippetTriggerMatcher.match(buffer: "my sig;;", triggers: affixTriggers, prefix: ";")?.typedText == "sig;;")
        #expect(SnippetTriggerMatcher.match(buffer: "my sig", triggers: affixTriggers, prefix: ";") == nil, "접미까지 쳐야 한다")
    }

    @Test func emptyTriggerPrefixRequiresWordStartInAutomaticMode() {
        #expect(SnippetTriggerMatcher.match(buffer: "mysig;;", triggers: affixTriggers, prefix: ";") == nil)
        #expect(SnippetTriggerMatcher.match(buffer: "mysig;;", triggers: affixTriggers, prefix: ";", midStringMode: .always)?.snippetID == "sig")
        #expect(SnippetTriggerMatcher.match(buffer: "x!owl", triggers: affixTriggers, prefix: ";")?.snippetID == "owl", "모음 접두가 있으면 경계 조건 없음")
        #expect(SnippetTriggerMatcher.match(buffer: "x!owl", triggers: affixTriggers, prefix: ";", midStringMode: .wordStart) == nil)
    }

    @Test func holdAndCapacityUseAffixedComparisonText() {
        #expect(SnippetTriggerMatcher.hasLongerTrigger(startingWith: "!o", triggers: affixTriggers, prefix: ";"))
        #expect(!SnippetTriggerMatcher.hasLongerTrigger(startingWith: ";o", triggers: affixTriggers, prefix: ";"))
        #expect(SnippetTriggerMatcher.hasLongerTrigger(startingWith: "sig;", triggers: affixTriggers, prefix: ";"))
        #expect(SnippetTriggerMatcher.requiredCapacity(triggers: affixTriggers, prefix: ";") == 6, "가장 긴 \";addr\"·\"sig;;\" 5 + 1")
        let long = [SnippetTrigger(snippetID: "l", keyword: "k", prefix: "<<<", suffix: ">>>")]
        #expect(SnippetTriggerMatcher.requiredCapacity(triggers: long, prefix: ";") == 8)
    }

    @Test func engineHoldsCollectionPrefixedShortTrigger() throws {
        var engine = SnippetExpansionEngine(triggers: affixTriggers, prefix: ";")
        #expect(collect("!owl", into: &engine).map(\.snippetID) == ["owl"], "!o 가 먼저 터지지 않는다")

        let brokenMatches = collect("!ox", into: &engine)
        let broken = try #require(brokenMatches.first)
        #expect(broken.snippetID == "o")
        #expect(broken.typedText == "!o")
        #expect(broken.trailingText == "x")

        _ = collect("!o", into: &engine)
        #expect(engine.flushPending()?.snippetID == "o")
    }

    @Test func engineExpandsSuffixTriggerWhenSuffixCompletes() {
        var engine = SnippetExpansionEngine(triggers: affixTriggers, prefix: ";")
        #expect(collect("hi sig;", into: &engine).isEmpty)
        #expect(engine.feed(.characters(";"))?.typedText == "sig;;")
    }

    @Test func autoExpandableTriggerChecksOwnAffixesOnly() {
        #expect(SnippetTriggerMatcher.isAutoExpandable(trigger: SnippetTrigger(snippetID: "a", keyword: "owl", prefix: "!", suffix: ";")))
        #expect(SnippetTriggerMatcher.isAutoExpandable(trigger: SnippetTrigger(snippetID: "a", keyword: "owl", prefix: "")))
        #expect(!SnippetTriggerMatcher.isAutoExpandable(trigger: SnippetTrigger(snippetID: "a", keyword: "owl", prefix: "ㅋ")))
        #expect(!SnippetTriggerMatcher.isAutoExpandable(trigger: SnippetTrigger(snippetID: "a", keyword: "owl", suffix: " ;")))
        #expect(!SnippetTriggerMatcher.isAutoExpandable(trigger: SnippetTrigger(snippetID: "a", keyword: "주소", prefix: "!")))
        #expect(!SnippetTriggerMatcher.isAutoExpandable(trigger: SnippetTrigger(snippetID: "a", keyword: " ", prefix: "!")))
        #expect(SnippetTriggerMatcher.isAutoExpandable(trigger: SnippetTrigger(snippetID: "a", keyword: "owl")), "전역 접두 문자는 보지 않는다")
    }

    // MARK: - 자동 확장 키워드 (입력기)

    @Test func autoExpandableKeywordsAreNonBlankASCII() {
        #expect(!SnippetTriggerMatcher.isAutoExpandable(keyword: "주소"))
        #expect(!SnippetTriggerMatcher.isAutoExpandable(keyword: "ㅈㅜ"))
        #expect(!SnippetTriggerMatcher.isAutoExpandable(keyword: "addr주소"))
        #expect(!SnippetTriggerMatcher.isAutoExpandable(keyword: "café"))
        #expect(!SnippetTriggerMatcher.isAutoExpandable(keyword: "  "))
        #expect(!SnippetTriggerMatcher.isAutoExpandable(keyword: ""))
        #expect(!SnippetTriggerMatcher.isAutoExpandable(keyword: "my sig"), "가운데 공백도 쓰지 않는다")
        #expect(SnippetTriggerMatcher.isAutoExpandable(keyword: "addr"))
        #expect(SnippetTriggerMatcher.isAutoExpandable(keyword: " sig "), "앞뒤 공백은 뺀다")
        #expect(SnippetTriggerMatcher.isAutoExpandable(keyword: "e-mail2"))
    }
}
