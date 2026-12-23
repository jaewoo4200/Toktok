import Foundation
import Testing
@testable import ToktokCore

@Suite("QueryParser")
struct QueryParserTests {
    private let keywords: Set<String> = ["caf", "g", "n"]

    @Test func leadingSpaceSearchesAllFiles() {
        let parsed = QueryParser.parse(" 보고서")
        #expect(parsed.mode == .files)
        #expect(parsed.text == "보고서")
        #expect(parsed.raw == " 보고서")
    }

    @Test func leadingSpaceWinsOverKeyword() {
        let parsed = QueryParser.parse(" caf 1h", keywords: keywords)
        #expect(parsed.mode == .files)
        #expect(parsed.text == "caf 1h")
    }

    @Test func emptyInputIsEmptyDefault() {
        let parsed = QueryParser.parse("", keywords: keywords)
        #expect(parsed.mode == .default)
        #expect(parsed.text == "")
        #expect(parsed.isEmpty)
        #expect(parsed.raw == "")
    }

    /// 빈 검색창에서 공백만 치면 내용 없이 파일 검색 모드에 들어간다 (Alfred 의 "Open File…" 안내 상태)
    @Test(arguments: [" ", "  ", "\t", "open ", "find  ", "OPEN "])
    func whitespaceOrOpenAloneEntersFileModeWithEmptyText(raw: String) {
        let parsed = QueryParser.parse(raw, keywords: keywords)
        #expect(parsed.mode == .files)
        #expect(parsed.text == "")
        #expect(parsed.isEmpty)
        #expect(parsed.raw == raw)
    }

    @Test(arguments: [
        ("open 보고서", "보고서"),
        ("find  x", "x"),
        ("find 회의 자료 ", "회의 자료"),
        ("Open 보고서", "보고서"),
    ])
    func openAndFindSearchAllFiles(raw: String, expected: String) {
        let parsed = QueryParser.parse(raw)
        #expect(parsed.mode == .files)
        #expect(parsed.text == expected)
        #expect(parsed.raw == raw)
    }

    @Test(arguments: ["open", "find", "opener"])
    func openWithoutTrailingSpaceIsDefault(raw: String) {
        let parsed = QueryParser.parse(raw)
        #expect(parsed.mode == .default)
        #expect(parsed.text == raw.trimmingCharacters(in: .whitespaces))
    }

    @Test(arguments: [
        ("caf 1h", "caf", "1h"),
        ("caf", "caf", ""),
        ("caf ", "caf", ""),
        ("CAF 1h", "caf", "1h"),
        ("caf   30m ", "caf", "30m"),
        ("g 검색", "g", "검색"),
        ("n 날씨 서울", "n", "날씨 서울"),
    ])
    func registeredKeyword(raw: String, keyword: String, text: String) {
        let parsed = QueryParser.parse(raw, keywords: keywords)
        #expect(parsed.mode == .keyword(keyword))
        #expect(parsed.text == text)
        #expect(parsed.raw == raw)
    }

    @Test func keywordSetIsMatchedCaseInsensitively() {
        let parsed = QueryParser.parse("bat", keywords: ["BAT"])
        #expect(parsed.mode == .keyword("bat"))
        #expect(parsed.text == "")
    }

    @Test(arguments: ["cafe", "safari", "gmail", "카카오톡"])
    func unregisteredTokenIsDefault(raw: String) {
        let parsed = QueryParser.parse(raw, keywords: keywords)
        #expect(parsed.mode == .default)
        #expect(parsed.text == raw)
        #expect(parsed.raw == raw)
    }

    @Test func keywordIsIgnoredWhenNotRegistered() {
        let parsed = QueryParser.parse("caf 1h")
        #expect(parsed.mode == .default)
        #expect(parsed.text == "caf 1h")
    }

    @Test func defaultTrimsTrailingSpace() {
        let parsed = QueryParser.parse("safari  ", keywords: keywords)
        #expect(parsed.mode == .default)
        #expect(parsed.text == "safari")
        #expect(parsed.raw == "safari  ")
    }

    // MARK: - 기호 키워드 (규칙 3b)

    private let symbolKeywords: Set<String> = ["caf", ">", "=", ">>"]

    @Test(arguments: [
        (">ls -la", ">", "ls -la"),
        ("> ls", ">", "ls"),
        (">", ">", ""),
        ("=1+2", "=", "1+2"),
        ("= 1+2 ", "=", "1+2"),
        (">>tail", ">>", "tail"),
    ])
    func symbolKeywordNeedsNoSpace(raw: String, keyword: String, text: String) {
        let parsed = QueryParser.parse(raw, keywords: symbolKeywords)
        #expect(parsed.mode == .keyword(keyword))
        #expect(parsed.text == text)
        #expect(parsed.raw == raw)
    }

    @Test func letterKeywordStillNeedsSpace() {
        #expect(QueryParser.parse("caf1h", keywords: symbolKeywords).mode == .default)
        #expect(QueryParser.parse("1+2", keywords: symbolKeywords).mode == .default)
        #expect(QueryParser.parse("a>b", keywords: symbolKeywords).mode == .default)
    }

    @Test func leadingSpaceWinsOverSymbolKeyword() {
        let parsed = QueryParser.parse(" >ls", keywords: symbolKeywords)
        #expect(parsed.mode == .files)
        #expect(parsed.text == ">ls")
    }

    @Test(arguments: [(">", true), ("=", true), (">>", true), ("caf", false), ("v2", false), ("", false), ("a b", false), ("한", false)])
    func symbolKeywordClassification(keyword: String, expected: Bool) {
        #expect(QueryParser.isSymbolKeyword(keyword) == expected)
    }

