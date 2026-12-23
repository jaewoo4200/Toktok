import Foundation
import Testing
@testable import ToktokCore

/// SPEC F-55 사용자 정의 명령: {query} 치환·이스케이프, 키워드, 출력 정리
@Suite("CustomCommand")
struct CustomCommandTests {
    // MARK: - 사용자 정의 명령

    @Test func customCommandShellSubstitutionEscapes() {
        let command = CustomCommand(keyword: "say", script: #"echo "{query}" | tr a-z A-Z"#)
        #expect(command.scriptBody(query: #"a "b" $HOME `id` \"#) == #"echo "a \"b\" \$HOME \`id\` \\" | tr a-z A-Z"#)
    }

    @Test func customCommandAppleScriptSubstitution() {
        let command = CustomCommand(keyword: "dlg", language: .appleScript, script: #"display dialog "{query}""#)
        #expect(command.scriptBody(query: #"say "hi" $x"#) == #"display dialog "say \"hi\" $x""#)
    }

    @Test func customCommandKeywordsAndTitles() {
        #expect(CustomCommand.normalizedKeyword("  Up ") == "up")
        #expect(CustomCommand.normalizedKeyword("a b") == nil)
        #expect(CustomCommand.normalizedKeyword("") == nil)
        #expect(CustomCommand(keyword: "up").displayTitle == "up")
        #expect(CustomCommand(keyword: "up", title: " 업로드 ").displayTitle == "업로드")
        let commands = [CustomCommand(keyword: "a"), CustomCommand(keyword: "A"), CustomCommand(keyword: "b"), CustomCommand(keyword: "b", isEnabled: false)]
        #expect(CustomCommand.duplicateKeywords(in: commands) == ["a"])
    }

    @Test func keywordIssuesAndDefaults() {
        #expect(CustomCommand.keywordIssue("up") == nil)
        #expect(CustomCommand.keywordIssue("find") != nil) // 파일 검색 예약어
        #expect(CustomCommand.keywordIssue("in") != nil)
        #expect(CustomCommand.keywordIssue("'x") != nil)
        #expect(CustomCommand.keywordIssue(">>") != nil)
        #expect(CustomCommand.keywordIssue("a b") != nil)
        #expect(CustomCommand.usableKeyword(" Open ") == nil)
        #expect(CustomCommand.usableKeyword(" Up ") == "up")
        // cmd1, cmd3 만 남았으면 개수(2)+1 = cmd3 은 쓰이므로 cmd4
        #expect(CustomCommand.defaultKeyword(existing: [CustomCommand(keyword: "cmd1"), CustomCommand(keyword: "cmd3")]) == "cmd4")
        #expect(CustomCommand.defaultKeyword(existing: []) == "cmd1")
    }

    @Test func clipboardTextIsNotTruncated() {
        let long = String(repeating: "x", count: 5000)
        #expect(CustomCommand.clipboardText(long + "\n") == long)
    }

    @Test func customCommandOutputTrimsAndLimits() {
        #expect(CustomCommand.outputText("hello\n\n") == "hello")
        #expect(CustomCommand.outputText(String(repeating: "x", count: 10), limit: 4) == "xxxx…")
    }

    @Test func customCommandCodableRoundTrip() throws {
        let command = CustomCommand(keyword: "k", title: "t", language: .bash, script: "echo", output: .clipboard, isEnabled: false)
        let decoded = try JSONDecoder().decode(CustomCommand.self, from: JSONEncoder().encode(command))
        #expect(decoded == command)
    }
}
