import Foundation
import Testing
@testable import ToktokCore

/// 문서가 담지 않고 가리키기만 하는 그림을 세는 순수 로직 (RTF·HTML·DOCX·DOC)
@Suite("문서 밖 그림: RTF")
struct LinkedRTFPictureTests {
    private static let stored = "{\\pict\\pngblip 89504e47}"
    private static let field = "{\\field{\\*\\fldinst INCLUDEPICTURE \"file:///a.png\" \\\\d}{\\fldrslt }}"

    private func count(_ body: String) -> Int { LinkedPictures.count(inRTF: Data("{\\rtf1 \(body)}".utf8)) }

    @Test func countsFieldsWithoutAStoredPicture() {
        #expect(count("앞 \(Self.field) 뒤 \(Self.field)") == 2)
        #expect(count("{\\field{\\*\\fldinst INCLUDEPICTURE a}{\\fldrslt old}}") == 1)
        #expect(count("{\\field{\\*\\fldinst {INCLUDEPICTURE \"a\"}}{\\fldrslt {\(Self.stored)}}}\(Self.field)") == 1)
        // 데이터가 없는 \pict 는 그림이 아니다
        #expect(count("{\\field{\\*\\fldinst INCLUDEPICTURE a}{\\fldrslt {\\pict\\pngblip }}}") == 1)
        #expect(count("{\\field{\\*\\fldinst INCLUDEPICTURE a}{\\fldrslt {\\pict\\pngblip\\bin3 }}}}}") == 0)
    }

    /// 웹에서 붙여 넣은 그림은 필드가 여러 겹이다: 그림은 하나뿐이다
    @Test func countsNestedFieldsOnce() {
        #expect(count("{\\field{\\*\\fldinst INCLUDEPICTURE a}{\\fldrslt {\\field{\\*\\fldinst INCLUDEPICTURE a}{\\fldrslt \(Self.stored)}}}}") == 0)
        #expect(count("{\\field{\\*\\fldinst INCLUDEPICTURE a}{\\fldrslt \(Self.field)}}") == 1)
    }

    @Test(arguments: [
        "{\\field{\\b\\fldinst INCLUDEPICTURE \"a\"}{\\fldrslt }}",
        "{\\field\\fldinst INCLUDEPICTURE \"a\"}",
        "{\\*\\fldinst INCLUDEPICTURE \"a\"}{\\fldrslt }",
        "{\\header {\\field{\\*\\fldinst INCLUDEPICTURE \"a\"}{\\fldrslt }}}",
        "{\\field\\fldedit{\\*\\fldinst { {\\b includePICTURE}  \\\\d \"a\" \\\\* MERGEFORMATINET }}{\\fldrslt }}",
        "{\\field{\\*\\fldinst INCLUDE\r\nPICT\\'55RE \"a\"}{\\fldrslt }}",
        "{\\bin3 }}}{\\field{\\*\\fldinst INCLUDEPICTURE \"a\"}{\\fldrslt }}",
        "{\\*\\x\\bin99999999999 }{\\field{\\*\\fldinst INCLUDEPICTURE \"a\"}{\\fldrslt }}",
        "{\\*\\x\\bin2147483648 }{\\field{\\*\\fldinst INCLUDEPICTURE \"a\"}{\\fldrslt }}",
    ])
    func readsEveryWayOfWritingTheField(body: String) {
        #expect(count(body) == 1)
    }

    @Test(arguments: [
        "INCLUDEPICTURE \"a\"", "{\\field{\\*\\fldinst HYPERLINK \"http://a/includepicture\"}{\\fldrslt INCLUDEPICTURE}}",
        "{\\field{\\*\\fldinst PAGE}{\\fldrslt 1}}", stored,
    ])
    func ignoresOtherFieldsAndText(body: String) {
        #expect(count(body) == 0)
    }

    @Test func survivesBrokenDocuments() {
        #expect(LinkedPictures.count(inRTF: Data()) == 0)
        let whole = "}}{\\rtf1 {\\field{\\*\\fldinst INCLUDEPICTURE \\'4 \\u \\bin5 \"a\"}{\\fldrslt }}}"
        for length in 0..<whole.utf8.count { _ = LinkedPictures.count(inRTF: Data(whole.utf8.prefix(length))) }
    }

    /// 깊이 겹친 묶음에서도 오래 걸리지 않는다 (깊이의 제곱으로 늘면 몇 분이 된다)
    @Test(.timeLimit(.minutes(1))) func deepNestingStaysFast() {
        let depth = 200_000
        #expect(count(String(repeating: "{\\pict 0", count: depth) + Self.field) == 1)
        #expect(count(String(repeating: "{\\field", count: depth) + String(repeating: "{\\fldinst INCLUDEPICTURE}", count: depth)) == 1)
    }
}

