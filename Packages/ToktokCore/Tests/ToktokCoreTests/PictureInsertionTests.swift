import Foundation
import Testing
@testable import ToktokCore

@Suite("결과 문서에 그림 넣기")
struct PictureInsertionTests {
    private let marker = PictureMarker(token: "TKPICTEST")
    private let png = PictureFile(data: Data([0x89, 0x50, 0x4E, 0x47]), format: .png, width: 120, height: 80, pixelWidth: 240, pixelHeight: 160)
    private let jpeg = PictureFile(data: Data([0xFF, 0xD8, 0xFF]), format: .jpeg, width: 60, height: 30, pixelWidth: 60, pixelHeight: 30)

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    private func isWellFormed(_ xml: String) -> Bool { XMLParser(data: Data(xml.utf8)).parse() }

    // MARK: - 표식 바꾸기

    @Test func markersBecomePicturesOnceAndNeverRemain() {
        let source = "가\(marker.text(0))나 \(marker.text(1).lowercased()) \(marker.text(0)) \(marker.text(7)) 끝"
        let result = PictureInsertion.html(Data(source.utf8), marker: marker, files: [png, nil])
        let html = text(result.data)
        #expect(html.components(separatedBy: "<img ").count == 2, "같은 표식이 또 나오면 그림은 하나만")
        #expect(html.hasPrefix("가<img ") && html.hasSuffix(" 끝"))
        #expect(!html.localizedCaseInsensitiveContains("TKPICTEST"))
        #expect(result.placed == 1)
    }

    @Test func textOutsideUTF8IsKeptByteForByte() {
        let source = Data([0x7B, 0xE9, 0x20]) + Data(marker.text(0).utf8) + Data([0xFF, 0x7D])
        let result = PictureInsertion.rtf(source, marker: marker, files: [nil])
        #expect(result.data == Data([0x7B, 0xE9, 0x20, 0xFF, 0x7D]) && result.placed == 0)
    }

    // MARK: - HTML

    @Test func htmlPicturesAreSelfContained() {
        let html = text(PictureInsertion.html(Data("<p>\(marker.text(0))</p>".utf8), marker: marker, files: [png]).data)
        #expect(html == "<p><img src=\"data:image/png;base64,iVBORw==\" alt=\"\" width=\"120\" height=\"80\" style=\"max-width: 95vw; height: auto; aspect-ratio: 120.0 / 80.0\"></p>")

        var half = jpeg
        half.relativeWidth = 0.5
        let relative = text(PictureInsertion.html(Data(marker.text(0).utf8), marker: marker, files: [half]).data)
        #expect(relative.contains("data:image/jpeg;") && relative.contains(" width=\"50.0%\" style="))
    }

    // MARK: - RTF

    @Test func rtfPicturesReadBackWithTheirSize() throws {
        let source = "{\\rtf1\\ansi\\paperw11906\\margl720\\margr720 \\f0 \(marker.text(0)) x}"
        let result = PictureInsertion.rtf(Data(source.utf8), marker: marker, files: [png])
        #expect(text(result.data).contains("{\\pict\\pngblip\\picw240\\pich160\\picwgoal2400\\pichgoal1600\n89504e47}"))
        let read = try #require(RTFPictureMarkup.extract(from: result.data))
        #expect(read.pictures == [EmbeddedPicture(source: .data(png.data), width: 120, height: 80)])
        #expect(text(PictureInsertion.rtf(Data(marker.text(0).utf8), marker: marker, files: [jpeg]).data).contains("\\jpegblip"))
    }

