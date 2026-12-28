import AppKit
import Foundation
import PDFKit
import Testing
import ToktokCore
@testable import Toktok

/// LibreOffice 는 왼쪽에서 오른쪽으로 쓰는 문단에도 `<w:bidi w:val="0"/>` 를 적는다. AppKit 과 textutil 이 이것을 오른쪽에서 왼쪽 문단으로 읽어
/// 글이 오른쪽에 붙던 문제. 진짜 오른쪽에서 왼쪽 문단(`OPPOSITE`)은 그대로여야 한다.
@Suite("LibreOffice DOCX 의 문단 방향")
struct WordDirectionConversionTests: PictureDocumentTesting {
    private static let off = "<w:bidi w:val=\"0\"/>"
    private let margin = DocumentPDFRenderer.PageStyle.a4.margins.left
    private let pageWidth = DocumentPDFRenderer.PageStyle.a4.pageSize.width

    // MARK: - 견본

    private func paragraph(_ properties: String, _ text: String, _ more: String = "") -> String {
        "<w:p><w:pPr>\(properties)</w:pPr>\(words(text))\(more)</w:p>"
    }

    private func body(hasPicture: Bool) -> String {
        let cell = "<w:tc><w:tcPr><w:tcW w:w=\"4000\" w:type=\"dxa\"/></w:tcPr>\(paragraph(Self.off, "CELL"))</w:tc>"
        return paragraph(Self.off + "<w:jc w:val=\"left\"/>", "LEFT")
            + paragraph("<w:bidi w:val=\"false\"/><w:jc w:val=\"right\"/>", "RIGHT")
            + paragraph("<w:bidi w:val=\"1\"/>", "OPPOSITE")
            + paragraph("<w:sectPr>\(Self.off)</w:sectPr>", "SECTION")
            + (hasPicture ? paragraph(Self.off, "PICTURE", drawing("a", 120, 80)) : "")
            + "<w:tbl><w:tblGrid><w:gridCol w:w=\"4000\"/></w:tblGrid><w:tr>\(cell)</w:tr></w:tbl>"
            + paragraph(Self.off, "END")
    }