@Suite("문서 밖 그림: HTML")
struct LinkedHTMLPictureTests {
    @Test func countsPicturesThatAreNotInline() {
        func count(_ html: String) -> Int { LinkedPictures.count(inHTML: Data(html.utf8)) }
        #expect(count("<p><img src=\"file:///a.png\"><IMG alt='x' SRC = http://a/b.png><img\nsrc='c.png'/></p>") == 3)
        #expect(count("<img src=\"data:image/png;base64,AAAA\"><img src='cid:1'><img src=\"\"><img alt=\"a\"><imgx src=\"a\"><p src=\"a\">") == 0)
        #expect(count("<img data-src=\"a\"><img") == 0)
        // 메일 형식(MHT)은 `=` 를 `=3D` 로 적는다
        #expect(count("<img src=3D\"cid:1\"><img src=3D\"http://a/b.png\">") == 1)
    }

    /// 닫히지 않은 태그나 긴 빈칸이 이어져도 길이의 제곱으로 느려지지 않는다
    @Test(.timeLimit(.minutes(1)), arguments: ["<img ", "<img src=data:", " src=", "<img src= ", "<img src=\" "])
    func brokenTagsStayFast(piece: String) {
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            _ = LinkedPictures.count(inHTML: Data(String(repeating: piece, count: 20_000).utf8))
            _ = LinkedPictures.count(inHTML: Data(("<img src=" + String(repeating: " ", count: 100_000) + piece).utf8))
        }
        #expect(elapsed < .seconds(2), "\(piece) \(elapsed)")
    }
}

@Suite("문서 밖 그림: Word")
struct LinkedWordPictureTests {
    private func count(_ body: String) -> Int {
        LinkedPictures.count(inWordPart: Data("<w:document>\(body)</w:document>".utf8), outside: ["out", "out2"])
    }

    @Test func countsPicturesTheDocumentDoesNotHold() {
        #expect(count("<a:blip r:link=\"out\"/><a:blip r:embed=\"in\"/><v:imagedata r:id=\"out2\" o:title=\"\"/>") == 2)
        #expect(count("<a:blip r:embed=\"out\"></a:blip><v:fill r:id=\"out\" type=\"frame\"/>") == 2)
        #expect(count("<w:hyperlink r:id=\"web\"><w:t>out</w:t></w:hyperlink>") == 0)
    }

    @Test func storedCopiesAreNotMissing() {
        #expect(count("<a:blip r:embed=\"in\" r:link=\"out\"/><v:imagedata r:id=\"in\" r:href=\"out\"/>") == 0)
        // PNG 를 담고 SVG 만 밖을 가리킨다
        #expect(count("<a:blip r:embed=\"in\"><a:extLst><asvg:svgBlip r:link=\"out\"/></a:extLst></a:blip>") == 0)
    }

    /// Word 는 같은 그림을 `mc:Choice` 와 `mc:Fallback` 에 두 번 적는다
    @Test func countsAlternatesOnce() {
        let twice = "<mc:AlternateContent><mc:Choice><a:blip r:link=\"out\"></a:blip></mc:Choice><mc:Fallback><w:pict><v:imagedata r:id=\"out\"/></w:pict></mc:Fallback></mc:AlternateContent>"
        #expect(count(twice + twice) == 2)
    }

    @Test func legacyWordKeepsNoCopyOnlyWithTheSwitch() {
        func document(_ instructions: [String], _ encoding: String.Encoding) -> Data {
            Data([0xD0, 0xCF, 0x11, 0xE0]) + instructions.map { "\u{13} \($0)\u{14}\u{1}\u{15}" }.joined(separator: "글".canBeConverted(to: encoding) ? "글" : " ").data(using: encoding)!
        }
        for encoding in [String.Encoding.utf16LittleEndian, .windowsCP1252] {
            #expect(LinkedPictures.count(inLegacyWord: document([
                "INCLUDEPICTURE  \"file:///a.png\" \\d", "INCLUDEPICTURE \"b.png\" \\* MERGEFORMAT \\D ", "includepicture c:\\\\docs\\\\c.png \\d",
            ], encoding)) == 3)
            #expect(LinkedPictures.count(inLegacyWord: document([
                "INCLUDEPICTURE \"http://a/b.png\" \\* MERGEFORMATINET", "INCLUDEPICTURE \"c:\\\\docs\\\\d.png\"", "INCLUDEPICTURE c:\\\\d\\\\d.png", "INCLUDETEXT \"a\" \\d", "HYPERLINK \"a\"",
            ], encoding)) == 0)
        }
        #expect(LinkedPictures.count(inLegacyWord: Data("INCLUDEPICTURE \\d".utf8)) == 1)
        #expect(LinkedPictures.count(inLegacyWord: Data()) == 0)
    }
}