    @Test func rtfPicturesFitThePage() {
        var wide = png
        (wide.width, wide.height) = (900, 300)
        // 글이 놓이는 너비 (11906 - 1440) / 20 = 523.3pt
        let narrow = text(PictureInsertion.rtf(Data("{\\rtf1\\paperw11906\\margl720\\margr720 \(marker.text(0))}".utf8), marker: marker, files: [wide]).data)
        #expect(narrow.contains("\\picwgoal10466\\pichgoal3489\n"))
        // 적힌 것이 없으면 RTF 의 기본값 (Letter, 좌우 1800)
        let plain = text(PictureInsertion.rtf(Data("{\\rtf1 \(marker.text(0))}".utf8), marker: marker, files: [wide]).data)
        #expect(plain.contains("\\picwgoal8640\\pichgoal2880\n"))
        wide.relativeWidth = 0.5
        let half = text(PictureInsertion.rtf(Data("{\\rtf1 \(marker.text(0))}".utf8), marker: marker, files: [wide]).data)
        #expect(half.contains("\\picwgoal4320\\pichgoal1440\n"), "너비 비율은 글이 놓이는 너비에 대한 것이다")
    }

    /// textutil 은 칸 너비를 똑같이 나눠 적는다. 칸보다 넓은 그림은 잘려 보인다.
    @Test func rtfPicturesFitTheirTableCell() {
        var wide = png
        (wide.width, wide.height) = (400, 200)
        func row(_ cells: String) -> String { "\\itap1\\trowd \\trgaph108\\trleft-108 \(cells)" }
        func cell(_ index: Int) -> String { "\\pard\\intbl\\itap1\\pardeftab720 \(marker.text(index))\\cell \n" }
        let plain = row("\\cellx2880 \\cellx5760 \\cellx8640 ") + "\\pard\\intbl\\itap1 a\\cell " + cell(0) + cell(1) + "\\row "
        // 합친 칸은 `\\clmrg` 칸까지 이어진다
        let merged = row("\\clmgf \\cellx2880 \\clmrg \\cellx5760 \\cellx8640 ") + cell(2) + "\\pard\\intbl\\itap1\\cell " + cell(3) + "\\row "
        let nested = row("\\cellx4320 \\cellx8640 ") + "\\pard\\intbl\\itap1 x\\\n\\itap2\\trowd \\trgaph108\\trleft-108 \\cellx2160 \\cellx8640 "
            + "\\pard\\intbl\\itap2 \(marker.text(4))\\nestcell \\lastrow\\nestrow \\pard\\intbl\\itap1 \(marker.text(5))\\cell \\row "
        let rtf = "{\\rtf1 \(plain)\(merged)\(nested)\\pard \(marker.text(6))}"
        let result = text(PictureInsertion.rtf(Data(rtf.utf8), marker: marker, files: Array(repeating: wide, count: 7)).data)
        let widths = result.matches(of: /picwgoal(\d+)/).map { Int($0.1)! }
        #expect(widths == [2_664, 2_664, 5_652, 2_664, 2_052, 4_212, 8_000])
    }

    /// 문단의 들여쓰기만큼 좁아지고, 너비가 정해진 표(`\\trwWidth`)는 `\\cellx` 보다 좁게 그려진다
    @Test func rtfPicturesFitIndentedParagraphsAndNarrowTables() {
        var wide = png
        (wide.width, wide.height) = (400, 200)
        func table(_ row: String, _ paragraph: String, _ index: Int) -> String {
            "\\itap1\\trowd \\trgaph108\\trleft-108 \(row)\\cellx4320 \\cellx8640 \\pard\\intbl\\itap1\(paragraph) \(marker.text(index))\\cell \\row "
        }
        let rtf = "{\\rtf1 " + table("", "\\li720\\fi-720", 0) + table("", "\\li720\\ri200\\fi100", 1) + table("\\trwWidth4374\\trftsWidth3 ", "", 2)
            + table("\\trwWidth4374\\trftsWidth2 ", "", 3) + table("\\trwWidth9999\\trftsWidth3 ", "", 4) + table("", "\\li9000", 5) + "}"
        let result = text(PictureInsertion.rtf(Data(rtf.utf8), marker: marker, files: Array(repeating: wide, count: 6)).data)
        let widths = result.matches(of: /picwgoal(\d+)/).map { Int($0.1)! }
        // 칸은 4320 + 108 - 216
        #expect(widths == [3_492, 3_192, 1_998, 4_212, 4_212, 240])
    }

