import Foundation
import Testing
@testable import ToktokCore

@Suite("TerminalScript")
struct TerminalScriptTests {
    @Test(arguments: [
        ("ls -la", #""ls -la""#),
        (#"echo "hi""#, #""echo \"hi\"""#),
        (#"printf 'a\tb\n'"#, #""printf 'a\\tb\\n'""#),
        ("한글 경로/폴더", #""한글 경로/폴더""#),
        ("a\nb", #""a\nb""#),
        ("", #""""#),
    ])
    func quotesAppleScriptStringLiteral(input: String, expected: String) {
        #expect(TerminalScript.quoted(input) == expected)
    }

    @Test func terminalScriptRunsCommandInTerminal() {
        let source = TerminalScript.source(for: #"cd ~/"My Folder" && ls"#, app: .terminal)
        #expect(source.contains(#"tell application id "com.apple.Terminal""#))
        #expect(source.contains(#"do script "cd ~/\"My Folder\" && ls""#))
        #expect(source.contains("activate"))
    }

    @Test func iTermScriptWritesText() {
        let source = TerminalScript.source(for: "top", app: .iTerm)
        #expect(source.contains(#"tell application id "com.googlecode.iterm2""#))
        #expect(source.contains(#"write text "top""#))
        #expect(source.contains("create window with default profile"))
    }

    @Test func bundleIdentifiers() {
        #expect(TerminalApp.terminal.bundleIdentifier == "com.apple.Terminal")
        #expect(TerminalApp.iTerm.bundleIdentifier == "com.googlecode.iterm2")
        #expect(TerminalApp.custom.bundleIdentifier == nil)
    }

    @Test func customScriptCallsTheHandlerWithTheCommand() {
        let script = """
        on alfred_script(q)
            tell application "Warp" to activate
        end alfred_script
        """
        let source = TerminalScript.source(for: #"echo "hi""#, app: .custom, customScript: script)
        #expect(source.hasPrefix("on alfred_script(q)"))
        #expect(source.hasSuffix("alfred_script(\"echo \\\"hi\\\"\")\n"))
        #expect(source.contains("end alfred_script\nalfred_script("))
    }

    @Test func detectsCustomHandlerDefinition() {
        #expect(TerminalScript.definesCustomHandler("on alfred_script(q)\nend alfred_script"))
        #expect(TerminalScript.definesCustomHandler("  ON Alfred_Script (q)\nend"))
        #expect(!TerminalScript.definesCustomHandler("tell application \"Warp\" to activate"))
        #expect(!TerminalScript.definesCustomHandler("-- on alfred_script(q)"))
    }

    @Test func escapesQuotesEvenWhenACombiningMarkFollows() {
        // `"` + 결합 문자는 한 Character 지만 따옴표는 꼭 이스케이프돼야 문자열이 일찍 끝나지 않는다
        let tricky = "a\"\u{0301}; do shell script \"x\""
        let literal = TerminalScript.quoted(tricky)
        #expect(literal == "\"a\\\"\u{0301}; do shell script \\\"x\\\"\"")
        #expect(TerminalScript.quoted("a\r\nb") == #""a\nb""#)
        #expect(TerminalScript.quoted("back\\\u{20DD}") == "\"back\\\\\u{20DD}\"")
    }

}