    /// 예약어 뒤에 공백을 치면 같은 이름의 등록 키워드가 있어도 파일 검색이다
    /// (설정의 클립보드 뷰어 키워드 칸과 워크플로 키워드 접두 안내 줄이 이 집합으로 그런 키워드를 거른다)
    @Test func reservedKeywordsWinOverRegisteredKeywordWhenFollowedBySpace() {
        #expect(QueryParser.reservedKeywords == ["open", "find", "in", "tags"])
        for reserved in QueryParser.reservedKeywords {
            #expect(QueryParser.parse("\(reserved) ", keywords: [reserved]).mode == .files)
            #expect(QueryParser.parse("\(reserved) x", keywords: [reserved]).mode == .files)
        }
    }
}

@Suite("QueryParser 파일 매칭 방식")
struct QueryParserFileMatchTests {
    private let keywords: Set<String> = ["caf", "g", "n", "in"]

    @Test(arguments: [
        ("'최종", "최종"),
        ("'보고서 최종 ", "보고서 최종"),
        ("' 최종", "최종"),
        ("'report", "report"),
    ])
    func leadingQuoteSearchesNameSubstringInAllFiles(raw: String, expected: String) {
        let parsed = QueryParser.parse(raw, keywords: keywords)
        #expect(parsed.mode == .files)
        #expect(parsed.fileMatch == .substring)
        #expect(parsed.text == expected)
        #expect(parsed.raw == raw)
    }

    /// 따옴표만 친 상태도 공백처럼 모드에 먼저 들어간다
    @Test func quoteAloneEntersSubstringModeWithEmptyText() {
        let parsed = QueryParser.parse("'")
        #expect(parsed.mode == .files)
        #expect(parsed.fileMatch == .substring)
        #expect(parsed.isEmpty)
    }

    @Test(arguments: [
        ("in 드론", "드론"),
        ("IN 드론 비행", "드론 비행"),
        ("in  quadcopter ", "quadcopter"),
        ("in ", ""),
    ])
    func inKeywordSearchesContents(raw: String, expected: String) {
        // "in" 을 키워드로 등록해도 내용 검색이 먼저다 (open/find 와 같은 예약어)
        let parsed = QueryParser.parse(raw, keywords: keywords)
        #expect(parsed.mode == .files)
        #expect(parsed.fileMatch == .contents)
        #expect(parsed.text == expected)
    }

    @Test(arguments: ["in", "inbox", "index 2", "Info"])
    func inWithoutTrailingSpaceIsNotContentSearch(raw: String) {
        let parsed = QueryParser.parse(raw)
        #expect(parsed.mode == .default)
        #expect(parsed.fileMatch == .wordPrefix)
    }

    @Test(arguments: [
        ("tags 회의", "회의"),
        ("TAGS 빨강 업무 ", "빨강 업무"),
        ("tags ", ""),
    ])
    func tagsKeywordSearchesFinderTags(raw: String, expected: String) {
        // "tags" 도 open/find/in 처럼 예약어라 같은 이름의 등록 키워드보다 먼저다
        let parsed = QueryParser.parse(raw, keywords: keywords.union(["tags"]))
        #expect(parsed.mode == .files)
        #expect(parsed.fileMatch == .tags)
        #expect(parsed.text == expected)
        #expect(parsed.fileIntent == .open)
    }

    @Test(arguments: ["tags", "tagset x"])
    func tagsWithoutTrailingSpaceIsDefault(raw: String) {
        let parsed = QueryParser.parse(raw)
        #expect(parsed.mode == .default)
        #expect(parsed.fileMatch == .wordPrefix)
    }

    /// `find` 는 찾은 파일을 Finder 에서 보여준다 (↩ 기본 동작). 나머지 파일 모드는 연다.
    @Test(arguments: [
        ("find 보고서", FileIntent.reveal),
        ("FIND  보고서", FileIntent.reveal),
        ("find ", FileIntent.reveal),
        ("open 보고서", FileIntent.open),
        (" 보고서", FileIntent.open),
        ("'보고서", FileIntent.open),
        ("in 보고서", FileIntent.open),
        ("보고서", FileIntent.open),
        ("find", FileIntent.open),
    ])
    func findRevealsWhileOtherModesOpen(raw: String, intent: FileIntent) {
        #expect(QueryParser.parse(raw, keywords: keywords).fileIntent == intent)
    }

    @Test func fileIntentDefaultsToOpenInInitializer() {
        #expect(ParsedQuery(raw: "a", mode: .files, text: "a").fileIntent == .open)
    }

    /// 와일드카드 `*` 는 검색어에 그대로 남는다 (술어·이름 거르기가 해석한다)
    @Test func wildcardStaysInText() {
        let parsed = QueryParser.parse("open re*rt")
        #expect(parsed.mode == .files)
        #expect(parsed.text == "re*rt")
    }

    @Test(arguments: [" 보고서", "open 보고서", "find 보고서", "보고서", "caf 1h", "a'b", ""])
    func otherInputsKeepWordPrefixMatching(raw: String) {
        #expect(QueryParser.parse(raw, keywords: keywords).fileMatch == .wordPrefix)
    }

    /// 앞 공백이 따옴표보다 먼저다: " 'x" 는 단어 접두 파일 검색이고 따옴표는 검색어에 남는다
    @Test func leadingSpaceWinsOverQuote() {
        let parsed = QueryParser.parse(" 'x")
        #expect(parsed.mode == .files)
        #expect(parsed.fileMatch == .wordPrefix)
        #expect(parsed.text == "'x")
    }

    @Test func fileMatchDefaultsToWordPrefixInInitializer() {
        #expect(ParsedQuery(raw: "a", mode: .files, text: "a").fileMatch == .wordPrefix)
    }
}
