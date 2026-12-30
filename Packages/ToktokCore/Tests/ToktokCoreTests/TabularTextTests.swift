import Foundation
import Testing
@testable import ToktokCore

@Suite("TabularText.parse")
struct TabularTextParseTests {
    @Test(arguments: [
        ("a,b\nc,d", [["a", "b"], ["c", "d"]]),
        ("a,b\r\nc,d\r\n", [["a", "b"], ["c", "d"]]),
        ("a,b\rc,d\r", [["a", "b"], ["c", "d"]]),
        ("a,b\nc,d\n", [["a", "b"], ["c", "d"]]),
        ("a,b\r\nc,d\ne,f\rg,h", [["a", "b"], ["c", "d"], ["e", "f"], ["g", "h"]]),
    ])
    func parsesLineEndings(text: String, expected: [[String]]) {
        #expect(TabularText.parse(text, delimiter: ",") == expected)
    }

    @Test func emptyInputIsNoRows() {
        #expect(TabularText.parse("", delimiter: ",") == [])
        #expect(TabularText.parse("\u{FEFF}", delimiter: ",") == [])
    }

    @Test func stripsLeadingBOM() {
        #expect(TabularText.parse("\u{FEFF}이름,나이\r\n홍길동,30\r\n", delimiter: ",") == [["이름", "나이"], ["홍길동", "30"]])
    }

    @Test func finalNewlineMakesNoEmptyRowButBlankLinesInsideStay() {
        #expect(TabularText.parse("a\n", delimiter: ",") == [["a"]])
        #expect(TabularText.parse("a\n\nb\n", delimiter: ",") == [["a"], [""], ["b"]])
        #expect(TabularText.parse("a\n\n", delimiter: ",") == [["a"], [""]])
        #expect(TabularText.parse("\n", delimiter: ",") == [[""]])
    }

    @Test func quotedFieldsWithEscapesDelimitersAndNewlines() {
        let text = "name,note\r\n\"Kim, Ana\",\"She said \"\"hi\"\"\"\r\n\"line1\nline2\",\"crlf\r\ninside\"\r\n"
        #expect(TabularText.parse(text, delimiter: ",") == [
            ["name", "note"],
            ["Kim, Ana", "She said \"hi\""],
            ["line1\nline2", "crlf\r\ninside"],
        ])
    }

    @Test func emptyAndTrailingFields() {
        #expect(TabularText.parse("a,,c,", delimiter: ",") == [["a", "", "c", ""]])
        #expect(TabularText.parse("\"\",x", delimiter: ",") == [["", "x"]])
        #expect(TabularText.parse(",", delimiter: ",") == [["", ""]])
    }

    @Test func unterminatedQuoteTakesTheRest() {
        #expect(TabularText.parse("a,\"bc\nd,e", delimiter: ",") == [["a", "bc\nd,e"]])
        #expect(TabularText.parse("\"", delimiter: ",") == [[""]])
    }

    @Test func strayQuotesAreKeptLeniently() {
        // 칸 중간의 따옴표는 글자 그대로, 닫는 따옴표 뒤의 글자는 이어 붙인다
        #expect(TabularText.parse("ab\"c,d", delimiter: ",") == [["ab\"c", "d"]])
        #expect(TabularText.parse("\"ab\"cd,e", delimiter: ",") == [["abcd", "e"]])
        #expect(TabularText.parse("\"a\"\"\",b", delimiter: ",") == [["a\"", "b"]])
        // 앞에 공백이 있으면 따옴표 칸이 아니다 (RFC 4180)
        #expect(TabularText.parse("a, \"b\"", delimiter: ",") == [["a", " \"b\""]])
    }

    @Test func parsesTSVAndSemicolons() {
        #expect(TabularText.parse("a\tb, c\n1\t2\n", delimiter: "\t") == [["a", "b, c"], ["1", "2"]])
        #expect(TabularText.parse("이름;가격\n사과;1,5\n", delimiter: ";") == [["이름", "가격"], ["사과", "1,5"]])
        #expect(TabularText.parse("\"a\tb\"\tc", delimiter: "\t") == [["a\tb", "c"]])
    }

    @Test func raggedRowsAreKeptAsWritten() {
        #expect(TabularText.parse("a,b,c\n1\n2,3\n", delimiter: ",") == [["a", "b", "c"], ["1"], ["2", "3"]])
    }

    @Test func combiningMarkAfterQuoteDoesNotBreakParsing() {
        // Character 단위로 읽으면 "\"" + 결합 문자가 한 글자가 되어 따옴표를 놓친다
        #expect(TabularText.parse("\"e\u{301}\",x", delimiter: ",") == [["e\u{301}", "x"]])
        #expect(TabularText.parse("\"\u{301}a\",x", delimiter: ",") == [["\u{301}a", "x"]])
    }
}

