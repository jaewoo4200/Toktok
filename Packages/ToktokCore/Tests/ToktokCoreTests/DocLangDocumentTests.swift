import Foundation
import Testing
@testable import ToktokCore

/// rhwp 가 HWP·HWPX 에서 뽑은 DocLang XML → HTML
@Suite("DocLang → HTML")
struct DocLangDocumentTests {
    private func page(
        _ blocks: String, rendered: [String]? = nil, title: String = "문서", picture: @escaping (String) -> String? = { _ in nil }
    ) throws -> DocLangDocument.Page {
        try DocLangDocument(Data("<doclang version=\"0.6\">\(blocks)</doclang>".utf8))
            .page(title: title, rendered: rendered.map(RenderedDocumentText.init), picture: picture)
    }

    private func body(_ blocks: String, rendered: [String]? = nil) throws -> String {
        let html = try page(blocks, rendered: rendered).html
        let start = try #require(html.range(of: "<body>\n")), end = try #require(html.range(of: "\n</body>"))
        return String(html[start.upperBound..<end.lowerBound])
    }

    @Test func paragraphsKeepTheirEmphasis() throws {
        #expect(try body("<text>가 &lt;b&gt; &amp; <bold>굵게 <italic>기울임</italic></bold></text><text></text><text>한 줄\n다음 줄</text>")
            == "<p>가 &lt;b&gt; &amp; <strong>굵게 <em>기울임</em></strong></p>\n<p>한 줄<br>다음 줄</p>")
        #expect(try body("<text><underline>a</underline><strikethrough>b</strikethrough><superscript>c</superscript><subscript>d</subscript></text>")
            == "<p><u>a</u><s>b</s><sup>c</sup><sub>d</sub></p>")
    }

    @Test func headingsKeepTheirLevel() throws {
        #expect(try body("<heading level=\"2\">나</heading><heading level=\"9\">다</heading><heading>라</heading>") == "<h2>나</h2>\n<h6>다</h6>\n<h1>라</h1>")
    }

    @Test func pageTitleIsEscaped() throws {
        let html = try page("", title: "a <b> & c").html
        #expect(html.contains("<title>a &lt;b&gt; &amp; c</title>") && html.contains("charset=\"utf-8\""))
    }

    @Test func bulletedListsAreNested() throws {
        #expect(try body("<list class=\"unordered\"><ldiv/><text>하나</text><text>이어서</text><ldiv/><text>둘</text><list class=\"unordered\"><ldiv/><text>안쪽</text></list></list>")
            == "<ul>\n<li>하나<br>이어서</li>\n<li>둘\n<ul>\n<li>안쪽</li>\n</ul></li>\n</ul>")
    }

    /// 번호는 그린 문서에 보이는 그대로. `<ol>` 은 본문이 끼면 1부터 다시 세어 "제2조" 가 1 이 된다.
    @Test func numbersComeFromTheRenderedDocument() throws {
        let contract = """
        <text>계약서</text><heading level="1">총칙</heading><list class="ordered"><ldiv/><text>(목적)</text></list><text>이 계약은 목적을 정한다.</text>\
        <list class="ordered"><ldiv/><text>(정의)</text></list><list class="ordered"><ldiv/><text>갑: 파는 이</text><ldiv/><text>을: 사는 이가 길게 이어지는 줄</text><ldiv/><text>(대금)</text></list>
        """
        let rendered = ["계약서\n제 1 장 총칙\n제1조(목적)\n이 계약은 목적을 정한다.", "제2조(정의)\n가.갑: 파는 이\n나.을: 사는 이가 길게\n이어지는 줄\n제3조(대금)"]
        let result = try page(contract, rendered: rendered)
        #expect(try body(contract, rendered: rendered) == """
        <p>계약서</p>
        <h1>제1장 총칙</h1>
        <p>제1조(목적)</p>
        <p>이 계약은 목적을 정한다.</p>
        <p>제2조(정의)</p>
        <p>가. 갑: 파는 이</p>
        <p>나. 을: 사는 이가 길게 이어지는 줄</p>
        <p>제3조(대금)</p>
        """)
        #expect(result.missingNumbers == 0 && result.missingLines == 0 && result.hiddenParagraphs == 0)
    }

    /// 모르는 번호를 지어내지 않는다
    @Test func unknownNumbersAreCounted() throws {
        let list = "<list class=\"ordered\"><ldiv/><text>하나</text><ldiv><marker>(2)</marker></ldiv><text>둘</text></list>"
        #expect(try body(list) == "<p>하나</p>\n<p>(2) 둘</p>")
        #expect(try page(list).missingNumbers == 1)
        #expect(try page(list, rendered: ["다른 글"]).missingNumbers == 1)
    }

    /// 같은 말로 시작하는 조항이 여럿이면 차례대로
    @Test func repeatedItemsKeepTheirOwnNumbers() throws {
        let item = "<list class=\"ordered\"><ldiv/><text>목적</text><ldiv/><text>정의</text></list>"
        #expect(try body(item + item, rendered: ["1.목적\n2.정의\n3.목적\n4.정의"]) == "<p>1. 목적</p>\n<p>2. 정의</p>\n<p>3. 목적</p>\n<p>4. 정의</p>")
    }

    /// 각주 표시가 붙은 짧은 조항이 뒤쪽의 같은 조항으로 건너뛰지 않는다
    @Test func noteMarksDoNotShiftNumbers() throws {
        let part = "<list class=\"ordered\"><ldiv/><text>목적</text><ldiv/><text>정의</text><ldiv/><text>비용</text></list>"
        let html = try body("\(part)<text>제2부</text>\(part)", rendered: ["제1조목적\n제2조정의1)\n제3조비용\n제2부\n제4조목적\n제5조정의\n제6조비용"])
        #expect(html == "<p>제1조 목적</p>\n<p>제2조 정의</p>\n<p>제3조 비용</p>\n<p>제2부</p>\n<p>제4조 목적</p>\n<p>제5조 정의</p>\n<p>제6조 비용</p>")
        // 첫 줄이 한두 글자뿐이어도 (좁은 칸, 강제 줄바꿈)
        #expect(try body("<list class=\"ordered\"><ldiv/><text>기간\n2026년 1월부터</text></list>", rendered: ["1.기간\n2026년 1월부터"]) == "<p>1. 기간<br>2026년 1월부터</p>")
    }

    /// 번호 없는 문단의 "2026년" 이나 "제3회" 는 번호가 아니다
    @Test func wordsOfOtherParagraphsAreNotNumbers() throws {
        #expect(try body("<text>2026년 직원 채용</text><heading>직원 채용</heading>", rendered: ["2026년 직원 채용\n1.직원 채용"]) == "<p>2026년 직원 채용</p>\n<h1>1. 직원 채용</h1>")
        let sentence = "<text>1차 면접 일정은 따로 알리며 장소는 함께 적는다.</text><heading>면접 일정</heading>"
        #expect(try body(sentence, rendered: ["1차 면접 일정은 따로\n알리며 장소는 함께 적는다.\n3.면접 일정"]).hasSuffix("<h1>3. 면접 일정</h1>"))
        let header = "<page_header><text>제3회 정기 총회</text></page_header><heading>정기 총회</heading>"
        #expect(try body(header, rendered: ["제3회 정기 총회\n가.정기 총회", "제3회 정기 총회"]).hasSuffix("<h1>가. 정기 총회</h1>"))
        // 앞에 번호 없이 나온 같은 말
        let cell = "<table><fcel/><text>연구 목표</text><nl/></table><heading>연구 목표</heading>"
        #expect(try body(cell, rendered: ["연구 목표\n1.연구 목표"]).hasSuffix("<h1>1. 연구 목표</h1>"))
    }

    /// 앞에 나온 글머리표·그림 설명·되풀이되는 표 머리줄이 뒤의 제목에 번호로 붙지 않는다
    @Test func earlierLinesAreNotNumbers() throws {
        let headings = "<heading>개요</heading><heading>추진 실적</heading>"
        let bullet = "<list class=\"unordered\"><ldiv/><text>2025년 추진 실적</text></list>\(headings)"
        #expect(try body(bullet, rendered: ["○2025년 추진 실적\n1.개요\n2.추진 실적"]).hasSuffix("<h1>2. 추진 실적</h1>"))
        let caption = "<table><caption>표 1 추진 실적</caption><fcel/><text>칸</text><nl/></table>\(headings)"
        #expect(try body(caption, rendered: ["표 1 추진 실적\n칸\n1.개요\n2.추진 실적"]).hasSuffix("<h1>2. 추진 실적</h1>"))
        let table = "<table><ched/><text>추진 실적</text><nl/><fcel/><text>가나</text><nl/><fcel/><text>다라</text><nl/></table>\(headings)"
        #expect(try body(table, rendered: ["추진 실적\n가나", "추진 실적\n다라\n1.개요\n2.추진 실적"]).hasSuffix("<h1>2. 추진 실적</h1>"))
        // 그림 설명은 문서에 없고 그린 글에만 있다
        #expect(try body(headings, rendered: ["그림 1 추진 실적\n1.개요\n2.추진 실적"]).hasSuffix("<h1>2. 추진 실적</h1>"))
    }

    /// 손으로 적은 "가. 배경" 이 앞선 장의 자동 제목과 똑같이 보여도, 뒤의 제목들이 다음 장의 번호를 가져가지 않는다
    @Test("손으로 적은 번호", arguments: [
        ("<text>가. 배경</text><text>다. 일정</text>", ["가. 배경", "다. 일정"]),
        // 표에서 부르거나 본문에서 가리킨 항목
        ("<table><fcel/><text>나. 예산</text><nl/></table>", ["나. 예산"]),
    ])
    func typedNumbersKeepTheirPlace(typed: String, lines: [String]) throws {
        func chapter(_ title: String, _ items: [String]) -> String { "<heading>\(title)</heading>" + items.map { "<heading level=\"2\">\($0)</heading>" }.joined() }
        let blocks = chapter("가 과", ["배경", "예산", "일정"]) + chapter("나 과", []) + typed + chapter("다 과", ["배경", "실적", "예산", "일정"])
        let expected = ["1. 가 과", "가. 배경", "나. 예산", "다. 일정", "2. 나 과"] + lines + ["3. 다 과", "가. 배경", "나. 실적", "다. 예산", "라. 일정"]
        let html = try body(blocks, rendered: [expected.joined(separator: "\n")])
        #expect(html.replacing(/<[^>]+>/, with: "\n").split(separator: "\n").map(String.init) == expected)
    }

    /// 같은 물음이 되풀이되는 문제지. 수식은 같은 줄에 이어지기도, 다음 줄에 따로 있기도 하다.
    @Test func questionsWithFormulasKeepTheirOrder() throws {
        let question = "<list class=\"ordered\"><ldiv/><text>다음 식을 간단히 하시오.</text></list>", formula = "<formula>x</formula>"
        let html = try body("\(question)\(formula)\(question)\(formula)\(question)<text>x+1</text>", rendered: ["1.다음 식을 간단히 하시오. x+3\n2.다음 식을 간단히 하시오. x+2\n3.다음 식을 간단히 하시오.\nx+1"])
        #expect(html.matches(of: /(\d)\. 다음/).map { String($0.1) } == ["1", "2", "3"])
    }

    /// 글자표의 네모 숫자는 그린 문서에 ① 로 보인다. 손으로 적은 것이니 자동 번호가 아니다.
    @Test func typedBoxedNumbersAreText() throws {
        let page = try page("<heading>\u{F02B1} 안전한 거리</heading>", rendered: ["① 안전한 거리"])
        #expect(page.missingNumbers == 0 && page.html.contains("<h1>\u{F02B1} 안전한 거리</h1>"))
        let list = "<text>\u{F02B1} 안전한 거리</text><heading>안전한 거리</heading>"
        #expect(try body(list, rendered: ["① 안전한 거리\n2.안전한 거리"]).hasSuffix("<h1>2. 안전한 거리</h1>"))
    }

    /// 각주와 제목이 같은 말로 시작해도 번호를 바꿔 갖지 않는다
    @Test func notesAndHeadingsKeepTheirOwnNumbers() throws {
        let note = "<footnote><text>  근로기준법 제1조</text></footnote>", heading = "<heading>근로기준법</heading>"
        let headingFirst = try body("\(heading)<text>본문</text>\(note)", rendered: ["1.근로기준법\n본문1)\n1) 근로기준법 제1조"])
        #expect(headingFirst == "<h1>1. 근로기준법</h1>\n<p>본문<sup>1)</sup></p>\n<p>1) 근로기준법 제1조</p>")
        let noteFirst = try body("<text>본문</text>\(note)\(heading)", rendered: ["본문1)\n1) 근로기준법 제1조", "Ⅰ.근로기준법"])
        #expect(noteFirst.hasSuffix("<h1>Ⅰ. 근로기준법</h1>"))
    }

    /// 제목의 번호를 찾지 못했으면 알린다
    @Test func headingsWithoutALineAreCounted() throws {
        #expect(try page("<heading>목표</heading>", rendered: ["가현황"]).missingNumbers == 1)
        #expect(try page("<heading>목표</heading>", rendered: ["목표"]).missingNumbers == 0)
        #expect(try body("<heading>Scope</heading>", rendered: ["Article 1. Scope"]) == "<h1>Article 1. Scope</h1>")
    }

    @Test func onlyNumbersAreLabels() {
        for text in ["1.", "제1조", "제2조의3", "(가)", "가.", "①", "Ⅳ.", "iv)", "[별표1]", "1.1.2.", "a)", "㉮", "㈎", "ⓐ", "Section1."] { #expect(RenderedDocumentText.isLabel(text), "\(text)") }
        for text in ["위", "그리고", "가나.", "-", "○", "(주)갑", ""] { #expect(!RenderedDocumentText.isLabel(text), "\(text)") }
    }

    @Test func tablesKeepMergedCells() throws {
        let table = """
        <table><ched/><text>이름</text><lcel/><ched/><text>값</text><nl/><fcel/><text>가</text><fcel/><text>나</text><fcel/><text>1</text><text>2</text><nl/>\
        <ucel/><ecel/><fcel/><text>3</text><nl/></table>
        """
        #expect(try body(table) == """
        <table>
        <tr><th colspan="2">이름</th><th>값</th></tr>
        <tr><td rowspan="2">가</td><td>나</td><td>1<br>2</td></tr>
        <tr><td></td><td>3</td></tr>
        </table>
        """)
    }

    @Test func blockMergesAndNestedTablesSurvive() throws {
        let merged = "<table><fcel/><text>큰 칸</text><lcel/><nl/><ucel/><xcel/><nl/><fcel/><table><fcel/><text>안</text><nl/></table><ecel/><nl/></table>"
        #expect(try body(merged) == """
        <table>
        <tr><td rowspan="2" colspan="2">큰 칸</td></tr>
        <tr></tr>
        <tr><td><table>
        <tr><td>안</td></tr>
        </table></td><td></td></tr>
        </table>
        """)
        // 이을 칸이 없는 표식은 빈칸으로
        #expect(try body("<table><lcel/><ucel/><nl/></table>") == "<table>\n<tr><td></td><td></td></tr>\n</table>")
    }

    @Test func tableCaptionsComeAlong() throws {
        #expect(try body("<table><caption>표 1</caption><fcel/><text>가</text><nl/></table>") == "<table>\n<caption>표 1</caption>\n<tr><td>가</td></tr>\n</table>")
        // 자동 번호는 그린 문서에서
        let table = "<table><caption>표   합계</caption><fcel/><text>가</text><nl/></table>"
        let html = try body(table + table, rendered: ["가\n표 1 합계\n가\n표 2 합계"])
        #expect(html.contains("<caption>표 1 합계</caption>") && html.contains("<caption>표 2 합계</caption>"))
    }

    /// 숫자만 다른 설명이 서로 바뀌지 않는다
    @Test func captionsKeepTheirOwnWords() throws {
        let table = { (caption: String) in "<table><caption>\(caption)</caption><fcel/><text>칸</text><nl/></table>" }
        let years = try body(table("표   2025년 매출") + table("표   2026년 매출"), rendered: ["표 1 2025년 매출\n칸\n표 2 2026년 매출\n칸"])
        #expect(years.contains("<caption>표 1 2025년 매출</caption>") && years.contains("<caption>표 2 2026년 매출</caption>"))
        // 차례에 적힌 같은 줄에는 쪽 번호가 있다
        let contents = try body("<text>표 1 매출\t2</text>" + table("표   매출"), rendered: ["표 1 매출\t2", "표 1 매출\n칸"])
        #expect(contents.contains("<caption>표 1 매출</caption>"))
        // 여러 줄로 나뉜 설명과 문장 속 번호
        #expect(try body(table("표   지역별 매출과 인원"), rendered: ["표 1 지역별 매출과 \n인원\n칸"]).contains("<caption>표 1 지역별 매출과 인원</caption>"))
        #expect(try body("<text>[그림  ] 흐름</text>", rendered: ["[그림 1] 흐름"]) == "<p>[그림 1] 흐름</p>")
        // 한글이 넣어 주는 그대로인 설명, 각주가 달린 설명
        #expect(try body(table("표  ") + table("표  "), rendered: ["표 1\n칸\n표 2\n칸"]).matches(of: /<caption>표 \d<\/caption>/).count == 2)
        #expect(try body(table("표   매출"), rendered: ["표 1 매출1)\n칸"]).contains("<caption>표 1 매출"))
        // 찾지 못하면 문서에 적힌 그대로
        #expect(try body(table("표   매출"), rendered: ["표 매출 합계"]).contains("<caption>표\u{A0}\u{A0} 매출</caption>"))
    }

    @Test func picturesAreFilledIn() throws {
        let xml = "<picture><src uri=\"a/b.png\"/></picture><picture><src uri=\"c.wmf\"/></picture>"
        let page = try page(xml) { $0 == "a/b.png" ? "data:image/png;base64,AA==" : nil }
        #expect(page.html.contains("<p><img src=\"data:image/png;base64,AA==\" alt=\"\"></p>"))
        #expect(page.missingPictures == 1)
    }

    @Test func pictureAddressesFollowTheDocument() throws {
        let picture = { (name: String) in "<picture><src uri=\"\(name)\"/></picture>" }
        let xml = "<doclang>\(picture("a"))<page_header>\(picture("b"))</page_header><table><fcel/>\(picture("c"))<nl/></table><list><ldiv/>\(picture("d"))</list><footnote>\(picture("e"))</footnote></doclang>"
        let document = try DocLangDocument(Data(xml.utf8))
        #expect(document.pictureAddresses == ["a", "b", "c", "d", "e"])
        #expect(document.bodyPictureCount == 3)
    }

    /// 문서가 이 Mac 의 파일이나 스크립트로 가는 링크를 심지 못한다
    @Test func onlyWebLinksRemain() throws {
        #expect(try body("<text><href uri=\"https://a.kr/?x=1&amp;y=&quot;\">웹</href> <href uri=\"javascript:alert(1)\">글</href> <href uri=\"file:///etc/hosts\">파일</href></text>")
            == "<p><a href=\"https://a.kr/?x=1&amp;y=&quot;\">웹</a> 글 파일</p>")
    }

    /// 앞뒤에 붙어 한 글자로 읽히는 문자가 `<` 와 따옴표를 숨기지 못한다
    @Test func joinedCharactersAreEscaped() throws {
        let trick = "&lt;script&gt;&quot;".replacing("&", with: "\u{600}&").replacing(";", with: ";\u{301}")
        for html in [try body("<text><href uri=\"https://a.kr/\(trick)\">웹</href></text>"), try body("<text>\(trick)</text>")] {
            let scalars = html.unicodeScalars
            #expect(scalars.count { $0 == "<" } == (html.contains("href") ? 4 : 2) && scalars.count { $0 == "\"" } == (html.contains("href") ? 2 : 0))
        }
        #expect(HTMLText.escaped("\u{600}<\"\u{301}&>") == "\u{600}&lt;&quot;\u{301}&amp;&gt;")
    }

    /// 서식의 빈칸. 줄을 바꿀 수 있게 한 칸은 보통 빈칸이다.
    @Test func runsOfSpacesAreKept() throws {
        #expect(try body("<text>성    명 : &amp;  (인)</text>") == "<p>성\u{A0}\u{A0}\u{A0} 명 : &amp;\u{A0} (인)</p>")
    }

    /// 머리말은 앞에, 꼬리말은 끝에 한 번씩만. 쪽 번호만 있던 줄은 뺀다.
    @Test func runningTextIsKeptOnce() throws {
        let xml = """
        <text>제목</text><page_header><text>머리말</text></page_header><page_footer><text>꼬리말</text><text>-  -</text></page_footer><text>본문</text>\
        <page_header><text>머리말</text></page_header><page_footer><text>-   -</text></page_footer><page_break/><text>끝</text>
        """
        #expect(try body(xml) == "<p>머리말</p>\n<p>제목</p>\n<p>본문</p>\n<p>끝</p>\n<p>꼬리말</p>\n<p>-\u{A0} -</p>")
    }

    @Test func notesAreMarkedInTheirParagraph() throws {
        let xml = """
        <text>본문</text><footnote><text>  첫 주</text><text>이어서</text></footnote><footnote><text>  미주</text></footnote>\
        <list class="unordered"><ldiv/><text>점</text></list><footnote><text>둘째 주</text></footnote><table><fcel/><text>칸</text><footnote><text>칸 주</text></footnote><nl/></table>
        """
        #expect(try body(xml) == """
        <p>본문<sup>1)</sup><sup>2)</sup></p>
        <p>1) 첫 주</p>
        <p>이어서</p>
        <p>2) 미주</p>
        <ul>
        <li>점<sup>3)</sup></li>
        </ul>
        <p>3) 둘째 주</p>
        <table>
        <tr><td>칸<sup>4)</sup><br>4) 칸 주</td></tr>
        </table>
        """)
        // 그린 문서에 보이는 번호가 있으면 그대로
        let html = try body(xml, rendered: ["본문1i\n점2\n칸3\n1) 첫 주\n이어서\n2) 둘째 주\n3) 칸 주\ni 미주"])
        #expect(html.contains("<p>본문<sup>1)</sup>") && html.contains("<p>2) 둘째 주</p>") && html.contains("<br>3) 칸 주"))
    }

    /// DocLang 에 없는 글(그림 설명)과 있으면 안 되는 글(숨은 설명)
    @Test func differencesFromTheRenderedDocumentAreCounted() throws {
        let xml = "<text>첫 문단은 조금 길게 이어진다 </text><text>숨은 설명의 비밀</text><list class=\"unordered\"><ldiv/><text>점 하나</text></list><page_header><text>머리말</text></page_header>"
        let page = try page(xml, rendered: ["머리말\n첫 문단은 조금\n길게 이어진다\n그림 1 매출 추이\no 점 하나\n- 1 -", "머리말\n- 2 -"])
        #expect(page.missingLines == 1 && page.hiddenParagraphs == 1)
        // 수식은 두 쪽이 달리 적는다
        let formula = "<text>식 앞</text><formula>\\frac{1}{2}</formula>"
        #expect(try self.page(formula, rendered: ["식 앞 {1} over {2}"]).missingLines == 0)
    }

    /// 틀린 알림은 진짜 알림을 묻는다
    @Test func pageNumbersAndMarksAreNotMissingText() throws {
        let roman = try page("<text>첫 쪽 글</text><text>둘째 쪽 글</text>", rendered: ["첫 쪽 글\n- ii -", "둘째 쪽 글\n- iii -"])
        #expect(roman.missingLines == 0)
        let marks = try page("<text>수급인의 책임과 갑의 의무</text><list class=\"unordered\"><ldiv/><text>갑</text></list>", rendered: ["수급인a)의 책임과 갑의 의무\nㅇ 갑"])
        #expect(marks.missingLines == 0 && marks.hiddenParagraphs == 0)
    }

    /// 흔한 말로 끝나거나 숫자뿐인 숨은 설명, 쪽을 넘어가는 문단
    @Test func hiddenTextIsNoticed() throws {
        let shown = "담당자에게 문의하여 주시기 바랍니다."
        #expect(try page("<text>\(shown)</text><text>최저 납품가는 더 낮출 수 있으니 담당자에게 문의하여 주시기 바랍니다.</text>", rendered: [shown]).hiddenParagraphs == 1)
        #expect(try page("<text>\(shown)</text><text>32,000,000</text>", rendered: [shown]).hiddenParagraphs == 1)
        let split = try page("<text>이 문단은 두 쪽에 걸쳐 있어서 꼬리말이 가운데에 낀다</text>", rendered: ["이 문단은 두 쪽에 걸쳐\n꼬리말", "있어서 꼬리말이 가운데에 낀다\n꼬리말"])
        #expect(split.hiddenParagraphs == 0)
        // 좁은 칸은 쪽 끝에 몇 글자만 남기기도 한다. 한쪽에 다 있는 말과 겹치는 것은 숨은 글이다.
        let cell = "<text>가로등이 자주 꺼져서 밤길이 어둡다</text>"
        #expect(try page(cell, rendered: ["접수\n가로등이\n처리 중", "자주 꺼져서 밤\n길이 어둡다\n접수"]).hiddenParagraphs == 0)
        #expect(try page(cell, rendered: ["접수\n가로등이\n자주 꺼진다", "밤길 안내"]).hiddenParagraphs == 1)
    }

    @Test func layoutDataIsLeftOut() throws {
        #expect(try body("<group><thread thread_id=\"1\"/></group><group><custom><hwp_prop name=\"ns\" value=\"x\"/></custom></group><text><location value=\"3\"/><custom>x</custom>글</text><formula>x &lt; y</formula>")
            == "<p>글</p>\n<p><code>x &lt; y</code></p>")
    }

    @Test func brokenDocumentsAreErrors() {
        for text in ["", "글", "<doclang><text>", "<html/>"] {
            #expect(throws: DocLangDocument.ReadingError.self, "\(text)") { try DocLangDocument(Data(text.utf8)) }
        }
    }
}
