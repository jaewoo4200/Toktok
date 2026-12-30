import AppKit
import CoreText
import Foundation
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Toktok

/// 내장 문서 도우미 (F-31): 문서 → PDF 렌더러, PDF 글자 뽑기, HTML → Markdown, 텍스트 클리핑.
/// 모든 파일은 테스트마다 새 임시 폴더 안에서만 만들고 지운다.
@Suite("문서 도우미")
@MainActor
struct DocumentHelperTests {
    // MARK: - 도우미

    private func makeDirectory() throws -> URL {
        try TestSupport.makeTemporaryDirectory()
    }

    private func remove(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    private static let a4 = CGSize(width: 595.28, height: 841.89)

    /// 한국어·영어가 섞인 긴 문서 (A4 로 3쪽이 넘는다)
    private func longDocument() -> (text: NSAttributedString, first: String, last: String) {
        let first = "첫 문장: 톡톡 문서 렌더러 시험을 시작합니다."
        let last = "Last sentence: the renderer reached the end."
        let paragraph = "톡톡은 Alfred 의 찾아서 여는 기능과 Tangerine 의 잡아서 바꾸는 기능을 합친 개인용 런처입니다. "
            + "This paragraph mixes Korean and English so that wrapping, font fallback and pagination are exercised. "
        let text = NSMutableAttributedString(string: "긴 문서 제목\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 20)])
        var body = first + "\n\n"
        for index in 1...30 { body += "문단 \(index). " + String(repeating: paragraph, count: 2) + "\n\n" }
        body += last
        text.append(DocumentPDFRenderer.plainAttributedString(body))
        return (text, first, last)
    }

    /// 빈칸으로 줄을 맞춘 글은 한글이 섞여도 칸이 맞는다
    @Test func alignedTextKeepsItsColumns() {
        let rows = ["이름      금액   비고", "name      price  note", "김철수    12,000 완료"]
        let isAligned = { (text: String) in DocumentPDFRenderer.alignedLineCount(text.split(separator: "\n")) == 2 }
        #expect(isAligned(rows.joined(separator: "\n")) && isAligned("├── 가\n│   └── 나") && isAligned("drwx  5 kim  160 가\n-rw-  1 kim    8 나"))
        for text in ["보통 글.  두 칸을 띄어도\n    들여 써도 표가 아니다", "계약서\n성명      (인)", "제목\n──────\n본문"] { #expect(!isAligned(text), "\(text)") }
        // 10칸 앞머리의 너비가 모두 같다
        let widths = ["이름      ", "name      ", "김철수    "].map { prefix in
            let text = DocumentPDFRenderer.plainAttributedString(rows.joined(separator: "\n"))
            return text.attributedSubstring(from: (text.string as NSString).range(of: prefix)).size().width
        }
        #expect(widths.allSatisfy { abs($0 - widths[0]) < 0.1 }, "\(widths)")
        // 표 앞뒤의 문단은 보통 글꼴 그대로
        let mixed = DocumentPDFRenderer.plainAttributedString("앞 문단\r\n\r\n" + rows.joined(separator: "\r\n") + "\r\n\r\n뒤 문단")
        #expect(mixed.string == "앞 문단\n\n" + rows.joined(separator: "\n") + "\n\n뒤 문단")
        let font = { (word: String) in mixed.attribute(.font, at: (mixed.string as NSString).range(of: word).location, effectiveRange: nil) as? NSFont }
        #expect(font("앞 문단") == .systemFont(ofSize: 12) && font("뒤 문단") == .systemFont(ofSize: 12) && font("price")?.isFixedPitch == true)
        // 행 사이에 빈 줄이 있어도 표다
        let spaced = DocumentPDFRenderer.plainAttributedString("앞 문단\n\n" + rows.joined(separator: "\n\n") + "\n\n뒤 문단")
        let spacedFont = { (word: String) in spaced.attribute(.font, at: (spaced.string as NSString).range(of: word).location, effectiveRange: nil) as? NSFont }
        #expect(["name", "price", "12,000"].allSatisfy { spacedFont($0)?.isFixedPitch == true } && spacedFont("뒤 문단") == .systemFont(ofSize: 12))
    }

    /// 번호나 "이름표:" 뒤, 문장 끝에 빈칸을 여럿 둔 보통 글
    @Test("표가 아닌 글", arguments: [
        "1.   목적물. 이 계약은 집을 빌리는 것이다.\n\n2.   기간. 두 해로 한다.\n\n(a)   알림은 글로 한다.", "-   따뜻한 겉옷\n\n-   물병 하나",
        "일시:   3월 2일\n\n장소:   시청 앞", "It was late.  Nobody came.  We left.\nThe room    was empty.  We waited.",
    ])
    func proseIsNotATable(text: String) {
        let result = DocumentPDFRenderer.plainAttributedString(text)
        var fonts: Set<NSFont> = []
        result.enumerateAttribute(.font, in: NSRange(location: 0, length: result.length)) { value, _, _ in if let font = value as? NSFont { fonts.insert(font) } }
        #expect(fonts == [.systemFont(ofSize: 12)])
    }

    /// 작은 PNG (색 사각형)
    private func pngData(width: Int, height: Int) throws -> Data {
        let image = try SampleFiles.gradientImage(width: width, height: height)
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func containsImage(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        return data.range(of: Data("/Subtype /Image".utf8)) != nil
    }

    private func attachments(in text: NSAttributedString) -> [NSTextAttachment] {
        var found: [NSTextAttachment] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let attachment = value as? NSTextAttachment { found.append(attachment) }
        }
        return found
    }

    // MARK: - 문서 → PDF

    @Test func rendersLongMixedTextOnA4WithMarginsAndPageNumbers() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let (text, first, last) = longDocument()
        let url = directory.appending(path: "long.pdf")
        try DocumentPDFRenderer.render(text, to: url, title: "긴 문서")

        let document = try #require(PDFDocument(url: url))
        #expect(document.pageCount >= 3)
        let all = document.string ?? ""
        #expect(all.contains(first))
        #expect(all.contains(last))
        for index in 0..<document.pageCount {
            let size = try #require(document.page(at: index)).bounds(for: .mediaBox).size
            #expect(abs(size.width - Self.a4.width) < 0.01 && abs(size.height - Self.a4.height) < 0.01)
        }
        // 정보 사전: 제목과 만든 이
        #expect(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "긴 문서")
        #expect(document.documentAttributes?[PDFDocumentAttribute.creatorAttribute] as? String == "톡톡")
        // 쪽 번호 "n / 전체"
        let total = document.pageCount
        #expect(document.page(at: 0)?.string?.contains("1 / \(total)") == true)
        #expect(document.page(at: total - 1)?.string?.contains("\(total) / \(total)") == true)
        // 본문은 여백(56pt) 안: 첫 글자는 왼쪽 56pt, 위쪽 56pt 아래에서 시작한다
        let page = try #require(document.page(at: 0))
        let firstLine = try #require(page.selection(for: NSRange(location: 0, length: 3))).bounds(for: page)
        #expect(abs(firstLine.minX - 56) < 2)
        #expect(firstLine.maxY <= Self.a4.height - 56 + 1)
        #expect(firstLine.maxY > Self.a4.height - 56 - 30)
    }

    @Test func rendersImageAttachmentsAndShrinksOversizedOnes() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let body = DocumentPDFRenderer.bodyAttributes()

        // 작은 PNG 첨부 (코드로 만든 첨부)
        let small = NSMutableAttributedString(string: "그림 앞 글\n", attributes: body)
        small.append(NSAttributedString(attachment: NSTextAttachment(data: try pngData(width: 64, height: 48), ofType: UTType.png.identifier)))
        small.append(NSAttributedString(string: "\n그림 뒤 글", attributes: body))
        let smallURL = directory.appending(path: "small.pdf")
        try DocumentPDFRenderer.render(small, to: smallURL, title: "그림")
        #expect(PDFDocument(url: smallURL)?.pageCount == 1)
        #expect(containsImage(smallURL))
        #expect(PDFDocument(url: smallURL)?.string?.contains("그림 뒤 글") == true)

        // 쪽보다 큰 그림을 RTFD 로 저장했다 읽으면(첨부 셀 경로) 본문 너비로 줄어 한 쪽에 들어간다
        let big = NSMutableAttributedString(string: "큰 그림\n", attributes: body)
        let bigAttachment = NSTextAttachment(data: try pngData(width: 2000, height: 1500), ofType: UTType.png.identifier)
        big.append(NSAttributedString(attachment: bigAttachment))
        big.append(NSAttributedString(string: "\n끝", attributes: body))
        let rtfd = directory.appending(path: "picture.rtfd")
        let wrapper = try big.fileWrapper(
            from: NSRange(location: 0, length: big.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]
        )
        try wrapper.write(to: rtfd, options: .atomic, originalContentsURL: nil)
        let loaded = try DocumentPDFRenderer.attributedString(contentsOf: rtfd)
        #expect(attachments(in: loaded).count == 1)
        let bigURL = directory.appending(path: "big.pdf")
        try DocumentPDFRenderer.render(loaded, to: bigURL, title: "큰 그림")
        let document = try #require(PDFDocument(url: bigURL))
        #expect(document.pageCount == 1, "큰 그림이 본문 영역으로 줄지 않았다")
        #expect(containsImage(bigURL))
        #expect(document.string?.contains("끝") == true)

        // 셀 없는 큰 첨부도 줄어든다. 원본 속성 문자열의 첨부는 그대로 (렌더러가 고치지 않는다)
        let directURL = directory.appending(path: "big-direct.pdf")
        try DocumentPDFRenderer.render(big, to: directURL, title: "큰 그림")
        #expect(PDFDocument(url: directURL)?.pageCount == 1)
        #expect(bigAttachment.bounds == .zero)

        // RTF 로 저장한 문서(첨부는 RTF 에서 빠진다)도 문제없이 PDF 가 된다
        let rtf = directory.appending(path: "picture.rtf")
        try big.data(from: NSRange(location: 0, length: big.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            .write(to: rtf)
        let rtfURL = directory.appending(path: "rtf.pdf")
        try DocumentPDFRenderer.render(try DocumentPDFRenderer.attributedString(contentsOf: rtf), to: rtfURL, title: "RTF")
        #expect(PDFDocument(url: rtfURL)?.string?.contains("큰 그림") == true)
    }

    /// 데이터만 든 첨부(셀도 image 도 없음)를 그대로 배치하면 AppKit 이 푼 그림을 NSCache 만 쥐고 있다. 앱이 메모리 압박 경고를 받은
    /// 뒤에는 새 NSCache 가 넣은 것을 바로 버려 해제된 NSImage 를 쓰다 충돌했다. 배치 전에 그림을 직접 쥐고 있어야 한다.
    @Test func dataOnlyAttachmentsHoldTheirImageBeforeLayout() throws {
        let data = try pngData(width: 64, height: 48)
        let dataOnly = NSTextAttachment(data: data, ofType: UTType.png.identifier)
        let placed = NSTextAttachment(data: data, ofType: UTType.png.identifier)
        placed.bounds = CGRect(x: 0, y: -4, width: 32, height: 24)
        let holding = NSTextAttachment()
        holding.image = try #require(NSImage(data: data))
        let storage = NSTextStorage()
        for attachment in [dataOnly, placed, holding] { storage.append(NSAttributedString(attachment: attachment)) }

        DocumentPDFRenderer.prepareAttachments(in: storage, maxSize: CGSize(width: 400, height: 600))

        let prepared = attachments(in: storage)
        try #require(prepared.count == 3)
        #expect(prepared.allSatisfy { $0.image != nil }, "그림을 AppKit 캐시에만 맡긴 첨부가 남았다")
        // 크기와 자리는 그대로
        #expect(prepared[0].bounds == CGRect(x: 0, y: 0, width: 64, height: 48))
        #expect(prepared[1].bounds == placed.bounds)
        // 이미 그림을 쥔 첨부는 바꾸지 않고, 바꾼 첨부의 원본도 고치지 않는다
        #expect(prepared[2] === holding)
        #expect(dataOnly.image == nil && dataOnly.bounds == .zero)
    }

    @Test func rendersHTMLTableIntoPDF() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let html = "<h1>표 시험</h1><table border=1><tr><th>이름</th><th>나이</th></tr><tr><td>김길동</td><td>30</td></tr></table><ul><li>하나</li></ul>"
        let text = try DocumentPDFRenderer.attributedString(html: html, baseURL: nil)
        var hasTable = false
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let style = value as? NSParagraphStyle, !style.textBlocks.isEmpty { hasTable = true }
        }
        #expect(hasTable, "HTML 표가 NSTextTable 로 읽히지 않았다")
        let url = directory.appending(path: "table.pdf")
        try DocumentPDFRenderer.render(text, to: url, title: "표")
        let string = PDFDocument(url: url)?.string ?? ""
        #expect(string.contains("김길동"))
        #expect(string.contains("하나"))
    }

    @Test func emptyTextMakesOneBlankPage() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let url = directory.appending(path: "empty.pdf")
        try DocumentPDFRenderer.renderPlainText("", to: url, title: "빈 문서")
        let document = try #require(PDFDocument(url: url))
        #expect(document.pageCount == 1)
        #expect((document.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func letterStyleWithoutPageNumbers() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        var style = DocumentPDFRenderer.PageStyle.letter
        style.pageNumbers = false
        style.margins = NSEdgeInsets(top: 72, left: 72, bottom: 72, right: 72)
        let url = directory.appending(path: "letter.pdf")
        try DocumentPDFRenderer.renderPlainText("Letter page\n둘째 줄", to: url, title: "Letter", style: style)
        let document = try #require(PDFDocument(url: url))
        let page = try #require(document.page(at: 0))
        #expect(page.bounds(for: .mediaBox).size == CGSize(width: 612, height: 792))
        #expect(page.string?.contains("1 / 1") == false)
        let firstLine = try #require(page.selection(for: NSRange(location: 0, length: 3))).bounds(for: page)
        #expect(abs(firstLine.minX - 72) < 2)
    }

