import CoreGraphics
import Foundation
import PDFKit
import Testing
import ToktokCore
@testable import Toktok

/// PDF 메타데이터 지우기. 표본 PDF 는 테스트마다 새 임시 폴더에만 만든다.
@Suite("PDF 메타데이터 지우기", .serialized)
@MainActor
struct PDFMetadataToolTests {
    /// 표본 XMP 안의 표시 (결과에 남으면 안 된다)
    static let xmpMarker = "XMPSECRETPERSON"
    /// 지워져야 하는 문서 정보 키
    static let privateKeys: [PDFDocumentAttribute] = [
        .titleAttribute, .authorAttribute, .subjectAttribute, .keywordsAttribute, .creatorAttribute,
    ]

    // MARK: - 도우미

    private func makeSettings() -> (settings: DragWheelSettings, cleanup: () -> Void) {
        let suite = TestSupport.makeDefaults("pdfmetadata")
        return (DragWheelSettings(defaults: suite.defaults), suite.cleanup)
    }

    private func names(in directory: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    private func signature(_ url: URL) throws -> [String] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return ["\(attributes[.size] ?? "")", "\(attributes[.modificationDate] ?? "")"]
    }

    /// 문서 정보·XMP 가 든 3쪽 PDF. 책갈피("3장" → 3쪽)와 1쪽의 문서 내 링크(→ 2쪽)를 단다.
    private func makeTaggedPDF(in directory: URL, name: String = "report.pdf") throws -> URL {
        let raw = directory.appending(path: "raw-\(name)")
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let info: [CFString: Any] = [
            kCGPDFContextTitle: "Secret Title", kCGPDFContextAuthor: "Secret Author", kCGPDFContextSubject: "Secret Subject",
            kCGPDFContextKeywords: ["secret", "keyword"], kCGPDFContextCreator: "SecretApp",
        ]
        let context = try #require(CGContext(raw as CFURL, mediaBox: &box, info as CFDictionary))
        let xmp = """
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?><x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF \
        xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" \
        xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:creator><rdf:Seq><rdf:li>\(Self.xmpMarker)</rdf:li></rdf:Seq>\
        </dc:creator></rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end="w"?>
        """
        context.addDocumentMetadata(Data(xmp.utf8) as CFData)
        for page in 0..<3 {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 20, y: 20, width: 40 + page * 40, height: 40))
            context.endPDFPage()
        }
        context.closePDF()

        let document = try #require(PDFDocument(url: raw))
        let root = PDFOutline()
        let chapter = PDFOutline()
        chapter.label = "3장"
        chapter.destination = PDFDestination(page: try #require(document.page(at: 2)), at: CGPoint(x: 0, y: 400))
        root.insertChild(chapter, at: 0)
        document.outlineRoot = root
        let link = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 40, height: 40), forType: .link, withProperties: nil)
        link.destination = PDFDestination(page: try #require(document.page(at: 1)), at: CGPoint(x: 0, y: 400))
        try #require(document.page(at: 0)).addAnnotation(link)
        let url = directory.appending(path: name)
        #expect(document.write(to: url))
        try FileManager.default.removeItem(at: raw)
        return url
    }

    /// 카탈로그에 XMP 메타데이터(/Metadata)가 있는지
    private func hasXMP(_ url: URL) throws -> Bool {
        let document = try #require(CGPDFDocument(url as CFURL))
        let catalog = try #require(document.catalog)
        var stream: CGPDFStreamRef?
        return CGPDFDictionaryGetStream(catalog, "Metadata", &stream)
    }

    // MARK: - 테스트

    @Test func applicabilityAndListing() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let pdf = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 1)
        let png = try SampleFiles.makePNG(in: directory)
        let tool = PDFStripMetadataTool(settings: settings)
        #expect(tool.id == "tool.pdf.stripMetadata" && tool.title == "메타데이터 지우기" && tool.category == .tool)
        #expect(tool.canHandle([pdf]) && tool.canHandle([pdf, pdf]))
        #expect(!tool.canHandle([png]) && !tool.canHandle([pdf, png]))
        #expect(PDFTools.makeAll(settings: settings).last?.id == "tool.pdf.stripMetadata")
    }

    @Test func removesInfoAndXMPButKeepsPagesOutlineAndLinks() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let source = try makeTaggedPDF(in: directory)
        let original = try #require(PDFDocument(url: source))
        #expect(original.documentAttributes?[PDFDocumentAttribute.authorAttribute.rawValue] as? String == "Secret Author", "표본에 정보가 있어야 검사가 뜻이 있다")
        #expect(try hasXMP(source), "표본에 XMP 가 있어야 검사가 뜻이 있다")
        let before = try signature(source)

        let outputs = try await PDFStripMetadataTool(settings: settings).perform([source], progress: ConversionProgress())
        #expect(outputs.map(\.lastPathComponent) == ["report 메타데이터 없음.pdf"])
        let result = try #require(PDFDocument(url: outputs[0]))
        let attributes = result.documentAttributes ?? [:]
        for key in Self.privateKeys {
            #expect(attributes[key.rawValue] == nil, "\(key.rawValue) 가 남음")
        }
        #expect(try !hasXMP(outputs[0]), "XMP 메타데이터가 남음")
        let raw = try Data(contentsOf: outputs[0])
        for secret in ["Secret", Self.xmpMarker] {
            #expect(raw.range(of: Data(secret.utf8)) == nil, "\(secret) 가 파일 안에 남음")
        }

        // 쪽·책갈피·링크는 그대로
        #expect(result.pageCount == 3)
        #expect(result.page(at: 2)?.bounds(for: .mediaBox).size == CGSize(width: 300, height: 400))
        let chapter = try #require(result.outlineRoot?.child(at: 0))
        #expect(chapter.label == "3장")
        #expect(chapter.destination?.page.map { result.index(for: $0) } == 2, "책갈피는 3쪽으로")
        let link = try #require(result.page(at: 0)?.annotations.first { $0.type == "Link" })
        let target = link.destination ?? (link.action as? PDFActionGoTo)?.destination
        #expect(target?.page.map { result.index(for: $0) } == 1, "링크는 2쪽으로")

        // 원본은 그대로
        #expect(try signature(source) == before)
        #expect(try hasXMP(source))
        #expect(!names(in: directory).contains { $0.contains("toktok-tmp") })
    }

    @Test func neverOverwritesAndSkipsLockedPDF() async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, cleanup) = makeSettings()
        defer { cleanup() }
        let plain = try SampleFiles.makePDF(in: directory, name: "doc.pdf", pages: 2)
        let document = try #require(PDFDocument(url: plain))
        let locked = directory.appending(path: "locked.pdf")
        #expect(document.write(to: locked, withOptions: [.userPasswordOption: "pw", .ownerPasswordOption: "pw"]))
        let tool = PDFStripMetadataTool(settings: settings)

        let first = try await tool.perform([plain], progress: ConversionProgress())
        let second = try await tool.perform([plain], progress: ConversionProgress())
        #expect(first.map(\.lastPathComponent) == ["doc 메타데이터 없음.pdf"])
        #expect(second.map(\.lastPathComponent) == ["doc 메타데이터 없음 2.pdf"], "있는 이름은 덮어쓰지 않는다")
        #expect(PDFDocument(url: second[0])?.pageCount == 2)

        do {
            _ = try await tool.perform([locked, plain], progress: ConversionProgress())
            Issue.record("암호 PDF 는 실패해야 한다")
        } catch let error as ConversionError {
            #expect(error.failures.map(\.url) == [locked])
            #expect(error.failures.first?.error.localizedDescription == "암호가 걸린 PDF 입니다: locked.pdf")
            #expect(error.produced.map(\.lastPathComponent) == ["doc 메타데이터 없음 3.pdf"], "나머지는 처리한다")
        }
        #expect(!names(in: directory).contains("locked 메타데이터 없음.pdf"))
    }
}
