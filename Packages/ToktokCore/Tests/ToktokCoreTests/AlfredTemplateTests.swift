import Foundation
import Testing
@testable import ToktokCore

@Suite("AlfredEscaping")
struct AlfredEscapingTests {
    /// 모든 이스케이프 대상 글자를 한 번씩 담은 입력
    private let sample = #"a b`c"d(e)f[g]h{i}j;k$l\m"#

    @Test func bitValues() {
        #expect(AlfredEscaping.spaces.rawValue == 1)
        #expect(AlfredEscaping.backquotes.rawValue == 2)
        #expect(AlfredEscaping.doubleQuotes.rawValue == 4)
        #expect(AlfredEscaping.brackets.rawValue == 8)
        #expect(AlfredEscaping.semicolons.rawValue == 16)
        #expect(AlfredEscaping.dollars.rawValue == 32)
        #expect(AlfredEscaping.backslashes.rawValue == 64)
        #expect(AlfredEscaping.all.rawValue == 127)
        #expect(AlfredEscaping.alfredDefault.rawValue == 102)
        #expect(AlfredEscaping(rawValue: 127) == .all)
        #expect(AlfredEscaping(rawValue: 102) == .alfredDefault)
        #expect(AlfredEscaping(rawValue: 68) == [.doubleQuotes, .backslashes])
    }

    @Test func allEscapesEveryClass() {
        #expect(AlfredEscaping(rawValue: 127).escape(sample) == #"a\ b\`c\"d\(e\)f\[g\]h\{i\}j\;k\$l\\m"#)
    }

    @Test func alfredDefaultLeavesSpacesBracketsAndSemicolons() {
        // 102 = ` " $ \ 만
        #expect(AlfredEscaping(rawValue: 102).escape(sample) == #"a b\`c\"d(e)f[g]h{i}j;k\$l\\m"#)
    }

    @Test func sixtyEightEscapesOnlyQuotesAndBackslashes() {
        #expect(AlfredEscaping(rawValue: 68).escape(sample) == #"a b`c\"d(e)f[g]h{i}j;k$l\\m"#)
    }

    @Test func zeroIsIdentity() {
        #expect(AlfredEscaping(rawValue: 0).escape(sample) == sample)
        #expect(AlfredEscaping().escape("") == "")
        #expect(AlfredEscaping.all.escape("") == "")
    }

    @Test func backslashIsNotDoubleEscaped() {
        // \" → \\\" : 백슬래시 하나, 따옴표 하나에 각각 한 번씩만
        #expect(AlfredEscaping(rawValue: 68).escape(#"\""#) == #"\\\""#)
        #expect(AlfredEscaping.backslashes.escape(#"\\"#) == #"\\\\"#)
        #expect(AlfredEscaping.all.escape(#"\ "#) == #"\\\ "#)
        // 백슬래시 비트가 꺼져 있으면 기존 백슬래시는 그대로
        #expect(AlfredEscaping.doubleQuotes.escape(#"\""#) == #"\\""#)
    }

    @Test func bracketsCoverParensSquareAndCurly() {
        #expect(AlfredEscaping.brackets.escape("()[]{}<>") == #"\(\)\[\]\{\}<>"#)
    }

    @Test func singleClasses() {
        #expect(AlfredEscaping.spaces.escape("a b  c") == #"a\ b\ \ c"#)
        #expect(AlfredEscaping.semicolons.escape("a;b") == #"a\;b"#)
        #expect(AlfredEscaping.dollars.escape("$HOME") == #"\$HOME"#)
        #expect(AlfredEscaping.backquotes.escape("`ls`") == #"\`ls\`"#)
        // 작은따옴표·탭·줄바꿈은 대상이 아니다
        #expect(AlfredEscaping.all.escape("'\t\n") == "'\t\n")
    }

    @Test func koreanIsUntouched() {
        #expect(AlfredEscaping.all.escape("한글 \"검색\"") == #"한글\ \"검색\""#)
        #expect(AlfredEscaping.alfredDefault.escape("이모지 👍🏽") == "이모지 👍🏽")
    }
}

@Suite("AlfredTemplate")
struct AlfredTemplateTests {
    @Test func substitutesQueryWithTransform() {
        #expect(AlfredTemplate.substitute("echo {query}", query: "a b") == "echo a b")
        #expect(AlfredTemplate.substitute("echo \"{query}\"", query: #"say "hi" $x"#, queryTransform: AlfredEscaping.alfredDefault.escape) == #"echo "say \"hi\" \$x""#)
        #expect(AlfredTemplate.substitute("{query}", query: "a b", queryTransform: { AlfredURLEncoding.encode($0) }) == "a%20b")
    }

    @Test func substitutesEveryOccurrence() {
        #expect(AlfredTemplate.substitute("{query}-{query}/{query}", query: "x") == "x-x/x")
        #expect(AlfredTemplate.substitute("{query}{query}", query: "") == "")
    }

    @Test func substitutesVariables() {
        let variables = ["lang": "ko", "q": "a b"]
        #expect(AlfredTemplate.substitute("lang={var:lang}", query: "", variables: variables) == "lang=ko")
        // 없는 변수는 빈 문자열
        #expect(AlfredTemplate.substitute("lang={var:missing}!", query: "", variables: variables) == "lang=!")
        #expect(AlfredTemplate.substitute("{query} {var:lang}", query: "Q", variables: variables) == "Q ko")
    }

