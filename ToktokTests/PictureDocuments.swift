import AppKit
import Foundation
import ImageIO
import PDFKit
import Testing
import ToktokCore
import UniformTypeIdentifiers
@testable import Toktok

/// 견본 그림의 색. 그림은 색으로 구별한다: PDF 를 다시 그려 어느 색이 어디에 얼마나 크게 있는지 잰다.
enum PicturePaint: CaseIterable {
    case red, green, blue
    var rgb: (UInt8, UInt8, UInt8) {
        switch self {
        case .red: return (220, 20, 20)
        case .green: return (20, 170, 20)
        case .blue: return (20, 20, 220)
        }
    }
}

/// 그림이 든 견본 문서를 임시 폴더에 만들고, 그 문서를 그려 그림의 자리를 재는 도우미
@MainActor
protocol PictureDocumentTesting {}

extension PictureDocumentTesting {
    // MARK: - 견본

    func withDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    /// 칸마다 한 색인 그림 (`rows` 는 위에서부터)
    func image(_ rows: [[PicturePaint]], cell: Int = 20, type: UTType = .png) throws -> Data {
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

    func drawing(_ id: String, _ width: Int, _ height: Int, crop: String = "", rotation: Int = 0, flip: String = "") -> String {
        "<w:r><w:drawing><wp:inline><wp:extent cx=\"\(width * 12_700)\" cy=\"\(height * 12_700)\"/><a:graphic><a:graphicData><pic:pic><pic:blipFill>"
            + "<a:blip r:embed=\"\(id)\"/>\(crop)</pic:blipFill><pic:spPr><a:xfrm rot=\"\(rotation * 60_000)\" \(flip)/></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>"
    }

    func words(_ text: String) -> String { "<w:r><w:t xml:space=\"preserve\">\(text)</w:t></w:r>" }

    /// `media`: 관계 ID → 그림 (파일 이름은 ID.bin). `external`: 관계 ID → 문서 밖 주소. `styles`: 스타일 부품의 내용.
    /// `chunks`: 끼운 문서 조각 (확장자 → 형식과 내용). 확장자가 관계 ID 이고, 본문에 `w:altChunk` 를 적어야 보인다.
    func docx(
        _ body: String, media: [String: Data] = [:], external: [String: String] = [:], styles: String? = nil, extraPart: Data? = nil,
        chunks: [String: (type: String, text: String)] = [:],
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
        for id in chunks.keys { relationships += "<Relationship Id=\"\(id)\" Type=\"\(OOXMLPackage.relationshipNamespace)/aFChunk\" Target=\"chunk.\(id)\"/>" }
        let chunkTypes = chunks.map { "<Default Extension=\"\($0.key)\" ContentType=\"\($0.value.type)\"/>" }.joined()
        let stylesType = styles == nil ? "" : "<Override PartName=\"/word/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml\"/>"
        var zip = ZipWriter()
        if let styles {
            relationships += "<Relationship Id=\"styles\" Type=\"\(OOXMLPackage.relationshipNamespace)/styles\" Target=\"styles.xml\"/>"
            zip.addFile("word/styles.xml", data: Data("<w:styles \(namespaces)>\(styles)</w:styles>".utf8))
        }
        zip.addFile("[Content_Types].xml", data: Data("""
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="bin" ContentType="image/png"/>\(chunkTypes)<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>\(stylesType)</Types>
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
        for (id, chunk) in chunks { zip.addFile("word/chunk.\(id)", data: Data(chunk.text.utf8)) }
        if let extraPart { zip.addFile("docProps/extra.bin", data: extraPart, compress: false) }
        let url = directory.appending(path: "문서.docx")
        try zip.archiveData().write(to: url)
        return url
    }

    func odt(_ body: String, styles: String = "", media: [String: Data], in directory: URL) throws -> URL {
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

    /// 그림 하나가 든 웹 아카이브
    func webArchive(_ body: String, picture: Data, extra: [(address: String, type: String, data: Data)] = [], in directory: URL) throws -> URL {
        func resource(_ data: Data, _ type: String, _ address: String) -> [String: Any] {
            ["WebResourceData": data, "WebResourceMIMEType": type, "WebResourceURL": address, "WebResourceTextEncodingName": "UTF-8", "WebResourceFrameName": ""]
        }
        let page = Data("<html><head><meta charset=\"utf-8\"><title>회의록</title></head><body>\(body)</body></html>".utf8)
        let archive: [String: Any] = [
            "WebMainResource": resource(page, "text/html", "http://localhost/page.html"),
            "WebSubresources": [resource(picture, "image/png", "http://localhost/a.png")] + extra.map { resource($0.data, $0.type, $0.address) },
        ]
        let url = directory.appending(path: "쪽.webarchive")
        try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0).write(to: url)
        return url
    }

    nonisolated func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    // MARK: - 재기

    /// PDF 한 쪽에서 색마다 차지하는 자리 (포인트, 왼쪽 위 원점)
    func paints(in url: URL, page index: Int = 0) throws -> [PicturePaint: CGRect] {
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
        var found: [PicturePaint: CGRect] = [:]
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                for paint in PicturePaint.allCases {
                    let (r, g, b) = paint.rgb
                    guard abs(Int(pixels[offset]) - Int(r)) < 30, abs(Int(pixels[offset + 1]) - Int(g)) < 30,
                          abs(Int(pixels[offset + 2]) - Int(b)) < 30 else { continue }
                    found[paint] = (found[paint] ?? CGRect(x: x, y: y, width: 1, height: 1)).union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        return found
    }

    func isClose(_ rect: CGRect?, width: Double, height: Double) -> Bool {
        guard let rect else { return false }
        return abs(rect.width - width) <= 2 && abs(rect.height - height) <= 2
    }

    func render(_ url: URL) throws -> (text: String, note: String?, paints: [PicturePaint: CGRect], pdf: Data) {
        let document = try DocumentPDFRenderer.load(url, pictures: DocumentPDFRenderer.preparePictures(url))
        let output = url.deletingPathExtension().appendingPathExtension("pdf")
        try DocumentPDFRenderer.render(document.text, to: output, title: "그림")
        return (document.text.string, document.pictureNote, try paints(in: output), try Data(contentsOf: output))
    }

    /// 빨강(120×80, 글 사이) → 초록(60×40, 표 칸) → 파랑(90×30, 끝)
    func expectThreePictures(_ result: (text: String, note: String?, paints: [PicturePaint: CGRect], pdf: Data), sourceLocation: SourceLocation = #_sourceLocation) throws {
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
}
