import Foundation
import Testing
@testable import ToktokCore

@Suite("DOCX 문단 방향")
struct WordDirectionMarkupTests {
    private func document(_ body: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?><w:document xmlns:w=\"urn:w\"><w:body>\(body)</w:body></w:document>"
    }

    private func paragraph(_ properties: String, _ text: String = "글") -> String {
        "<w:p><w:pPr>\(properties)</w:pPr><w:r><w:t>\(text)</w:t></w:r></w:p>"
    }

    /// 고친 문서. 고칠 것이 없으면 nil.
    private func corrected(_ xml: String) -> String? {
        WordDirectionMarkup.removingDisabledBidi(from: Data(xml.utf8)).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test("꺼 둔 w:bidi 를 없앤다", arguments: [
        "<w:bidi w:val=\"0\"/>", "<w:bidi w:val=\"false\"/>", "<w:bidi w:val=\"off\"/>", "<w:bidi w:val='0' />",
        "<w:bidi\n w:val = \"0\"/>", "<w:bidi w:val=\"&#48;\"/>", "<w:bidi w:val=\"0\"></w:bidi>", "<w:bidi w:val=\"0\"> </w:bidi>",
    ])
    func removesDisabledElement(_ element: String) {
        let style = "<w:pStyle w:val=\"a\"/>", alignment = "<w:jc w:val=\"right\"/>"
        #expect(corrected(document(paragraph(style + element + alignment))) == document(paragraph(style + alignment)))
    }

    @Test("켜 둔 w:bidi 는 그대로 둔다", arguments: [
        "<w:bidi/>", "<w:bidi w:val=\"1\"/>", "<w:bidi w:val=\"true\"/>", "<w:bidi w:val=\"on\"/>", "<w:bidi></w:bidi>", "<w:bidi w:val=\"1\"></w:bidi>",
    ])
    func keepsEnabledElement(_ element: String) {
        #expect(corrected(document(paragraph(element))) == nil)
    }

    @Test("섞여 있으면 꺼 둔 것만 없애고 나머지는 한 글자도 바꾸지 않는다")
    func removesOnlyDisabledOnes() {
        let on = paragraph("<w:bidi w:val=\"1\"/>", "שלום") + paragraph("<w:bidi></w:bidi>", "سلام")
        let rest = "<!-- <w:bidi w:val=\"0\"/> --><w:tbl><w:tblPr><w:bidiVisual w:val=\"0\"/></w:tblPr></w:tbl>"
        func body(_ off: String) -> String {
            document(paragraph(off, "한글 &amp; <![CDATA[<w:bidi w:val=\"0\"/>]]>") + on + rest + paragraph(off))
        }
        #expect(corrected(body("<w:bidi w:val=\"0\"/>")) == body(""))
    }

    @Test("비슷한 이름의 요소와 속성은 건드리지 않는다", arguments: [
        "<w:rPr><w:rtl w:val=\"0\"/><w:lang w:bidi=\"0\"/></w:rPr>", "<w:bidiVisual w:val=\"0\"/>", "<w:rtlGutter w:val=\"0\"/>",
    ])
    func keepsSimilarNames(_ properties: String) {
        #expect(corrected(document(paragraph(properties))) == nil)
    }

    /// AppKit 은 문단 속성 안에 든 구역 속성의 `w:bidi` 도 그 문단의 것으로 읽는다
    @Test("구역 속성의 꺼 둔 w:bidi 도 없앤다")
    func removesDisabledElementInSectionProperties() {
        let section = document(paragraph("<w:sectPr><w:bidi w:val=\"0\"/><w:cols/></w:sectPr>"))
        #expect(corrected(section) == document(paragraph("<w:sectPr><w:cols/></w:sectPr>")))
    }

    @Test("접두어가 달라도 알아본다")
    func matchesAnyPrefix() {
        let xml = "<x:document xmlns:x=\"urn:w\"><x:pPr><x:bidi x:val=\"0\"/></x:pPr></x:document>"
        #expect(corrected(xml) == "<x:document xmlns:x=\"urn:w\"><x:pPr></x:pPr></x:document>")
    }

    @Test("여닫는 태그 사이에 다른 요소가 있으면 (잘못된 문서) 글을 잃지 않게 그대로 둔다", arguments: [
        "<w:bidi w:val=\"0\"><w:r><w:t>글</w:t></w:r></w:bidi>", "<w:bidi w:val=\"0\"><w:p/><w:bidi></w:bidi></w:bidi>",
    ])
    func keepsContentInsideElement(_ content: String) {
        #expect(corrected(document(content)) == nil)
    }

    @Test("끝이 잘린 XML 은 고치지 않는다", arguments: ["<w:p", "<!-- ", "<w:bidi w:val=\"0"])
    func leavesBrokenDocument(_ tail: String) {
        #expect(corrected("<w:document><w:bidi w:val=\"0\"/>\(tail)") == nil)
        #expect(corrected("") == nil)
    }
}