    @Test func variableTransformAppliesOnlyToVariables() {
        let result = AlfredTemplate.substitute(
            "q={query}&v={var:q}&m={var:none}",
            query: "x y",
            variables: ["q": "a b"],
            queryTransform: { "<\($0)>" },
            variableTransform: { AlfredURLEncoding.encode($0) }
        )
        #expect(result == "q=<x y>&v=a%20b&m=")
    }

    @Test func unknownPlaceholdersAndShellSyntaxAreUntouched() {
        #expect(AlfredTemplate.substitute("{foo} {query}", query: "Q") == "{foo} Q")
        #expect(AlfredTemplate.substitute("echo ${HOME} ${#arr[@]} {query}", query: "Q") == "echo ${HOME} ${#arr[@]} Q")
        #expect(AlfredTemplate.substitute("awk '{print $1}'", query: "Q") == "awk '{print $1}'")
        #expect(AlfredTemplate.substitute("{}", query: "Q") == "{}")
    }

    @Test func dynamicHookFillsKnownPlaceholders() {
        let dynamic: (String) -> String? = { name in
            switch name {
            case "clipboard": return "CLIP"
            case "random uuid": return "UUID"
            default: return nil
            }
        }
        #expect(AlfredTemplate.substitute("{clipboard}|{random uuid}|{date}|{query}", query: "Q", dynamic: dynamic) == "CLIP|UUID|{date}|Q")
    }

    @Test func dynamicHookDoesNotShadowQueryOrVariables() {
        let result = AlfredTemplate.substitute("{query} {var:a}", query: "Q", variables: ["a": "A"], dynamic: { _ in "DYN" })
        #expect(result == "Q A")
    }

    @Test func unmatchedBracesAreLeftAlone() {
        #expect(AlfredTemplate.substitute("a { b {query}", query: "Q") == "a { b Q")
        #expect(AlfredTemplate.substitute("{query", query: "Q") == "{query")
        #expect(AlfredTemplate.substitute("x {query} {", query: "Q") == "x Q {")
        #expect(AlfredTemplate.substitute("} {query} }", query: "Q") == "} Q }")
        #expect(AlfredTemplate.substitute("{{query}}", query: "Q") == "{Q}")
    }

    @Test func templateWithoutBraceIsReturnedUnchanged() {
        var transformCalls = 0
        let result = AlfredTemplate.substitute("plain text }", query: "Q", queryTransform: { transformCalls += 1; return $0 })
        #expect(result == "plain text }")
        #expect(transformCalls == 0)
        #expect(AlfredTemplate.substitute("", query: "Q") == "")
    }

    @Test func substitutionIsSinglePass() {
        // 질의나 변수 값 안의 자리 표시자는 다시 치환하지 않는다
        #expect(AlfredTemplate.substitute("{query}", query: "{var:lang}", variables: ["lang": "ko"]) == "{var:lang}")
        #expect(AlfredTemplate.substitute("{var:a}", query: "Q", variables: ["a": "{query}"]) == "{query}")
    }

    @Test func koreanQuery() {
        #expect(AlfredTemplate.substitute("검색 {query} 끝", query: "한글 질의") == "검색 한글 질의 끝")
        #expect(AlfredTemplate.substitute("{var:이름}님", query: "", variables: ["이름": "길동"]) == "길동님")
    }

    @Test func usesQuery() {
        #expect(AlfredTemplate.usesQuery("open {query}"))
        #expect(AlfredTemplate.usesQuery("open {var:x}") == false)
    }

    @Test func referencedVariablesInOrderWithoutDuplicates() {
        #expect(AlfredTemplate.referencedVariables(in: "{var:b} {var:a} {query} {var:b} {var:c}") == ["b", "a", "c"])
        #expect(AlfredTemplate.referencedVariables(in: "no vars {query}") == [])
        // 닫히지 않은 참조에서 멈춘다
        #expect(AlfredTemplate.referencedVariables(in: "{var:ok} {var:broken") == ["ok"])
        #expect(AlfredTemplate.referencedVariables(in: "{var:한글}") == ["한글"])
    }
}

@Suite("AlfredURLEncoding")
struct AlfredURLEncodingTests {
    @Test func encodesWithPlusSpaces() {
        #expect(AlfredURLEncoding.encode("a b/한", spaces: "+") == "a+b%2F%ED%95%9C")
    }

    @Test func defaultSpacesArePercent20() {
        #expect(AlfredURLEncoding.encode("a b/한") == "a%20b%2F%ED%95%9C")
        #expect(AlfredURLEncoding.encode("a b", spaces: "") == "a%20b")
    }

    @Test func unreservedCharactersStay() {
        #expect(AlfredURLEncoding.encode("AZaz09-._~") == "AZaz09-._~")
        #expect(AlfredURLEncoding.encode("a+b&c=d?e#f") == "a%2Bb%26c%3Dd%3Fe%23f")
    }

    @Test func literalPercentIsNotMistakenForSpace() {
        // 입력의 "%20" 은 "%2520" 이 되고, 공백 치환이 이를 건드리지 않아야 한다
        #expect(AlfredURLEncoding.encode("100%20 x", spaces: "+") == "100%2520+x")
    }
}
