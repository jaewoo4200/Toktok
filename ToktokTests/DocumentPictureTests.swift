import AppKit
import Foundation
import ImageIO
import PDFKit
import Testing
import ToktokCore
import UniformTypeIdentifiers
@testable import Toktok

/// 내장 렌더러가 DOCX·ODT·RTF 의 그림을 제자리에 넣는지. 견본 문서와 그림은 모두 여기서 임시 폴더에 만든다.
/// 그림은 색으로 구별한다: PDF 를 다시 그려 어느 색이 어디에 얼마나 크게 있는지 잰다.
@Suite("문서 속 그림 → PDF")
@MainActor
struct DocumentPictureTests {
    private enum Paint: CaseIterable {
        case red, green, blue
        var rgb: (UInt8, UInt8, UInt8) {
            switch self {
            case .red: return (220, 20, 20)
            case .green: return (20, 170, 20)
            case .blue: return (20, 20, 220)
            }
        }
    }

    // MARK: - 견본

    private func withDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    /// 칸마다 한 색인 그림 (`rows` 는 위에서부터)
    private func image(_ rows: [[Paint]], cell: Int = 20, type: UTType = .png) throws -> Data {
        let width = rows[0].count * cell, height = rows.count * cell
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        for (y, row) in rows.enumerated() {
            for (x, paint) in row.enumerated() {
                let (r, g, b) = paint.rgb
                context.setFillColor(CGColor(srgbRed: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, alpha: 1))
                context.fill(CGRect(x: x * cell, y: height - (y + 1) * cell, width: cell, height: cell))
            }
        }
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), [kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func drawing(_ id: String, _ width: Int, _ height: Int, crop: String = "", rotation: Int = 0, flip: String = "") -> String {
        "<w:r><w:drawing><wp:inline><wp:extent cx=\"\(width * 12_700)\" cy=\"\(height * 12_700)\"/><a:graphic><a:graphicData><pic:pic><pic:blipFill>"
            + "<a:blip r:embed=\"\(id)\"/>\(crop)</pic:blipFill><pic:spPr><a:xfrm rot=\"\(rotation * 60_000)\" \(flip)/></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>"
    }

    private func words(_ text: String) -> String { "<w:r><w:t xml:space=\"preserve\">\(text)</w:t></w:r>" }

    /// `media`: 관계 ID → 그림 (파일 이름은 ID.bin). `external`: 관계 ID → 문서 밖 주소
    private func docx(
        _ body: String, media: [String: Data], external: [String: String] = [:], extraPart: Data? = nil,
        encoding: String.Encoding = .utf8, in directory: URL
    ) throws -> URL {
        let namespaces = [
            "w": "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
            "r": OOXMLPackage.relationshipNamespace,
            "wp": "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing",
            "a": "http://schemas.openxmlformats.org/drawingml/2006/main",
            "pic": "http://schemas.openxmlformats.org/drawingml/2006/picture",
        ].map { "xmlns:\($0.key)=\"\($0.value)\"" }.joined(separator: " ")
        var relationships = "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for id in media.keys { relationships += "<Relationship Id=\"\(id)\" Type=\"\(OOXMLPackage.relationshipNamespace)/image\" Target=\"media/\(id).bin\"/>" }
        for (id, target) in external {
            relationships += "<Relationship Id=\"\(id)\" Type=\"\(OOXMLPackage.relationshipNamespace)/image\" Target=\"\(target)\" TargetMode=\"External\"/>"
        }
        var zip = ZipWriter()
        zip.addFile("[Content_Types].xml", data: Data("""
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="bin" ContentType="image/png"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>
        """.utf8))
        zip.addFile("_rels/.rels", data: OOXMLPackage.relationshipsXML([
            .init(id: "rId1", type: OOXMLPackage.officeDocumentType, target: "word/document.xml"),
        ]))
        let declaration = "<?xml version=\"1.0\" encoding=\"\(encoding == .utf16 ? "UTF-16" : "UTF-8")\" standalone=\"yes\"?>"
        zip.addFile("word/document.xml", data: try #require(
            "\(declaration)<w:document \(namespaces)><w:body>\(body)</w:body></w:document>".data(using: encoding)
        ))
        zip.addFile("word/_rels/document.xml.rels", data: Data((relationships + "</Relationships>").utf8))
        for (id, data) in media { zip.addFile("word/media/\(id).bin", data: data) }
        if let extraPart { zip.addFile("docProps/extra.bin", data: extraPart, compress: false) }
        let url = directory.appending(path: "문서.docx")
        try zip.archiveData().write(to: url)
        return url
    }

    private func odt(_ body: String, styles: String = "", media: [String: Data], in directory: URL) throws -> URL {
        let namespaces = [
            "office": "urn:oasis:names:tc:opendocument:xmlns:office:1.0", "text": "urn:oasis:names:tc:opendocument:xmlns:text:1.0",
            "table": "urn:oasis:names:tc:opendocument:xmlns:table:1.0", "draw": "urn:oasis:names:tc:opendocument:xmlns:drawing:1.0",
            "svg": "urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0", "xlink": "http://www.w3.org/1999/xlink",
            "style": "urn:oasis:names:tc:opendocument:xmlns:style:1.0", "fo": "urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0",
        ].map { "xmlns:\($0.key)=\"\($0.value)\"" }.joined(separator: " ")
        var zip = ZipWriter()
        zip.addFile("mimetype", data: Data("application/vnd.oasis.opendocument.text".utf8), compress: false)
        zip.addFile("META-INF/manifest.xml", data: Data("""
        <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"><manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.text"/><manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/></manifest:manifest>
        """.utf8))
        zip.addFile("content.xml", data: Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><office:document-content \(namespaces) office:version=\"1.2\"><office:automatic-styles>\(styles)</office:automatic-styles><office:body><office:text>\(body)</office:text></office:body></office:document-content>".utf8))
        for (name, data) in media { zip.addFile("Pictures/\(name)", data: data) }
        let url = directory.appending(path: "문서.odt")
        try zip.archiveData().write(to: url)
        return url
    }

    private nonisolated func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    // MARK: - 재기

    /// PDF 한 쪽에서 색마다 차지하는 자리 (포인트, 왼쪽 위 원점)
    private func paints(in url: URL, page index: Int = 0) throws -> [Paint: CGRect] {
        let page = try #require(PDFDocument(url: url)?.page(at: index))
        let bounds = page.bounds(for: .mediaBox)
        let width = Int(bounds.width), height = Int(bounds.height)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            page.draw(with: .mediaBox, to: context)
        }
        var found: [Paint: CGRect] = [:]
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                for paint in Paint.allCases {
                    let (r, g, b) = paint.rgb
                    guard abs(Int(pixels[offset]) - Int(r)) < 30, abs(Int(pixels[offset + 1]) - Int(g)) < 30,
                          abs(Int(pixels[offset + 2]) - Int(b)) < 30 else { continue }
                    found[paint] = (found[paint] ?? CGRect(x: x, y: y, width: 1, height: 1)).union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        return found
    }

    private func isClose(_ rect: CGRect?, width: Double, height: Double) -> Bool {
        guard let rect else { return false }
        return abs(rect.width - width) <= 2 && abs(rect.height - height) <= 2
    }

    private func render(_ url: URL) throws -> (text: String, note: String?, paints: [Paint: CGRect], pdf: Data) {
        let document = try DocumentPDFRenderer.load(url, pictures: DocumentPDFRenderer.preparePictures(url))
        let output = url.deletingPathExtension().appendingPathExtension("pdf")
        try DocumentPDFRenderer.render(document.text, to: output, title: "그림")
        return (document.text.string, document.pictureNote, try paints(in: output), try Data(contentsOf: output))
    }

    /// 빨강(120×80, 글 사이) → 초록(60×40, 표 칸) → 파랑(90×30, 끝)
    private func expectThreePictures(_ result: (text: String, note: String?, paints: [Paint: CGRect], pdf: Data), sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(result.note == nil, sourceLocation: sourceLocation)
        #expect(result.text.contains("앞\u{FFFC}뒤"), "그림이 글 사이 제자리에 있다", sourceLocation: sourceLocation)
        #expect(result.text.filter { $0 == "\u{FFFC}" }.count == 3, sourceLocation: sourceLocation)
        #expect(!result.text.contains("TKPIC"), "표식이 남지 않는다", sourceLocation: sourceLocation)
        #expect(isClose(result.paints[.red], width: 120, height: 80), "\(result.paints)", sourceLocation: sourceLocation)
        #expect(isClose(result.paints[.green], width: 60, height: 40), "\(result.paints)", sourceLocation: sourceLocation)
        #expect(isClose(result.paints[.blue], width: 90, height: 30), "\(result.paints)", sourceLocation: sourceLocation)
        let red = try #require(result.paints[.red]), green = try #require(result.paints[.green]), blue = try #require(result.paints[.blue])
        #expect(red.maxY <= green.minY && green.maxY <= blue.minY, "문서 순서대로 놓인다", sourceLocation: sourceLocation)
    }

    // MARK: - 형식마다

    @Test func wordPicturesStayInPlace() throws {
        try withDirectory { directory in
            let table = "<w:tbl><w:tblGrid><w:gridCol w:w=\"4000\"/></w:tblGrid><w:tr><w:tc><w:p>\(drawing("b", 60, 40))</w:p></w:tc></w:tr></w:tbl>"
            let url = try docx(
                "<w:p>\(words("앞"))\(drawing("a", 120, 80))\(words("뒤"))</w:p>\(table)<w:p>\(drawing("c", 90, 30))</w:p>",
                media: ["a": image([[.red]]), "b": image([[.green]]), "c": image([[.blue]], type: .jpeg)], in: directory
            )
            let result = try render(url)
            try expectThreePictures(result)
            #expect(result.pdf.range(of: Data("/DCTDecode".utf8)) != nil, "JPEG 은 풀지 않고 그대로 넣는다")
        }
    }

    @Test func openDocumentPicturesStayInPlace() throws {
        try withDirectory { directory in
            func frame(_ name: String, _ width: String, _ height: String) -> String {
                "<draw:frame svg:width=\"\(width)\" svg:height=\"\(height)\"><draw:image xlink:href=\"Pictures/\(name)\"/></draw:frame>"
            }
            let table = "<table:table><table:table-column/><table:table-row><table:table-cell><text:p>\(frame("b.png", "60pt", "40pt"))</text:p></table:table-cell></table:table-row></table:table>"
            let url = try odt(
                "<text:p>앞\(frame("a.png", "120pt", "80pt"))뒤</text:p>\(table)<text:p>\(frame("c.png", "1.25in", "30pt"))</text:p>",
                media: ["a.png": image([[.red]]), "b.png": image([[.green]]), "c.png": image([[.blue]])], in: directory
            )
            try expectThreePictures(try render(url))
        }
    }

    @Test func richTextPicturesStayInPlace() throws {
        try withDirectory { directory in
            func pict(_ data: Data, _ width: Int, _ height: Int) -> String {
                "{\\pict\\pngblip\\picwgoal\(width * 20)\\pichgoal\(height * 20) \(hex(data))}"
            }
            // 앞 = U+C55E, 뒤 = U+B4A4. 마지막 그림은 이진 데이터로 넣는다.
            let blue = try image([[.blue]])
            var rtf = Data("{\\rtf1\\ansi\\pard \\u-15010?\(pict(try image([[.red]]), 120, 80))\\u-19292?\\par\\trowd\\cellx4000\\pard\\intbl \(pict(try image([[.green]]), 60, 40))\\cell\\row\\pard {\\pict\\pngblip\\picwgoal1800\\pichgoal600\\bin\(blue.count) ".utf8)
            rtf.append(blue)
            rtf.append(Data("}\\par end\\par}".utf8))
            let url = directory.appending(path: "문서.rtf")
            try rtf.write(to: url)
            let result = try render(url)
            try expectThreePictures(result)
            #expect(result.text.contains("end"), "이진 그림 뒤의 글을 잃지 않는다")
        }
    }

    @Test func richTextClippingsKeepTheirPictures() throws {
        try withDirectory { directory in
            let rtf = Data("{\\rtf1\\ansi A{\\pict\\pngblip\\picwgoal600\\pichgoal400 \(hex(try image([[.red]])))}B}".utf8)
            let url = directory.appending(path: "조각.textClipping")
            try PropertyListSerialization.data(fromPropertyList: ["UTI-Data": ["public.rtf": rtf]], format: .binary, options: 0).write(to: url)
            #expect(try DocumentPDFRenderer.attributedString(contentsOf: url).string == "A\u{FFFC}B")
        }
    }

    // MARK: - 자르기·회전

    @Test func picturesAreUprightCroppedAndRotated() throws {
        try withDirectory { directory in
            let media = ["p": try image([[.red, .red], [.green, .blue]])]
            let upright = try render(try docx("<w:p>\(drawing("p", 100, 100))</w:p>", media: media, in: directory)).paints
            #expect(isClose(upright[.red], width: 100, height: 50))
            #expect(try #require(upright[.red]).maxY <= #require(upright[.green]).minY + 1, "위아래가 뒤집히지 않는다")
            #expect(try #require(upright[.green]).maxX <= #require(upright[.blue]).minX + 1)

            // 위쪽 절반을 자르면 초록·파랑만 남는다
            let cropped = try render(try docx("<w:p>\(drawing("p", 100, 50, crop: "<a:srcRect t=\"50000\"/>"))</w:p>", media: media, in: directory)).paints
            #expect(cropped[.red] == nil)
            #expect(isClose(cropped[.green], width: 50, height: 50) && isClose(cropped[.blue], width: 50, height: 50))

            // 시계 방향 90°: 위의 빨강이 오른쪽으로, 자리는 가로세로가 바뀐다 (120×60 → 60×120)
            let rotated = try render(try docx("<w:p>\(drawing("p", 120, 60, rotation: 90))</w:p>", media: media, in: directory)).paints
            #expect(isClose(rotated[.red], width: 30, height: 120), "\(rotated)")
            #expect(try #require(rotated[.green]).maxX <= #require(rotated[.red]).minX + 1)
            #expect(try #require(rotated[.green]).maxY <= #require(rotated[.blue]).minY + 1)
        }
    }

    @Test func sidewaysCropsAndFlipsKeepTheirDirection() throws {
        try withDirectory { directory in
            let media = ["p": try image([[.red, .green, .blue]])]
            @MainActor func paints(_ crop: String, _ width: Int, _ height: Int, rotation: Int = 0, flip: String = "") throws -> [Paint: CGRect] {
                let body = drawing("p", width, height, crop: "<a:srcRect \(crop)/>", rotation: rotation, flip: flip)
                return try render(try docx("<w:p>\(body)</w:p>", media: media, in: directory)).paints
            }
            // 왼쪽 1/3 을 자르면 초록 | 파랑
            let left = try paints("l=\"33333\"", 80, 40)
            #expect(left[.red] == nil && isClose(left[.green], width: 40, height: 40) && isClose(left[.blue], width: 40, height: 40), "\(left)")
            #expect(try #require(left[.green]).maxX <= #require(left[.blue]).minX + 1)

            // 오른쪽 1/3 을 자르고 시계 방향 90°: 빨강(왼쪽)이 위로 간다
            let turned = try paints("r=\"33333\"", 80, 40, rotation: 90)
            #expect(turned[.blue] == nil && isClose(turned[.red], width: 40, height: 40), "\(turned)")
            #expect(try #require(turned[.red]).maxY <= #require(turned[.green]).minY + 1)

            // 왼쪽을 자른 뒤 좌우로 뒤집기: 파랑 | 초록
            let flipped = try paints("l=\"33333\"", 80, 40, flip: "flipH=\"1\"")
            #expect(flipped[.red] == nil)
            #expect(try #require(flipped[.blue]).maxX <= #require(flipped[.green]).minX + 1)
        }
    }

    // MARK: - 자리에 맞추기

    /// 표 칸보다 넓은 그림은 칸에 맞춰 줄인다 (비율은 그대로, 쪽 밖으로 나가지 않는다)
    @Test func widePicturesShrinkToTheirTableCell() throws {
        try withDirectory { directory in
            func cell(_ body: String) -> String { "<w:tc><w:tcPr><w:tcW w:w=\"4500\" w:type=\"dxa\"/></w:tcPr><w:p>\(body)</w:p></w:tc>" }
            let table = "<w:tbl><w:tblGrid><w:gridCol w:w=\"4500\"/><w:gridCol w:w=\"4500\"/></w:tblGrid><w:tr>\(cell(words("왼쪽")))\(cell(drawing("p", 450, 300)))</w:tr></w:tbl>"
            let paints = try render(try docx("\(table)<w:p>\(words("끝"))</w:p>", media: ["p": image([[.red, .blue]])], in: directory)).paints
            let red = try #require(paints[.red]), blue = try #require(paints[.blue])
            #expect(blue.maxX <= 595 - 56 + 1, "본문 영역 안: \(blue)")
            #expect(abs(red.width - blue.width) <= 2, "오른쪽이 잘리지 않는다")
            #expect(abs((red.width + blue.width) / red.height - 1.5) < 0.05, "비율 유지")
            #expect(red.width + blue.width > 150)
        }
    }

    @Test func fixedLineHeightDoesNotSquashPictures() throws {
        try withDirectory { directory in
            let exact = "<w:pPr><w:spacing w:line=\"240\" w:lineRule=\"exact\"/></w:pPr>"
            let url = try docx(
                "<w:p>\(drawing("a", 60, 60))</w:p><w:p>\(exact)\(drawing("b", 60, 60))</w:p>",
                media: ["a": image([[.red]]), "b": image([[.blue]])], in: directory
            )
            let paints = try render(url).paints
            #expect(isClose(paints[.red], width: 60, height: 60) && isClose(paints[.blue], width: 60, height: 60), "앞 그림을 덮지 않는다: \(paints)")
        }
    }

    /// 들여쓴 문단의 그림은 들여쓴 만큼 덜 넓다 (쪽 밖으로 밀려 잘리지 않는다)
    @Test func indentedPicturesStayOnThePage() throws {
        try withDirectory { directory in
            let indent = "<w:pPr><w:ind w:left=\"1440\" w:right=\"720\"/></w:pPr>"
            let paints = try render(try docx("<w:p>\(indent)\(drawing("p", 600, 400))</w:p>", media: ["p": image([[.red, .blue]])], in: directory)).paints
            let red = try #require(paints[.red]), blue = try #require(paints[.blue])
            #expect(abs(red.width - blue.width) <= 2, "오른쪽이 잘리지 않는다: \(paints)")
            #expect(abs(red.minX - (56 + 72)) <= 2 && blue.maxX <= 595 - 56 - 36 + 2, "들여쓰기 안에 들어간다: \(paints)")
        }
    }

    /// 줄 간격이 1.5 배여도 큰 그림이 쪽 밖으로 잘리지 않는다
    @Test func lineSpacingMultiplesDoNotStretchPictures() throws {
        try withDirectory { directory in
            let picture = "{\\pict\\pngblip\\picwgoal9000\\pichgoal12000 \(hex(try image([[.red], [.blue]])))}"
            let url = directory.appending(path: "문서.rtf")
            try Data("{\\rtf1\\ansi\\pard\\sl360\\slmult1 \(picture)\\par}".utf8).write(to: url)
            // 크게 늘린 그림이라 두 색의 경계는 번진다: 바깥 변만 잰다
            let paints = try render(url).paints
            let whole = try #require(paints[.red]).union(try #require(paints[.blue]))
            #expect(isClose(whole, width: 450, height: 600) && whole.minY < 60, "잘리지 않고, 위에 빈칸도 없다: \(paints)")
        }
    }

    /// pandoc 의 `width=50%`: 본문 너비의 절반
    @Test func relativeWidthsFollowThePage() throws {
        try withDirectory { directory in
            let frame = "<draw:frame style:rel-width=\"50%\" svg:width=\"300pt\" svg:height=\"150pt\"><draw:image xlink:href=\"Pictures/a.png\"/></draw:frame>"
            let paints = try render(try odt("<text:p>\(frame)</text:p>", media: ["a.png": image([[.red]])], in: directory)).paints
            let width = (595.28 - 56 * 2) / 2
            #expect(isClose(paints[.red], width: width, height: width / 2), "\(paints)")
        }
    }

    /// 표의 한 행이 한 쪽보다 길어도 뒤의 그림과 글을 잃지 않는다
    @Test func tableRowsTallerThanAPageLoseNothing() throws {
        try withDirectory { directory in
            func paragraph(_ body: String) -> String { "<w:p>\(body)</w:p>" }
            let shots = zip(["r", "g", "b"], 1...).map { paragraph(words("설명 \($1)")) + paragraph(drawing($0, 300, 280)) }.joined()
            func table(_ cell: String) -> String {
                "<w:tbl><w:tblGrid><w:gridCol w:w=\"9000\"/></w:tblGrid><w:tr><w:tc>\(cell)</w:tc></w:tr></w:tbl>"
            }
            let media = ["r": try image([[.red]]), "g": try image([[.green]]), "b": try image([[.blue]])]
            // 칸이 글로 끝날 때와 그림으로 끝날 때, 표가 겹쳤을 때
            for (cell, ending) in [(shots + paragraph(words("결론")), "결론"), (shots, "설명 3"), (table(shots + paragraph(words("결론"))) + "<w:p/>", "결론")] {
                let url = try docx(table(cell) + paragraph(words("표 뒤")), media: media, in: directory)
                _ = try render(url)
                let output = url.deletingPathExtension().appendingPathExtension("pdf")
                let pdf = try #require(PDFDocument(url: output))
                #expect(pdf.string?.contains(ending) == true && pdf.string?.contains("표 뒤") == true, "\(pdf.string ?? "")")
                let pages = try (0..<pdf.pageCount).map { try paints(in: output, page: $0) }
                for paint in Paint.allCases {
                    #expect(pages.filter { isClose($0[paint], width: 300, height: 280) }.count == 1, "\(paint) 그림이 온전히 한 번: \(pages)")
                }
            }
        }
    }

    /// 글만으로 한 쪽을 넘는 칸도 마찬가지다. 글자 크기를 바꿔 쪽 끝에 남는 틈을 여러 가지로 만든다.
    @Test func longTableCellsKeepAllTheirText() throws {
        try withDirectory { directory in
            for size in [20, 21, 22, 23, 24, 26] {
                let run = "<w:rPr><w:sz w:val=\"\(size)\"/></w:rPr>"
                let lines = (1...120).map { "<w:p><w:r>\(run)<w:t>L\($0)x</w:t></w:r></w:p>" }.joined()
                let row = "<w:tr><w:tc><w:p>\(words("left"))</w:p></w:tc><w:tc>\(lines)</w:tc></w:tr>"
                let url = try docx("<w:tbl><w:tblGrid><w:gridCol w:w=\"4000\"/><w:gridCol w:w=\"4000\"/></w:tblGrid>\(row)</w:tbl><w:p/>", media: [:], in: directory)
                let output = directory.appending(path: "\(size).pdf")
                try DocumentPDFRenderer.render(try DocumentPDFRenderer.load(url, pictures: nil).text, to: output, title: "표")
                let text = try #require(PDFDocument(url: output)?.string)
                #expect((1...120).filter { !text.contains("L\($0)x") }.isEmpty, "\(size / 2)pt")
            }
        }
    }

    /// 기호 글꼴 구간에 든 그림: 표식이 그리스 글자로 바뀌지 않는다
    @Test func picturesInsideSymbolFontsArePlaced() throws {
        try withDirectory { directory in
            let picture = "{\\pict\\pngblip\\picwgoal800\\pichgoal400 \(hex(try image([[.red]])))}"
            let url = directory.appending(path: "문서.rtf")
            try Data("{\\rtf1\\ansi{\\fonttbl{\\f0 Helvetica;}{\\f1\\fcharset2 Symbol;}}\\f0 A{\\f1 abc\(picture)def}\\par}".utf8).write(to: url)
            let result = try render(url)
            #expect(result.note == nil && result.text.contains("\u{3C7}\u{FFFC}\u{3B4}"), "\(result.text)")
            #expect(isClose(result.paints[.red], width: 40, height: 20))
        }
    }

    // MARK: - 그림 형식

    /// 한 틀에 형식이 여럿이면 앞에서부터 그릴 수 있는 것을 쓴다. 벡터 그림은 비트맵으로 바꾸지 않는다.
    @Test func alternativesAndVectorPictures() throws {
        try withDirectory { directory in
            func frame(_ names: String...) -> String {
                "<text:p><draw:frame svg:width=\"80pt\" svg:height=\"40pt\">" + names.map { "<draw:image xlink:href=\"Pictures/\($0)\"/>" }.joined() + "</draw:frame></text:p>"
            }
            let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"><rect width=\"40\" height=\"20\" fill=\"rgb(20,20,220)\"/></svg>"
            let result = try render(try odt(
                frame("a.emf", "a.png") + frame("b.svg"),
                media: ["a.emf": Data([1, 0, 0, 0]), "a.png": image([[.red]]), "b.svg": Data(svg.utf8)], in: directory
            ))
            #expect(result.note == nil)
            #expect(isClose(result.paints[.red], width: 80, height: 40) && isClose(result.paints[.blue], width: 80, height: 40), "\(result.paints)")
            #expect(result.pdf.ranges(of: Data("/Subtype /Image".utf8)).count + result.pdf.ranges(of: Data("/Subtype/Image".utf8)).count == 1, "SVG 는 선 그대로")
        }
    }

    /// 크기가 적히지 않은 그림은 파일의 dpi 로, dpi 도 없으면 96dpi 로 본다. 자르는 길이도 그 크기 기준이다.
    @Test func naturalSizesFollowTheResolution() throws {
        try withDirectory { directory in
            // 60×20 px, dpi 없음 = 45×15pt. 왼쪽 15pt(빨강)를 자르면 초록·파랑 30×15pt
            let style = "<style:style style:name=\"c\" style:family=\"graphic\"><style:graphic-properties fo:clip=\"rect(0pt, 0pt, 0pt, 15pt)\"/></style:style>"
            let frame = "<draw:frame draw:style-name=\"c\"><draw:image xlink:href=\"Pictures/a.png\"/></draw:frame>"
            let paints = try render(try odt("<text:p>\(frame)</text:p>", styles: style, media: ["a.png": image([[.red, .green, .blue]])], in: directory)).paints
            #expect(paints[.red] == nil)
            #expect(isClose(paints[.green], width: 15, height: 15) && isClose(paints[.blue], width: 15, height: 15), "\(paints)")
        }
    }

    // MARK: - 넣지 못하는 그림

    /// 작은 파일이 수 GB 비트맵이 되는 그림은 풀지 않는다
    @Test func hugeBitmapsAreNotDecoded() throws {
        try withDirectory { directory in
            let width = 20_000, height = DocumentPictures.maximumPixels / 20_000 + 1
            let provider = try #require(CGDataProvider(data: Data(count: width / 8 * height) as CFData))
            let bitmap = try #require(CGImage(
                width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: width / 8, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            ))
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, bitmap, nil)
            #expect(CGImageDestinationFinalize(destination))
            let url = try docx("<w:p>\(words("글"))\(drawing("p", 10, 10))</w:p>", media: ["p": data as Data], in: directory)
            #expect(try DocumentPDFRenderer.load(url, pictures: DocumentPDFRenderer.preparePictures(url)).pictureNote?.hasPrefix("그림 1개는") == true)
        }
    }

    /// 본문과 상관없는 부품이 상했어도 그림은 넣는다
    @Test func damagedPartsDoNotCostThePictures() throws {
        try withDirectory { directory in
            let part = Data("상할 부품입니다".utf8)
            let url = try docx("<w:p>\(drawing("p", 40, 40))</w:p>", media: ["p": image([[.red]])], extraPart: part, in: directory)
            var archive = try Data(contentsOf: url)
            archive[try #require(archive.range(of: part)).lowerBound] ^= 0xFF
            try archive.write(to: url)
            let result = try render(url)
            #expect(result.note == nil && isClose(result.paints[.red], width: 40, height: 40))
        }
    }

    /// 그림을 확인하지 못했으면 글만 읽고 그렇다고 알린다
    @Test func unreadableMarkupIsReported() throws {
        try withDirectory { directory in
            // 본문이 UTF-16 인 DOCX: AppKit 은 읽는다
            let url = try docx("<w:p>\(words("글"))\(drawing("p", 40, 40))</w:p>", media: ["p": image([[.red]])], encoding: .utf16, in: directory)
            let document = try DocumentPDFRenderer.load(url, pictures: DocumentPDFRenderer.preparePictures(url))
            #expect(document.text.string.contains("글"))
            #expect(document.pictureNote == "문서 속 그림을 확인하지 못해 빠졌을 수 있습니다")
        }
    }

    @Test func reportsPicturesItCannotPlace() throws {
        try withDirectory { directory in
            let url = try docx(
                "<w:p>\(words("글"))\(drawing("web", 10, 10))\(drawing("emf", 10, 10))\(drawing("none", 10, 10))\(drawing("ok", 40, 40))</w:p>",
                media: ["emf": Data([1, 0, 0, 0, 0x6C, 0, 0, 0]), "ok": image([[.red]])],
                external: ["web": "https://example.com/a.png"], in: directory
            )
            let result = try render(url)
            #expect(result.text.contains("글\u{FFFC}"))
            #expect(!result.text.contains("TKPIC"))
            #expect(result.note == "그림 3개는 넣지 못했습니다 (문서 밖 그림이거나 그릴 수 없는 형식)")
            #expect(isClose(result.paints[.red], width: 40, height: 40))
        }
    }

    @Test func filesBesideTheDocumentAreNotRead() throws {
        try withDirectory { directory in
            // 묶음 안의 같은 이름(Pictures/secret.png)으로 잘못 풀려도 안 된다
            let outside = directory.appending(path: "Pictures")
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            try image([[.red]]).write(to: outside.appending(path: "secret.png"))
            let url = try odt(
                "<text:p>글<draw:frame svg:width=\"40pt\" svg:height=\"40pt\"><draw:image xlink:href=\"../Pictures/secret.png\"/></draw:frame></text:p>",
                media: ["secret.png": image([[.blue]])], in: directory
            )
            let result = try render(url)
            #expect(result.paints.isEmpty)
            #expect(result.note?.hasPrefix("그림 1개는") == true)
        }
    }

    @Test func documentsWithoutPicturesReadAsBefore() throws {
        try withDirectory { directory in
            let url = try docx("<w:p>\(words("그림 없는 글"))</w:p>", media: [:], in: directory)
            #expect(DocumentPDFRenderer.preparePictures(url) == nil)
            let document = try DocumentPDFRenderer.load(url, pictures: nil)
            #expect(document.text.string.contains("그림 없는 글") && document.pictureNote == nil)

            // 압축이 아닌 .docx 는 그림을 찾다가 멈추지 않는다
            let broken = directory.appending(path: "broken.docx")
            try Data("not a zip".utf8).write(to: broken)
            guard case .failed = DocumentPDFRenderer.preparePictures(broken) else { Issue.record("준비가 실패해야 한다"); return }
        }
    }

    @Test func legacyWordDocumentsSayPicturesAreLost() throws {
        try withDirectory { directory in
            let text = NSAttributedString(string: "옛 문서")
            let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.docFormat])
            let plain = directory.appending(path: "plain.doc")
            try data.write(to: plain)
            #expect(try DocumentPDFRenderer.load(plain, pictures: nil).pictureNote == nil)

            // PNG, Adobe 표식으로 시작하는 JPEG
            for picture in [try image([[.red]]), Data([0xFF, 0xD8, 0xFF, 0xEE, 0, 14])] {
                let withPicture = directory.appending(path: "picture.doc")
                try (data + picture).write(to: withPicture)
                let document = try DocumentPDFRenderer.load(withPicture, pictures: nil)
                #expect(document.text.string.contains("옛 문서"))
                #expect(document.pictureNote?.contains(".doc") == true)
            }
        }
    }

    // MARK: - 변환기

    @Test func builtinConverterPlacesPicturesAndLeavesANote() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try docx(
            "<w:p>\(drawing("ok", 80, 40))\(drawing("none", 10, 10))</w:p>", media: ["ok": image([[.green]])], in: directory
        )
        let output = directory.appending(path: "결과.pdf")
        let notes = ConversionNotes()
        let request = ConversionRequest(
            input: url, inputFormat: .docx, target: .pdf, output: output, multipleOutputDirectory: nil,
            baseName: "문서", quality: 0.9, progress: { _ in }
        )
        _ = try await ConversionNotes.$current.withValue(notes) { try await BuiltinTextBackend().convert(request) }
        #expect(isClose(try paints(in: output)[.green], width: 80, height: 40))
        #expect(notes.all == ["문서.docx: 그림 1개는 넣지 못했습니다 (문서 밖 그림이거나 그릴 수 없는 형식)"])
    }
}