    /// 잘못된 문서의 터무니없는 숫자로 죽지 않는다
    @Test(arguments: ["\\li200\\ri9223372036854775807\\fi9223372036854775807", "\\li-9223372036854775808\\sl-9223372036854775808", "\\li99999999999999999999"])
    func hugeRTFNumbersAreHarmless(_ paragraph: String) {
        let huge = "9223372036854775807"
        for row in ["\\trgaph\(huge)\\trleft-\(huge) \\cellx4320", "\\trgaph108\\trleft-\(huge) \\trwWidth\(huge)\\trftsWidth3 \\cellx\(huge)", "\\trgaph108\\trleft-108 \\cellx-\(huge)"] {
            let rtf = "{\\rtf1 \\itap1\\trowd \(row) \\pard\\intbl\\itap1\(paragraph) \(marker.text(0))\\cell \\row}"
            #expect(PictureInsertion.rtf(Data(rtf.utf8), marker: marker, files: [png]).placed == 1)
        }
    }

    @Test(arguments: [1e30, .infinity, .nan]) func hugePictureSizesAreHarmless(_ size: Double) {
        var huge = png
        (huge.width, huge.height) = (size, size)
        let source = Data("<w:p><w:r><w:t>\(marker.text(0))</w:t></w:r></w:p>".utf8)
        #expect(PictureInsertion.html(source, marker: marker, files: [huge]).placed == 1)
        #expect(PictureInsertion.rtf(source, marker: marker, files: [huge]).placed == 1)
        #expect(PictureInsertion.word(source, marker: marker, files: [huge]).placed == 1)
        #expect(PictureInsertion.openDocument(source, styles: nil, marker: marker, files: [huge]).placed == 1)
    }

    /// textutil 은 DOCX 의 합친 칸을 `\\clmrg` 만으로 적는데, LibreOffice 는 `\\clmgf` 가 없으면 합치지 않는다
    @Test func rtfMergedCellsWithPicturesAreMarked() {
        func row(_ cells: String, _ body: String) -> String { "\\itap1\\trowd \\trgaph108\\trleft-108 \(cells)\\pard\\intbl\\itap1 \(body)\\cell \\row " }
        let unmarked = "\\gaph\\cellx2880 \\clmrg \\cellx5760 ", marked = "\\clmgf \\cellx2880 \\clmrg \\cellx5760 "
        let rtf = "{\\rtf1 " + row(unmarked, marker.text(0) + marker.text(1)) + row(unmarked, "글") + row(marked, marker.text(2)) + row("\\cellx2880 \\cellx5760 ", marker.text(3)) + "}"
        let result = text(PictureInsertion.rtf(Data(rtf.utf8), marker: marker, files: Array(repeating: png, count: 4)).data)
        let rows = result.components(separatedBy: "\\trowd").dropFirst().map { $0.prefix { $0 != "{" }.components(separatedBy: "\\pard")[0] }
        #expect(rows.map { $0.components(separatedBy: "\\clmgf").count - 1 } == [1, 0, 1, 0], "\(rows)")
        #expect(rows[0].contains("\\gaph\\clmgf \\cellx2880 \\clmrg \\cellx5760"))
    }

