import Foundation
import Testing
@testable import ToktokCore

@Suite("SearchPolicy")
struct SearchPolicyTests {
    private func query(_ raw: String, keywords: Set<String> = ["caf", "=", ">"]) -> ParsedQuery {
        QueryParser.parse(raw, keywords: keywords)
    }

    @Test(arguments: ["1+2", "2^10", "sqrt(2)*3", "200+10%", "(1+2)*3", "3!", "10/4"])
    func calculatorExpressionsSkipFileSearch(raw: String) {
        let parsed = query(raw)
        #expect(parsed.mode == .default)
        #expect(SearchPolicy.skipsFileSearch(for: parsed))
    }

    @Test(arguments: ["보고서", "safari", "42", "2024-10-21", "010-1234-5678", "1.2.3", "report v2", "a+b"])
    func ordinaryTextKeepsFileSearch(raw: String) {
        let parsed = query(raw)
        #expect(parsed.mode == .default)
        #expect(!SearchPolicy.skipsFileSearch(for: parsed))
    }

    @Test(arguments: ["caf 1h", "caf", "=1+2", ">ls -la"])
    func keywordQueriesSkipFileSearch(raw: String) {
        let parsed = query(raw)
        #expect(parsed.keyword != nil)
        #expect(SearchPolicy.skipsFileSearch(for: parsed))
    }

    /// 파일 모드는 수식처럼 보여도 파일을 찾는다 (사용자가 명시한 모드)
    @Test(arguments: [" 1+2", "open 2^10", "'1+2", "in 1+2"])
    func fileModeNeverSkips(raw: String) {
        let parsed = query(raw)
        #expect(parsed.mode == .files)
        #expect(!SearchPolicy.skipsFileSearch(for: parsed))
    }

    @Test func emptyDefaultQueryKeepsFileSearch() {
        #expect(!SearchPolicy.skipsFileSearch(for: ParsedQuery(raw: "", mode: .default, text: "")))
    }

    /// `/`·`~` 로 시작하는 기본 모드 입력은 폴더 탐색이다: 파일 검색(Spotlight)을 돌리지 않는다
    @Test(arguments: ["/", "/Users/me/Doc", "~", "~/", "~/Documents/보고"])
    func pathQueriesBrowseInsteadOfFileSearch(raw: String) {
        let parsed = query(raw)
        #expect(parsed.mode == .default)
        #expect(SearchPolicy.isPathBrowseQuery(parsed))
        #expect(SearchPolicy.skipsFileSearch(for: parsed))
    }

    @Test(arguments: [" /Users", "open ~/x", "abc/def", "~me", "10/4", ""])
    func otherQueriesAreNotPathBrowse(raw: String) {
        #expect(!SearchPolicy.isPathBrowseQuery(query(raw)))
    }

    /// 등록 키워드가 먼저다 (기호 키워드 "/" 를 누가 등록했다면 탐색이 아니다)
    @Test func registeredSymbolKeywordWinsOverPathBrowse() {
        let parsed = query("/x", keywords: ["/"])
        #expect(parsed.keyword == "/")
        #expect(!SearchPolicy.isPathBrowseQuery(parsed))
    }
}