    @Test func rendersOffTheMainThread() async throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let url = directory.appending(path: "background.pdf")
        let text = String(repeating: "배경 스레드에서 그립니다. Rendering on a background thread.\n", count: 150)
        let ranOnMain = try await Task.detached { () throws -> Bool in
            try DocumentPDFRenderer.renderPlainText(text, to: url, title: "배경")
            return pthread_main_np() != 0
        }.value
        #expect(!ranOnMain)
        #expect((PDFDocument(url: url)?.pageCount ?? 0) >= 2)
    }

    // MARK: - 문서 읽기

    @Test func loadsDocumentsByExtension() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }

        // 일반 텍스트 (UTF-8) → 시스템 12pt
        let txt = try SampleFiles.makeText(in: directory)
        let plain = try DocumentPDFRenderer.attributedString(contentsOf: txt)
        #expect(plain.string.contains("톡톡 메모"))
        #expect((plain.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 12)

        // CP949 텍스트는 인코딩을 추측한다
        let cp949 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))
        let legacy = directory.appending(path: "legacy.txt")
        try #require("옛날 한글 문서입니다. 인코딩 추측 시험.".data(using: cp949)).write(to: legacy)
        #expect(try DocumentPDFRenderer.attributedString(contentsOf: legacy).string == "옛날 한글 문서입니다. 인코딩 추측 시험.")

        // Markdown 은 일반 텍스트로
        let markdown = try SampleFiles.makeMarkdown(in: directory)
        #expect(try DocumentPDFRenderer.attributedString(contentsOf: markdown).string.hasPrefix("# 톡톡 메모"))

        // RTF
        let rtf = try SampleFiles.makeRTF(in: directory)
        let rich = try DocumentPDFRenderer.attributedString(contentsOf: rtf)
        #expect(rich.string.contains("편지 제목"))
        #expect((rich.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 18)

        // HTML 파일 (굵은 글씨 유지)
        let htmlURL = directory.appending(path: "page.html")
        try "<html><body><p>웹 문서 <b>굵게</b></p></body></html>".write(to: htmlURL, atomically: true, encoding: .utf8)
        let html = try DocumentPDFRenderer.attributedString(contentsOf: htmlURL)
        #expect(html.string.contains("웹 문서 굵게"))
        let boldRange = (html.string as NSString).range(of: "굵게")
        let boldFont = try #require(html.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont)
        #expect(boldFont.fontDescriptor.symbolicTraits.contains(.bold))

        // DOCX (NSAttributedString 으로 직접 만든다)
        let source = NSMutableAttributedString(string: "워드 문서 제목\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 16)])
        source.append(NSAttributedString(string: "Word body 본문.", attributes: [.font: NSFont.systemFont(ofSize: 11)]))
        let docx = directory.appending(path: "word.docx")
        try source.data(from: NSRange(location: 0, length: source.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
            .write(to: docx)
        let word = try DocumentPDFRenderer.attributedString(contentsOf: docx)
        #expect(word.string.contains("워드 문서 제목"))
        #expect(word.string.contains("Word body 본문."))
        let pdf = directory.appending(path: "word.pdf")
        try DocumentPDFRenderer.render(word, to: pdf, title: "word")
        #expect(PDFDocument(url: pdf)?.string?.contains("Word body") == true)

        // 종류를 모르는 확장자, 없는 파일
        let unknown = directory.appending(path: "data.xyz123")
        try Data([1, 2, 3]).write(to: unknown)
        #expect(throws: DocumentFormatError.unsupportedType("data.xyz123")) {
            try DocumentPDFRenderer.attributedString(contentsOf: unknown)
        }
        #expect(throws: DocumentFormatError.unreadable("missing.rtf")) {
            try DocumentPDFRenderer.attributedString(contentsOf: directory.appending(path: "missing.rtf"))
        }
        #expect(DocumentPDFRenderer.sourceKind(for: URL(fileURLWithPath: "/tmp/a.HTM")) == .html)
        #expect(DocumentPDFRenderer.sourceKind(for: URL(fileURLWithPath: "/tmp/a.textClipping")) == .textClipping)
    }

    @Test func htmlStringImportPrefersTheDecodedString() throws {
        // 이미 풀린 문자열이므로 <meta charset="euc-kr"> 가 있어도 글자가 깨지지 않는다
        let text = try DocumentPDFRenderer.attributedString(html: "<meta charset=\"euc-kr\"><p>한글 그대로</p>", baseURL: nil)
        #expect(text.string.contains("한글 그대로"))
    }

    @Test func decodesTextEncodings() throws {
        #expect(DocumentPDFRenderer.decodeText(Data()) == "")
        #expect(DocumentPDFRenderer.decodeText(Data([0xEF, 0xBB, 0xBF]) + Data("BOM 붙은 글".utf8)) == "BOM 붙은 글")
        #expect(DocumentPDFRenderer.decodeText(try #require("UTF-16 글".data(using: .utf16))) == "UTF-16 글")
        #expect(DocumentPDFRenderer.decodeText(try #require("café".data(using: .windowsCP1252))) == "café")
    }

    // MARK: - PDF → 글자

    /// CoreText 로 그린 두 쪽짜리 PDF: 28pt 굵은 제목, 12pt 본문(줄 끝 하이픈 포함), 굵은 소제목, 글머리표·번호 목록,
    /// 한국어 문단, 칸 사이가 넓은 표, 줄 머리의 #, 쪽 번호. 둘째 쪽에는 18pt 제목과 본문.
    @discardableResult
    private func makeStructuredPDF(in directory: URL) throws -> URL {
        let url = directory.appending(path: "structured.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        func draw(_ text: String, _ font: CTFont, _ x: CGFloat, _ y: CGFloat) {
            let string = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
            ])
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        let title = CTFontCreateWithName("Helvetica-Bold" as CFString, 28, nil)
        let body = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let bold = CTFontCreateWithName("Helvetica-Bold" as CFString, 12, nil)
        let korean = CTFontCreateWithName("AppleSDGothicNeo-Regular" as CFString, 12, nil)

        context.beginPDFPage(nil)
        draw("Quarterly Report", title, 72, 700)
        draw("This is the first line of a paragraph that wraps across", body, 72, 660)
        draw("several lines in the PDF and should be joined into one exam-", body, 72, 645)
        draw("ple paragraph by the extractor.", body, 72, 630)
        draw("Summary Points", bold, 72, 600)
        draw("• First bullet item", body, 72, 580)
        draw("• Second bullet item that wraps onto", body, 72, 565)
        draw("a second line", body, 84, 550)
        draw("1. Numbered one", body, 72, 535)
        draw("2. Numbered two", body, 72, 520)
        draw("한국어 문장도 들어갑니다. 줄이 바뀌어도", korean, 72, 490)
        draw("한 문단으로 이어져야 합니다.", korean, 72, 475)
        draw("Name", body, 72, 440); draw("Age", body, 250, 440); draw("City", body, 400, 440)
        draw("Kim Gildong", body, 72, 425); draw("30", body, 250, 425); draw("Seoul", body, 400, 425)
        draw("Lee Mina", body, 72, 410); draw("28", body, 250, 410); draw("Busan", body, 400, 410)
        draw("# not a heading", body, 72, 380)
        draw("1", body, 300, 40)
        context.endPDFPage()

        context.beginPDFPage(nil)
        draw("Second Page Heading", CTFontCreateWithName("Helvetica-Bold" as CFString, 18, nil), 72, 700)
        draw("Body on second page continues here and", body, 72, 670)
        draw("ends here.", body, 72, 655)
        draw("2", body, 300, 40)
        context.endPDFPage()
        context.closePDF()
        return url
    }

    @Test func extractsPlainTextPageByPage() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let url = try makeStructuredPDF(in: directory)
        let text = try PDFTextExtractor.plainText(at: url)
        #expect(text.hasPrefix("Quarterly Report\nThis is the first line"))
        #expect(text.contains("Busan\n# not a heading\n1\n\nSecond Page Heading\n"), "쪽 사이는 빈 줄 하나")
        #expect(text.hasSuffix("ends here.\n2\n"))
    }

    @Test func linesCarryFontSizeBoldnessAndPage() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let lines = try PDFTextExtractor.lines(at: try makeStructuredPDF(in: directory))
        let title = try #require(lines.first)
        #expect(title.text == "Quarterly Report")
        #expect(title.fontSize == 28)
        #expect(title.isBold)
        #expect(title.page == 0)
        let bodyLine = try #require(lines.first { $0.text.hasPrefix("This is the first") })
        #expect(bodyLine.fontSize == 12)
        #expect(!bodyLine.isBold)
        #expect(lines.first { $0.text == "Summary Points" }?.isBold == true)
        let second = try #require(lines.first { $0.text == "Second Page Heading" })
        #expect(second.page == 1)
        #expect(second.fontSize == 18)
        #expect(lines.allSatisfy { !$0.text.isEmpty })
    }

    @Test func markdownRecoversHeadingsListsParagraphsAndTables() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let markdown = try PDFTextExtractor.markdown(at: try makeStructuredPDF(in: directory))
        let expected = """
        # Quarterly Report

        This is the first line of a paragraph that wraps across several lines in the PDF and should be joined into one example paragraph by the extractor.

        ### Summary Points

        - First bullet item
        - Second bullet item that wraps onto a second line

        1. Numbered one
        2. Numbered two

        한국어 문장도 들어갑니다. 줄이 바뀌어도 한 문단으로 이어져야 합니다.

        | Name | Age | City |
        | --- | --- | --- |
        | Kim Gildong | 30 | Seoul |
        | Lee Mina | 28 | Busan |

        \\# not a heading

        ## Second Page Heading

        Body on second page continues here and ends here.

        """
        #expect(markdown == expected)
    }

    @Test func htmlFromPDFIsAStandaloneDocument() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let html = try PDFTextExtractor.html(at: try makeStructuredPDF(in: directory), title: "보고서 <1>")
        #expect(html.hasPrefix("<!DOCTYPE html>"))
        #expect(html.contains("<meta charset=\"utf-8\">"))
        #expect(html.contains("<title>보고서 &lt;1&gt;</title>"))
        #expect(html.contains("<h1>Quarterly Report</h1>"))
        #expect(html.contains("<h3>Summary Points</h3>"))
        #expect(html.contains("<ul>\n<li>First bullet item</li>\n<li>Second bullet item that wraps onto a second line</li>\n</ul>"))
        #expect(html.contains("<ol>\n<li>Numbered one</li>\n<li>Numbered two</li>\n</ol>"))
        #expect(html.contains("<tr><th>Name</th><th>Age</th><th>City</th></tr>"))
        #expect(html.contains("<p># not a heading</p>"))
        #expect(html.contains("<h2>Second Page Heading</h2>"))
        #expect(html.hasSuffix("</body></html>\n"))
    }

    @Test func tableRowsSplitOnWideGaps() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let rows = try PDFTextExtractor.tableRows(at: try makeStructuredPDF(in: directory))
        #expect(rows.contains(["Name", "Age", "City"]))
        #expect(rows.contains(["Kim Gildong", "30", "Seoul"]))
        #expect(rows.contains(["Lee Mina", "28", "Busan"]))
        // 보통 낱말 사이는 나누지 않는다
        #expect(rows.contains(["This is the first line of a paragraph that wraps across"]))
        // 쪽 사이에 빈 행 하나
        let blank = try #require(rows.firstIndex(of: []))
        #expect(rows[blank + 1] == ["Second Page Heading"])
        #expect(rows.filter(\.isEmpty).count == 1)
        // 위치를 모를 때 쓰는 글자 규칙: 탭이나 공백 두 칸 이상
        #expect(PDFTextExtractor.splitCellsByText("a\tb  c d   e") == ["a", "b", "c d", "e"])
    }

    @Test func attributedTextJoinsPages() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let text = try PDFTextExtractor.attributedText(at: try makeStructuredPDF(in: directory))
        #expect(text.string.hasPrefix("Quarterly Report"))
        #expect(text.string.contains("\n\nSecond Page Heading"))
        let font = try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.pointSize == 28)
    }

    @Test func unreadablePDFsThrow() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        // 글자 없는 PDF
        let blank = directory.appending(path: "blank.pdf")
        try DocumentPDFRenderer.renderPlainText("", to: blank, title: "blank")
        #expect(throws: DocumentFormatError.noTextInPDF("blank.pdf")) { try PDFTextExtractor.plainText(at: blank) }
        #expect(throws: DocumentFormatError.noTextInPDF("blank.pdf")) { try PDFTextExtractor.markdown(at: blank) }
        // 암호 PDF
        let locked = directory.appending(path: "locked.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let info: [CFString: Any] = [kCGPDFContextUserPassword: "toktok", kCGPDFContextOwnerPassword: "toktok"]
        let context = try #require(CGContext(locked as CFURL, mediaBox: &box, info as CFDictionary))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        #expect(throws: DocumentFormatError.lockedPDF("locked.pdf")) { try PDFTextExtractor.tableRows(at: locked) }
        // PDF 가 아닌 파일, 없는 파일
        let notPDF = directory.appending(path: "fake.pdf")
        try "not a pdf".write(to: notPDF, atomically: true, encoding: .utf8)
        #expect(throws: DocumentFormatError.cannotParse("fake.pdf")) { try PDFTextExtractor.lines(at: notPDF) }
        #expect(throws: DocumentFormatError.unreadable("none.pdf")) { try PDFTextExtractor.html(at: directory.appending(path: "none.pdf"), title: "x") }
        #expect(DocumentFormatError.lockedPDF("a.pdf").errorDescription == "암호가 걸린 PDF 입니다: a.pdf")
    }

    @Test func blockRulesOnSyntheticLines() {
        // 위치 정보가 없는 줄 (글자 수로 너비를 어림한다)
        func line(_ text: String, size: CGFloat = 12, bold: Bool = false, page: Int = 0) -> PDFTextExtractor.Line {
            PDFTextExtractor.Line(text: text, fontSize: size, isBold: bold, page: page)
        }
        let long = "Lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod"
        let blocks = PDFTextExtractor.blocks(from: [
            line("3"),                                      // 쪽 머리의 쪽 번호 → 버림
            line("Big Title", size: 24),
            line("Second Level", size: 16),
            line(long + " exam-"),
            line("ple and Jean-"),
            line("Paul wrote this."),
            line("New paragraph after a short sentence."),
            line("•"),                                      // 글머리표만 따로 뽑힌 줄
            line("Lonely bullet"),
            line("가. 첫째 항목"),
            line("① 동그라미 번호"),
            line(long + " 런처입니"),                         // 줄을 꽉 채우고 낱자에서 꺾임
            line("다. 이어지는 글입니다."),                      // "다." 는 목록이 아니다
            line("- 4 -"),                                  // 쪽 끝의 쪽 번호 → 버림
            line("Next page text.", page: 1),
        ])
        #expect(blocks == [
            .heading(level: 1, text: "Big Title"),
            .heading(level: 2, text: "Second Level"),
            .paragraph(long + " example and Jean-Paul wrote this."),
            .paragraph("New paragraph after a short sentence."),
            .listItem(ordered: false, number: 0, text: "Lonely bullet"),
            .listItem(ordered: false, number: 0, text: "가. 첫째 항목"),
            .listItem(ordered: false, number: 0, text: "① 동그라미 번호"),
            .paragraph(long + " 런처입니 다. 이어지는 글입니다."),
            .paragraph("Next page text."),
        ])
        #expect(PDFTextExtractor.joinLines(["日本語の", "文章です"]) == "日本語の文章です")
        #expect(PDFTextExtractor.joinLines(["soft\u{00AD}", "hyphen"]) == "softhyphen")
        #expect(PDFTextExtractor.endsSentence("끝났다.”"))
        #expect(!PDFTextExtractor.endsSentence("and so"))
        #expect(PDFTextExtractor.listMarker("2024. 10. 22. 회의") == nil, "네 자리 숫자는 날짜")
        #expect(PDFTextExtractor.listMarker("12) twelve")?.number == 12)
        #expect(PDFTextExtractor.listMarker("-3 degrees") == nil)
    }

    // MARK: - HTML → Markdown

    nonisolated static let htmlCases: [(String, String)] = [
        // 제목과 글자 꾸밈
        ("<h1>Title</h1><h3>Sub <em>it</em></h3>", "# Title\n\n### Sub *it*\n"),
        ("<p>Hello <b>bold</b>, <i>it</i> and <del>gone</del> <code>x &lt; y</code></p>", "Hello **bold**, *it* and ~~gone~~ `x < y`\n"),
        ("<p>a<strong> spaced </strong>b <b><b>nested</b></b></p>", "a **spaced** b **nested**\n"),
        ("<p>one<br>two</p>", "one  \ntwo\n"),
        // 목록
        ("<ul><li>one</li><li>two<ul><li>nested</li></ul></li></ul>", "- one\n- two\n  - nested\n"),
        ("<ol start=\"3\"><li>three</li><li>four<ol><li>deep</li></ol></li></ol>", "3. three\n4. four\n   1. deep\n"),
        ("<ol><li><p>para</p><p>second</p></li><li value=\"7\">seven</li></ol>", "1. para\n\n   second\n7. seven\n"),
        // 링크와 그림
        ("<p><a href=\"https://example.com\">https://example.com</a> and <a href=\"https://x.com/a b\" title=\"T\">x</a></p>",
         "https://example.com and [x](https://x.com/a%20b \"T\")\n"),
        ("<p><img src=\"a.png\" alt=\"Alt [x]\"> <a href=\"javascript:void(0)\">js</a></p>", "![Alt \\[x\\]](a.png) js\n"),
        // 코드 블록 (안의 빈 줄·들여쓰기는 그대로)
        ("<pre><code class=\"language-swift\">let x = 1 &lt; 2\n    indented\n\n\nend</code></pre>",
         "```swift\nlet x = 1 < 2\n    indented\n\n\nend\n```\n"),
        ("<pre>a ``` b\n```</pre>", "````\na ``` b\n```\n````\n"),
        ("<p>inline <code>a`b</code></p>", "inline ``a`b``\n"),
        // 표
        ("<table><tr><th>Name</th><th align=\"right\">Age</th></tr><tr><td>Kim | Lee</td><td>30</td></tr><tr><td colspan=\"2\">wide</td></tr></table>",
         "| Name | Age |\n| --- | ---: |\n| Kim \\| Lee | 30 |\n| wide |  |\n"),
        // 인용, 정의 목록
        ("<blockquote><p>q1</p><blockquote><p>q2</p></blockquote></blockquote>", "> q1\n>\n> > q2\n"),
        ("<dl><dt>Term</dt><dd>Definition</dd></dl>", "**Term**  \n  Definition\n"),
        // 엔티티, 공백, 이스케이프
        ("<p>&amp; &lt;tag&gt; &copy; &quot;q&quot; caf&eacute;</p>", "& \\<tag> © \"q\" café\n"),
        ("<p>  lots   of\n\n whitespace\t here  </p>", "lots of whitespace here\n"),
        ("<p>1. not a list</p><p># not heading</p><p>snake_case _under_ *star* [x]</p>",
         "1\\. not a list\n\n\\# not heading\n\nsnake_case \\_under\\_ \\*star\\* \\[x\\]\n"),
        // 버리는 것과 투명한 그릇, HTML5 태그
        ("<html><head><title>t</title><style>p{}</style><script>var a=1;</script></head><body><noscript>ns</noscript><section><h2>Sec</h2><article>art <mark>m</mark></article></section><hr><p>after</p></body></html>",
         "## Sec\n\nart m\n\n---\n\nafter\n"),
        ("<div>div text<div>inner</div>tail</div>", "div text\n\ninner\n\ntail\n"),
        ("<p>a</p><p></p><p> </p><div></div><p>b</p>", "a\n\nb\n"),
        // 조각, 빈 입력, 한국어
        ("plain text only", "plain text only\n"),
        ("", ""),
        ("   \n ", ""),
        ("<p>안녕하세요 <strong>톡톡</strong></p>", "안녕하세요 **톡톡**\n"),
    ]

    @Test(arguments: htmlCases)
    func htmlToMarkdown(_ html: String, _ expected: String) {
        #expect(HTMLToMarkdown.convert(html) == expected)
    }

    @Test func markdownEscapingHelpers() {
        #expect(HTMLToMarkdown.escapeLineStart("- item") == "\\- item")
        #expect(HTMLToMarkdown.escapeLineStart("-3 degrees") == "-3 degrees")
        #expect(HTMLToMarkdown.escapeLineStart("2) two") == "2\\) two")
        #expect(HTMLToMarkdown.escapeLineStart("---") == "\\---")
        #expect(HTMLToMarkdown.escapeLineStart("> quote") == "\\> quote")
        #expect(HTMLToMarkdown.escapeText("a ~~b~~ ~c &amp; &x") == "a \\~\\~b\\~\\~ ~c \\&amp; &x")
        #expect(HTMLToMarkdown.decodeEntities("&lt;&#65;&#x42;&unknown;") == "<AB&unknown;")
    }

    // MARK: - 텍스트 클리핑

    private func writeClipping(_ items: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["UTI-Data": items], format: .binary, options: 0)
        try data.write(to: url)
    }

    @Test func readsModernClippings() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }

        // UTF-8 글 (끝의 NUL 은 지운다)
        let utf8 = directory.appending(path: "utf8.textClipping")
        try writeClipping(["public.utf8-plain-text": Data("클리핑 글\u{0}".utf8)], to: utf8)
        #expect(try TextClipping.read(utf8) == TextClipping.Contents(plainText: "클리핑 글", rtf: nil, html: nil))
        #expect(try TextClipping.plainText(utf8) == "클리핑 글")
        #expect(try DocumentPDFRenderer.attributedString(contentsOf: utf8).string == "클리핑 글")

        // RTF 만 있는 클리핑
        let rich = NSAttributedString(string: "RTF 클리핑", attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
        let rtfData = try #require(rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]))
        let rtf = directory.appending(path: "rtf.textClipping")
        try writeClipping(["public.rtf": rtfData], to: rtf)
        let contents = try TextClipping.read(rtf)
        #expect(contents.plainText == nil)
        #expect(contents.rtf == rtfData)
        #expect(try TextClipping.plainText(rtf) == "RTF 클리핑")
        let attributed = try DocumentPDFRenderer.attributedString(contentsOf: rtf)
        #expect((attributed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 14)

        // UTF-16 (BOM 없음 = little endian), 문자열 값, HTML 만 있는 클리핑
        let utf16 = directory.appending(path: "utf16.textClipping")
        try writeClipping(["public.utf16-plain-text": try #require("유니코드 16".data(using: .utf16LittleEndian))], to: utf16)
        #expect(try TextClipping.plainText(utf16) == "유니코드 16")
        let stringValue = directory.appending(path: "string.textClipping")
        try writeClipping(["public.utf8-plain-text": "문자열 값"], to: stringValue)
        #expect(try TextClipping.read(stringValue).plainText == "문자열 값")
        let html = directory.appending(path: "html.textClipping")
        try writeClipping(["public.html": Data("<p>웹 <b>클리핑</b></p>".utf8)], to: html)
        #expect(try TextClipping.read(html).html == "<p>웹 <b>클리핑</b></p>")
        #expect(try TextClipping.plainText(html) == "웹 클리핑")
    }

    /// 고전 리소스 포크: [머리말 16][빈 칸][데이터: 길이 4 + 내용 …][맵: 28 + 형식 목록 + 참조 목록]
    private func resourceFork(_ resources: [(type: String, data: Data)]) -> Data {
        func be16(_ value: Int) -> Data { Data([UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]) }
        func be32(_ value: Int) -> Data { Data([UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]) }
        var dataArea = Data()
        var offsets: [Int] = []
        for resource in resources {
            offsets.append(dataArea.count)
            dataArea.append(be32(resource.data.count))
            dataArea.append(resource.data)
        }
        let dataStart = 256
        let typeListSize = 2 + resources.count * 8
        var map = Data(count: 24)
        map.append(be16(28))
        map.append(be16(28 + typeListSize + resources.count * 12))
        map.append(be16(resources.count - 1))
        for (index, resource) in resources.enumerated() {
            map.append(resource.type.data(using: .macOSRoman)!)
            map.append(be16(0))
            map.append(be16(typeListSize + index * 12))
        }
        for (index, _) in resources.enumerated() {
            map.append(be16(128 + index))
            map.append(be16(0xFFFF))
            map.append(be32(offsets[index]))
            map.append(Data(count: 4))
        }
        var fork = be32(dataStart) + be32(dataStart + dataArea.count) + be32(dataArea.count) + be32(map.count)
        fork.append(Data(count: dataStart - 16))
        fork.append(dataArea)
        fork.append(map)
        return fork
    }

    @Test func readsLegacyResourceForkClippings() throws {
        let rtfText = NSAttributedString(string: "옛 RTF")
        let rtfData = try #require(rtfText.rtf(from: NSRange(location: 0, length: rtfText.length), documentAttributes: [:]))
        let fork = resourceFork([
            ("TEXT", try #require("Mac Roman caf\u{e9}".data(using: .macOSRoman))),
            ("utf8", Data("옛 클리핑 글\u{0}".utf8)),
            ("RTF ", rtfData),
        ])
        let parsed = TextClipping.parseResourceFork(fork)
        #expect(Set(parsed.keys) == ["TEXT", "utf8", "RTF "])
        let contents = try #require(TextClipping.resourceForkContents(fork))
        #expect(contents.plainText == "옛 클리핑 글", "utf8 이 TEXT 보다 먼저")
        #expect(contents.rtf == rtfData)
        #expect(TextClipping.resourceForkContents(resourceFork([("TEXT", try #require("caf\u{e9}".data(using: .macOSRoman)))]))?.plainText == "caf\u{e9}")
        #expect(TextClipping.resourceForkContents(resourceFork([("ut16", try #require("유니코드".data(using: .utf16BigEndian)))]))?.plainText == "유니코드")
        // 망가진 포크는 비어 있는 결과
        #expect(TextClipping.parseResourceFork(Data([0, 0, 1, 0, 0xFF, 0xFF, 0xFF, 0xFF])).isEmpty)
        #expect(TextClipping.parseResourceFork(fork.prefix(300)).isEmpty)

        // 실제 파일: 데이터 포크는 비고 내용은 리소스 포크에
        let directory = try makeDirectory()
        defer { remove(directory) }
        let url = directory.appending(path: "legacy.textClipping")
        try Data().write(to: url)
        try fork.write(to: TextClipping.resourceForkURL(of: url))
        #expect(try TextClipping.read(url).plainText == "옛 클리핑 글")
        #expect(try TextClipping.plainText(url) == "옛 클리핑 글")
    }

    @Test func unreadableClippingsThrow() throws {
        let directory = try makeDirectory()
        defer { remove(directory) }
        let garbage = directory.appending(path: "garbage.textClipping")
        try Data([0x01, 0x02, 0x03]).write(to: garbage)
        #expect(throws: DocumentFormatError.emptyClipping("garbage.textClipping")) { try TextClipping.read(garbage) }
        let empty = directory.appending(path: "empty.textClipping")
        try writeClipping([:], to: empty)
        #expect(throws: DocumentFormatError.emptyClipping("empty.textClipping")) { try TextClipping.plainText(empty) }
        #expect(throws: DocumentFormatError.unreadable("none.textClipping")) {
            try TextClipping.read(directory.appending(path: "none.textClipping"))
        }
    }
}