    /// 고정 줄 높이(`\\sl-N`)에서는 그림이 한 줄 높이로 잘린다. `\\slN` 은 최소 높이다. 그림이 없는 문단은 그대로 둔다.
    @Test func rtfPicturesAreNotCutByFixedLineHeights() {
        let rtf = "{\\rtf1 \\pard\\sl-280\\slmult0 \\\\pard\\sl-1 A\\par \\pard\\sl-340\\slmult0 \(marker.text(0)) \(marker.text(1))\\par B\\\nC\(marker.text(2))\\\n"
            + "\(marker.text(3))\\\nD\\\n\\pard\\sl-360 E\(marker.text(4))\\\n\\pard\\sl-380 \(marker.text(5))\\cell \\pard F}"
        let result = text(PictureInsertion.rtf(Data(rtf.utf8), marker: marker, files: [png, png, png, png, nil, png]).data)
            .replacing(/\{\\pict[^}]*\}/, with: "그림")
        let expected = "{\\rtf1 \\pard\\sl-280\\slmult0 \\\\pard\\sl-1 A\\par \\pard\\sl-340\\sl340 \\slmult0 그림 그림\\par \\sl-340 B\\\n\\sl340 C그림\\\n"
            + "\\sl-340 \\sl340 그림\\\n\\sl-340 D\\\n\\pard\\sl-360 E\\\n\\pard\\sl-380 \\sl380 그림\\cell \\pard F}"
        #expect(result == expected)
    }

    /// 표 칸 안의 비율은 칸 너비에 대한 것이다. 칸 너비를 모르면 (HTML, 표가 풀리는 DOCX) 적힌 크기로 놓는다.
    @Test func sharesInTableCellsAreOfTheCell() throws {
        var half = png
        (half.relativeWidth, half.isInTableCell) = (0.5, true)
        let rtf = "{\\rtf1 \\itap1\\trowd \\trgaph108\\trleft-108 \\cellx4320 \\cellx8640 \\pard\\intbl\\itap1 \(marker.text(0))\\cell \\row}"
        #expect(text(PictureInsertion.rtf(Data(rtf.utf8), marker: marker, files: [half]).data).contains("\\picwgoal2106\\pichgoal1404\n"))
        #expect(text(PictureInsertion.html(Data(marker.text(0).utf8), marker: marker, files: [half]).data).contains(" width=\"120\" height=\"80\" "))
        let word = PictureInsertion.word(Data("<w:p><w:r><w:t>\(marker.text(0))</w:t></w:r></w:p>".utf8), marker: marker, files: [half])
        #expect(text(word.data).contains("<wp:extent cx=\"1524000\" cy=\"1016000\"/>"))
    }

    // MARK: - DOCX

    private let wordNamespaces = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\""

    @Test func wordPicturesReadBackInTheirRun() throws {
        let document = "<w:document \(wordNamespaces)><w:body><w:p><w:r><w:t xml:space=\"preserve\">앞 \(marker.text(0)) 뒤 \(marker.text(1))</w:t></w:r></w:p>"
            + "<w:sectPr><w:pgSz w:w=\"12240\" w:h=\"15840\"/><w:pgMar w:top=\"1440\" w:right=\"1800\" w:bottom=\"1440\" w:left=\"1800\"/></w:sectPr></w:body></w:document>"
        let result = PictureInsertion.word(Data(document.utf8), marker: marker, files: [png, jpeg])
        let xml = text(result.data)
        #expect(isWellFormed(xml) && result.placed == 2)
        #expect(result.media.map(\.name) == ["picture1.png", "picture2.jpeg"])
        #expect(result.media.map(\.data) == [png.data, jpeg.data])
        let read = try #require(WordPictureMarkup.extract(from: result.data))
        #expect(read.pictures.map(\.width) == [120, 60] && read.pictures.map(\.height) == [80, 30])
        #expect(read.pictures.map(\.source) == result.media.map { .references([$0.id]) })
        // 그림 번호가 겹치면 Word 가 문서가 상했다고 한다
        #expect(xml.contains("<wp:docPr id=\"1\"") && xml.contains("<wp:docPr id=\"2\""))
    }

    /// pandoc 은 그림과 한 묶음(w:r)에 든 글을 버린다. 글의 서식은 그림 뒤에도 이어진다.
    @Test func wordPicturesHaveTheirOwnRun() {
        let document = "<w:p><w:pPr><w:rPr><w:i/></w:rPr></w:pPr><w:r><w:rPr><w:b/></w:rPr><w:t>앞\(marker.text(0))가운데\(marker.text(1))뒤</w:t></w:r><w:r><w:t>\(marker.text(2))끝</w:t></w:r></w:p>"
        let xml = text(PictureInsertion.word(Data(document.utf8), marker: marker, files: [png, jpeg, png]).data)
        let bold = "<w:r><w:rPr><w:b/></w:rPr><w:t xml:space=\"preserve\">"
        let simple = xml.replacing(/<w:drawing>.*?<\/w:drawing>/, with: "[그림]")
        #expect(simple == "<w:p><w:pPr><w:rPr><w:i/></w:rPr></w:pPr><w:r><w:rPr><w:b/></w:rPr><w:t>앞</w:t></w:r><w:r>[그림]</w:r>\(bold)가운데</w:t></w:r>"
            + "<w:r>[그림]</w:r>\(bold)뒤</w:t></w:r><w:r><w:t></w:t></w:r><w:r>[그림]</w:r><w:r><w:t xml:space=\"preserve\">끝</w:t></w:r></w:p>")
    }

    @Test func samePictureIsStoredOnce() {
        let document = "<w:p><w:r><w:t>\(marker.text(0))\(marker.text(1))\(marker.text(2))</w:t></w:r></w:p>"
        let result = PictureInsertion.word(Data(document.utf8), marker: marker, files: [png, jpeg, png])
        #expect(result.media.count == 2 && result.placed == 3)
        #expect(text(result.data).components(separatedBy: "r:embed=\"\(result.media[0].id)\"").count == 3)
    }

    @Test func wordPicturesFitThePage() throws {
        var tall = png
        (tall.width, tall.height) = (500, 1_000)
        let document = "<w:document \(wordNamespaces)><w:p><w:r><w:t>\(marker.text(0))</w:t></w:r></w:p>"
            + "<w:sectPr><w:pgSz w:h=\"15840\" w:w=\"12240\"/><w:pgMar w:top=\"1440\" w:right=\"1800\" w:bottom=\"1440\" w:left=\"1800\"/></w:sectPr></w:document>"
        let result = PictureInsertion.word(Data(document.utf8), marker: marker, files: [tall])
        let picture = try #require(WordPictureMarkup.extract(from: result.data)?.pictures.first)
        // 글이 놓이는 높이 648pt 의 95%
        #expect(abs((picture.height ?? 0) - 615.6) < 0.1 && abs((picture.width ?? 0) - 307.8) < 0.1)
    }

    @Test func wordPackageKnowsItsPictures() {
        let media = [PictureInsertion.Media(id: "tkpic1", name: "picture1.png", format: .png, data: png.data), .init(id: "tkpic2", name: "picture2.jpeg", format: .jpeg, data: jpeg.data)]
        let types = text(PictureInsertion.wordContentTypes(
            Data("<?xml version=\"1.0\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"PNG\" ContentType=\"image/png\"/></Types>".utf8),
            adding: media
        ))
        #expect(isWellFormed(types))
        #expect(types.components(separatedBy: "image/png").count == 2, "이미 있는 형식은 다시 적지 않는다")
        #expect(types.contains("<Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/>"))

        let relationships = text(PictureInsertion.wordRelationships(
            Data("<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"t\" Target=\"theme.xml\"/></Relationships>".utf8),
            adding: media
        ))
        #expect(isWellFormed(relationships))
        #expect(relationships.contains("Id=\"rId1\"") && relationships.contains("Id=\"tkpic2\"") && relationships.contains("Target=\"media/picture2.jpeg\""))
        // 관계가 하나도 없는 문서
        #expect(text(PictureInsertion.wordRelationships(Data("<Relationships xmlns=\"x\"/>".utf8), adding: media)).contains("tkpic1"))
        #expect(isWellFormed(text(PictureInsertion.wordRelationships(Data("<Relationships xmlns=\"x\"/>".utf8), adding: media))))
    }

    // MARK: - ODT

    @Test func openDocumentPicturesReadBack() throws {
        let namespaces = "xmlns:office=\"o\" xmlns:text=\"t\" xmlns:draw=\"d\" xmlns:svg=\"s\" xmlns:xlink=\"http://www.w3.org/1999/xlink\""
        let content = "<office:document-content \(namespaces)><text:p>앞<text:span>\(marker.text(0))</text:span></text:p></office:document-content>"
        let styles = "<style:page-layout-properties fo:page-width=\"8.5in\" fo:page-height=\"11.0in\" fo:margin-top=\"0.5in\" fo:margin-bottom=\"0.5in\" fo:margin-left=\"1.0in\" fo:margin-right=\"1.0in\"/>"
        let result = PictureInsertion.openDocument(Data(content.utf8), styles: Data(styles.utf8), marker: marker, files: [png])
        #expect(isWellFormed(text(result.data)))
        let read = try #require(OpenDocumentPictureMarkup.extract(from: result.data))
        #expect(read.pictures == [EmbeddedPicture(source: .references(["Pictures/picture1.png"]), width: 120, height: 80)])

        var wide = png
        (wide.width, wide.height) = (936, 100)
        let fitted = PictureInsertion.openDocument(Data(content.utf8), styles: Data(styles.utf8), marker: marker, files: [wide])
        #expect(try #require(OpenDocumentPictureMarkup.extract(from: fitted.data)).pictures.first?.width == 468)

        let manifest = text(PictureInsertion.openDocumentManifest(
            Data("<manifest:manifest xmlns:manifest=\"m\">\n <manifest:file-entry manifest:full-path=\"/\"/>\n</manifest:manifest>".utf8), adding: result.media
        ))
        #expect(isWellFormed(manifest))
        #expect(manifest.contains("manifest:full-path=\"Pictures/picture1.png\"") && manifest.contains("manifest:media-type=\"image/png\""))
    }

    @Test func openDocumentPicturesFitTheirTableCell() throws {
        var wide = png
        (wide.width, wide.height) = (400, 200)
        func cell(_ body: String) -> String { "<table:table-cell>\(body)</table:table-cell>" }
        func paragraph(_ index: Int) -> String { "<text:p>\(marker.text(index))</text:p>" }
        let inner = "<table:table><table:table-column/><table:table-column/><table:table-row>\(cell(paragraph(1)))\(cell("<text:p/>"))</table:table-row></table:table>"
        let table = "<table:table><table:table-column table:number-columns-repeated=\"2\"/><table:table-row>\(cell(paragraph(0)))\(cell(inner + paragraph(2)))</table:table-row></table:table>"
        let content = "<office:text>\(table)\(paragraph(3))</office:text>"
        let result = PictureInsertion.openDocument(Data(content.utf8), styles: nil, marker: marker, files: Array(repeating: wide, count: 4))
        let widths = text(result.data).matches(of: /svg:width="([0-9.]+)pt"/).map { Double($0.1)! }
        // 432 / 2 - 6, 210 / 2 - 6
        #expect(widths == [210, 99, 210, 400])
    }

    @Test func openDocumentPicturesFitIndentedParagraphs() {
        var wide = png
        (wide.width, wide.height) = (400, 200)
        func style(_ name: String, _ indent: String) -> String {
            "<style:style style:name=\"\(name)\"><style:paragraph-properties \(indent)/></style:style>"
        }
        let styles = style("P1", "fo:margin-left=\"0.5in\" fo:margin-right=\"10pt\" fo:text-indent=\"5pt\"") + style("P2", "fo:margin-left=\"1in\" fo:text-indent=\"-1in\"")
        func paragraph(_ name: String, _ index: Int) -> String { "<text:p text:style-name=\"\(name)\">\(marker.text(index))</text:p>" }
        let table = "<table:table><table:table-column table:number-columns-repeated=\"2\"/><table:table-row><table:table-cell>"
            + paragraph("P1", 0) + paragraph("P2", 1) + paragraph("P3", 2) + "</table:table-cell></table:table-row></table:table>"
        let content = Data("<a>\(styles)\(table)\(paragraph("P1", 3))</a>".utf8)
        let result = PictureInsertion.openDocument(content, styles: nil, marker: marker, files: Array(repeating: wide, count: 4))
        let widths = text(result.data).matches(of: /svg:width="([0-9.]+)pt"/).map { Double($0.1)! }
        #expect(widths == [159, 138, 210, 400])
    }

    /// 목록은 문단의 들여쓰기에 단계별 들여쓰기를 더한다
    @Test func openDocumentPicturesFitListItems() {
        var wide = png
        (wide.width, wide.height) = (400, 200)
        func level(_ number: Int, _ before: String) -> String {
            "<text:list-level-style-bullet text:level=\"\(number)\"><style:list-level-properties text:space-before=\"\(before)\" text:min-label-width=\"0.25in\"/></text:list-level-style-bullet>"
        }
        let styles = "<style:style style:name=\"P1\"><style:paragraph-properties fo:margin-left=\"0.5in\" fo:text-indent=\"-0.5in\"/></style:style>"
            + "<text:list-style style:name=\"L1\">\(level(1, "0.25in"))\(level(2, "0.50in"))</text:list-style>"
        func paragraph(_ index: Int) -> String { "<text:p text:style-name=\"P1\">\(marker.text(index))</text:p>" }
        let list = "<text:list text:style-name=\"L1\"><text:list-item>\(paragraph(0))<text:list><text:list-item>\(paragraph(1))</text:list-item></text:list></text:list-item></text:list>"
        let table = "<table:table><table:table-column table:number-columns-repeated=\"2\"/><table:table-row><table:table-cell>\(list)\(paragraph(2))</table:table-cell></table:table-row></table:table>"
        let result = PictureInsertion.openDocument(Data("<a>\(styles)\(table)</a>".utf8), styles: nil, marker: marker, files: Array(repeating: wide, count: 3))
        let widths = text(result.data).matches(of: /svg:width="([0-9.]+)pt"/).map { Double($0.1)! }
        // 칸은 210, 문단은 36, 목록은 36 과 54
        #expect(widths == [138, 120, 174])
    }

    /// 그림이 든 문단에만 새 스타일을 쓴다. 같은 스타일을 쓰는 다른 문단의 줄 간격은 그대로다.
    @Test func openDocumentPicturesAreNotCutByFixedLineHeights() {
        func style(_ name: String, _ height: String, _ attribute: String = "fo:line-height") -> String {
            "<style:style style:name=\"\(name)\" style:family=\"paragraph\"><style:paragraph-properties fo:margin-top=\"0in\" \(attribute)=\"\(height)\"/></style:style>"
        }
        func paragraph(_ name: String, _ body: String) -> String { "<text:p text:style-name=\"\(name)\">\(body)</text:p>" }
        let source = "<a>" + style("P1", "0.25in") + style("P2", "0.25in") + style("P3", "120%")
            + paragraph("P1", marker.text(0) + marker.text(1)) + paragraph("P1", "글") + paragraph("P1", marker.text(2)) + paragraph("P2", marker.text(3)) + paragraph("P3", marker.text(4)) + "</a>"
        let result = text(PictureInsertion.openDocument(Data(source.utf8), styles: nil, marker: marker, files: [png, png, png, nil, png]).data)
            .replacing(/<draw:frame.*?<\/draw:frame>/, with: "그림")
        let expected = "<a>" + style("P1", "0.25in") + style("P1tk", "0.25in", "style:line-height-at-least") + style("P2", "0.25in") + style("P3", "120%")
            + paragraph("P1tk", "그림그림") + paragraph("P1", "글") + paragraph("P1tk", "그림") + paragraph("P2", "") + paragraph("P3", "그림") + "</a>"
        #expect(result == expected)
    }
}