    private func sample(hasPicture: Bool, in directory: URL) throws -> URL {
        try docx(body(hasPicture: hasPicture), media: hasPicture ? ["a": image([[.red]])] : [:], in: directory)
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    private func convert(_ url: URL, to target: FileFormat, with backend: any ConverterBackend) async throws -> (url: URL, notes: [String]) {
        let output = url.deletingLastPathComponent().appending(path: "결과.\(target.preferredExtension)")
        let notes = ConversionNotes()
        let request = ConversionRequest(
            input: url, inputFormat: .docx, target: target, output: output, multipleOutputDirectory: nil,
            baseName: "문서", quality: 0.9, progress: { _ in }
        )
        _ = try await ConversionNotes.$current.withValue(notes) { try await backend.convert(request) }
        return (output, notes.all)
    }

    // MARK: - 재기

    /// 낱말이 든 문단의 모양
    private func style(of word: String, in text: NSAttributedString) throws -> NSParagraphStyle {
        let range = (text.string as NSString).range(of: word)
        try #require(range.location != NSNotFound, "\(word) 가 없다: \(text.string)")
        return try #require(text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
    }

    /// PDF 첫 쪽에서 낱말이 놓인 자리
    private func place(of word: String, in url: URL) throws -> CGRect {
        let document = try #require(PDFDocument(url: url))
        let found = try #require(document.findString(word, withOptions: []).first, "\(word) 가 없다")
        return found.bounds(for: try #require(document.page(at: 0)))
    }

    // MARK: - 변환

    @Test("문서 → 다른 문서 형식", arguments: [FileFormat.rtf, .html, .odt, .doc, .rtfd, .webarchive], [false, true])
    func keepsDirectionInDocuments(_ target: FileFormat, hasPicture: Bool) async throws {
        try await withFolder { directory in
            let url = try sample(hasPicture: hasPicture, in: directory)
            let result = try await convert(url, to: target, with: TextutilBackend())
            let text = try DocumentPDFRenderer.load(result.url, pictures: nil).text
            for word in ["LEFT", "RIGHT", "SECTION", "CELL", "END"] + (hasPicture ? ["PICTURE"] : []) {
                let style = try style(of: word, in: text)
                #expect(style.baseWritingDirection != .rightToLeft, "\(word)")
                #expect((style.alignment == .right) == (word == "RIGHT"), "\(word) \(style.alignment.rawValue)")
            }
            // textutil 은 ODT 에 문단 방향을 적지 않는다
            #expect(try style(of: "OPPOSITE", in: text).baseWritingDirection == (target == .odt ? .natural : .rightToLeft))
            #expect(result.notes.isEmpty == (!hasPicture || PictureInsertion.Target(target) != nil), "\(result.notes)")
        }
    }

    @Test("문서 → PDF", arguments: [false, true])
    func keepsDirectionInPDF(hasPicture: Bool) async throws {
        try await withFolder { directory in
            let url = try sample(hasPicture: hasPicture, in: directory)
            let result = try await convert(url, to: .pdf, with: BuiltinTextBackend())
            for word in ["LEFT", "SECTION", "END"] + (hasPicture ? ["PICTURE"] : []) {
                let place = try place(of: word, in: result.url)
                #expect(abs(place.minX - margin) < 3, "\(word) \(place)")
            }
            #expect(try place(of: "CELL", in: result.url).maxX < pageWidth / 2)
            for word in ["RIGHT", "OPPOSITE"] {
                let place = try place(of: word, in: result.url)
                #expect(abs(place.maxX - (pageWidth - margin)) < 3, "\(word) \(place)")
            }
            #expect(try paints(in: result.url)[.red].map { $0.maxX < pageWidth / 2 } == (hasPicture ? true : nil))
            #expect(result.notes.isEmpty, "\(result.notes)")
        }
    }

    // MARK: - 원본과 고칠 수 없는 문서

    @Test("원본은 바뀌지 않는다")
    func leavesTheOriginalUntouched() async throws {
        try await withFolder { directory in
            let url = try sample(hasPicture: true, in: directory)
            let before = try Data(contentsOf: url)
            _ = try await convert(url, to: .rtf, with: TextutilBackend())
            _ = try await convert(url, to: .pdf, with: BuiltinTextBackend())
            #expect(try Data(contentsOf: url) == before)
        }
    }

    /// 확장자만 docx 인 RTF 도 textutil 은 읽는다: 묶음을 열지 못했다고 변환을 막지 않는다
    @Test("묶음이 아닌 문서는 원래대로 읽는다")
    func readsDocumentsThatAreNotArchives() async throws {
        try await withFolder { directory in
            let url = directory.appending(path: "문서.docx")
            try Data("{\\rtf1\\ansi LEFT\\par}".utf8).write(to: url)
            let result = try await convert(url, to: .txt, with: TextutilBackend())
            #expect(try String(contentsOf: result.url, encoding: .utf8).contains("LEFT"))
        }
    }

    /// AppKit 은 스타일의 문단 속성을 읽지 않으므로 본문만 고친다. 이 테스트가 깨지면 스타일도 고쳐야 한다.
    @Test("스타일에 적힌 방향은 결과에 영향이 없다", arguments: ["<w:bidi w:val=\"0\"/>", "<w:bidi/>"])
    func ignoresDirectionInStyles(_ direction: String) async throws {
        try await withFolder { directory in
            let styles = "<w:docDefaults><w:pPrDefault><w:pPr>\(direction)</w:pPr></w:pPrDefault></w:docDefaults>"
                + "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:pPr>\(direction)</w:pPr></w:style>"
            let url = try docx(paragraph("<w:pStyle w:val=\"Normal\"/>\(Self.off)", "LEFT") + paragraph("", "END"), styles: styles, in: directory)
            let result = try await convert(url, to: .rtf, with: TextutilBackend())
            let text = try DocumentPDFRenderer.load(result.url, pictures: nil).text
            #expect(try style(of: "LEFT", in: text).baseWritingDirection != .rightToLeft)
            #expect(try style(of: "END", in: text).baseWritingDirection != .rightToLeft)
        }
    }
}