@Suite("TabularText.detectDelimiter")
struct TabularTextDetectDelimiterTests {
    @Test(arguments: [
        ("a,b,c\n1,2,3\n4,5,6\n", ","),
        ("a\tb\tc\n1\t2\t3\n", "\t"),
        ("a;b;c\n1;2;3\n", ";"),
        // 유럽식: 소수점 쉼표가 섞여도 세미콜론이 줄마다 일정하다
        ("이름;가격\n사과;1,5\n배;2,25\n귤;3\n", ";"),
        // 따옴표 안의 쉼표는 세지 않는다
        ("\"a,b\";\"c,d,e\"\n1;2\n", ";"),
        // 글 속 쉼표가 들쭉날쭉한 TSV
        ("name\tdesc\nfoo\tred, green, blue\nbar\tblue\nbaz\tx, y\n", "\t"),
        // 같으면 쉼표
        ("a,b;c\n", ","),
        ("", ","),
        ("한 칸짜리\n둘째 줄\n", ","),
        ("\u{FEFF}a\tb\n", "\t"),
    ] as [(String, Character)])
    func detects(text: String, expected: Character) {
        #expect(TabularText.detectDelimiter(text) == expected)
    }

    @Test func quotedNewlinesDoNotSplitSampleLines() {
        // 따옴표를 무시하고 줄을 나누면 쉼표가 줄마다 하나씩 나와 쉼표가 이긴다
        let text = "\"x,y\nz,w\";1\n\"p,q\nr,s\";2\n"
        #expect(TabularText.detectDelimiter(text) == ";")
    }

    @Test func looksOnlyAtFirstTenLines() {
        let head = Array(repeating: "a;b", count: 10).joined(separator: "\n")
        let tail = Array(repeating: "a,b,c,d", count: 30).joined(separator: "\n")
        #expect(TabularText.detectDelimiter(head + "\n" + tail) == ";")
    }

    @Test func higherCountWinsWhenEquallyConsistent() {
        #expect(TabularText.detectDelimiter("a;b;c,d\ne;f;g,h\n") == ";")
    }
}

@Suite("TabularText.serialize")
struct TabularTextSerializeTests {
    @Test func quotesOnlyWhenNeeded() {
        let rows = [["plain", "has,comma", "has \"quote\"", "line\nbreak", " lead", "trail ", "cr\rx", ""]]
        #expect(TabularText.serialize(rows, delimiter: ",")
            == "plain,\"has,comma\",\"has \"\"quote\"\"\",\"line\nbreak\",\" lead\",\"trail \",\"cr\rx\",\r\n")
    }

    @Test func tabDelimiterQuotesTabsButNotCommas() {
        #expect(TabularText.serialize([["a,b", "c\td"]], delimiter: "\t", lineEnding: "\n") == "a,b\t\"c\td\"\n")
    }

    @Test func crlfInsideFieldIsQuoted() {
        #expect(TabularText.serialize([["a\r\nb"]], delimiter: ",", lineEnding: "\n") == "\"a\r\nb\"\n")
    }

    @Test func endsWithLineEndingAndEmptyIsEmpty() {
        #expect(TabularText.serialize([], delimiter: ",") == "")
        #expect(TabularText.serialize([["a", "b"], ["c"]], delimiter: ",") == "a,b\r\nc\r\n")
        #expect(TabularText.serialize([["a"], ["b"]], delimiter: ";", lineEnding: "\n") == "a\nb\n")
    }

    @Test(arguments: [
        [["a", "b"], ["c", "d"]],
        [["이름", "메모"], ["Kim, Ana", "She said \"hi\""], ["x\ny", " pad "], [""], ["", ""]],
        [["\"", "\"\""], ["a\r\nb", "tab\there"]],
    ])
    func roundTrips(rows: [[String]]) {
        for delimiter: Character in [",", "\t", ";"] {
            let text = TabularText.serialize(rows, delimiter: delimiter)
            #expect(TabularText.parse(text, delimiter: delimiter) == rows)
        }
    }

    @Test func convertsCSVToTSV() {
        let csv = "a,\"b\tc\",d\r\n1,2,3\r\n"
        let rows = TabularText.parse(csv, delimiter: TabularText.detectDelimiter(csv))
        #expect(TabularText.serialize(rows, delimiter: "\t", lineEnding: "\n") == "a\t\"b\tc\"\td\n1\t2\t3\n")
    }
}

@Suite("TabularText.rectangular")
struct TabularTextRectangularTests {
    @Test func padsToWidestRow() {
        #expect(TabularText.rectangular([["a", "b", "c"], ["1"], [], ["x", "y"]])
            == [["a", "b", "c"], ["1", "", ""], ["", "", ""], ["x", "y", ""]])
    }

    @Test func leavesRectangularAndEmptyAlone() {
        #expect(TabularText.rectangular([]) == [])
        #expect(TabularText.rectangular([["a", "b"], ["c", "d"]]) == [["a", "b"], ["c", "d"]])
    }
}

@Suite("TabularText.htmlTable")
struct TabularTextHTMLTableTests {
    @Test func buildsStandaloneDocumentWithHeader() {
        let html = TabularText.htmlTable([["이름", "점수"], ["Kim", "90"]], title: "성적표")
        #expect(html.hasPrefix("<!doctype html>\n"))
        #expect(html.contains("<meta charset=\"utf-8\">"))
        #expect(html.contains("<title>성적표</title>"))
        #expect(html.contains("<style>"))
        #expect(html.contains("border-collapse: collapse"))
        #expect(html.contains("border: 1px solid"))
        #expect(html.contains("padding:"))
        #expect(html.contains("-apple-system"))
        #expect(html.contains("<thead>\n<tr><th>이름</th><th>점수</th></tr>\n</thead>"))
        #expect(html.contains("<tbody>\n<tr><td>Kim</td><td>90</td></tr>\n</tbody>"))
        #expect(html.hasSuffix("</table>\n</body>\n</html>\n"))
        #expect(html.components(separatedBy: "<table>").count == 2)
    }

    @Test func escapesAllText() {
        let html = TabularText.htmlTable([["<b>&\"'"], ["a < b > c"]], title: "A & <B>")
        #expect(html.contains("<title>A &amp; &lt;B&gt;</title>"))
        #expect(html.contains("<th>&lt;b&gt;&amp;&quot;&#39;</th>"))
        #expect(html.contains("<td>a &lt; b &gt; c</td>"))
        #expect(!html.contains("<b>"))
    }

    @Test func withoutHeaderRowEverythingIsBody() {
        let html = TabularText.htmlTable([["a", "b"], ["c", "d"]], title: "t", headerRow: false)
        #expect(!html.contains("<thead>"))
        #expect(!html.contains("<th>"))
        #expect(html.contains("<tr><td>a</td><td>b</td></tr>\n<tr><td>c</td><td>d</td></tr>"))
    }

    @Test func padsRaggedRowsAndHandlesEmptyTables() {
        let html = TabularText.htmlTable([["a", "b", "c"], ["1"]], title: "t")
        #expect(html.contains("<tr><td>1</td><td></td><td></td></tr>"))
        let empty = TabularText.htmlTable([], title: "빈 표")
        #expect(empty.contains("<table>\n</table>"))
        let headerOnly = TabularText.htmlTable([["h"]], title: "t")
        #expect(headerOnly.contains("<thead>"))
        #expect(!headerOnly.contains("<tbody>"))
    }

    /// 날짜·전화번호가 접히지 않고, 인쇄할 때 한 행이 두 쪽으로 갈라지지 않게
    @Test func cellsGrowWithTheirTextAndRowsStayWhole() {
        let html = TabularText.htmlTable([["h"], ["2026-12-29"]], title: "t")
        #expect(html.contains("width: max-content") && html.contains("max-width: 24em"))
        #expect(html.contains("tr { break-inside: avoid; }"))
    }

    @Test func keepsNewlinesVisibleWithPreWrap() {
        let html = TabularText.htmlTable([["h"], ["줄1\n줄2"]], title: "t")
        #expect(html.contains("white-space: pre-wrap"))
        #expect(html.contains("<td>줄1\n줄2</td>"))
    }
}

@Suite("TabularText.markdownTable")
struct TabularTextMarkdownTableTests {
    @Test func firstRowIsHeader() {
        #expect(TabularText.markdownTable([["이름", "점수"], ["Kim", "90"], ["Lee", "85"]])
            == "| 이름 | 점수 |\n| --- | --- |\n| Kim | 90 |\n| Lee | 85 |\n")
    }

    @Test func escapesPipesAndNewlines() {
        #expect(TabularText.markdownTable([["a|b"], ["x\ny"], ["p\r\nq\rr"]])
            == "| a\\|b |\n| --- |\n| x<br>y |\n| p<br>q<br>r |\n")
    }

    @Test func padsRaggedRows() {
        #expect(TabularText.markdownTable([["a", "b"], ["1"], ["2", "3", "4"]])
            == "| a | b |  |\n| --- | --- | --- |\n| 1 |  |  |\n| 2 | 3 | 4 |\n")
    }

    @Test func emptyIsEmpty() {
        #expect(TabularText.markdownTable([]) == "")
        #expect(TabularText.markdownTable([[]]) == "")
        #expect(TabularText.markdownTable([["only header"]]) == "| only header |\n| --- |\n")
    }
}
