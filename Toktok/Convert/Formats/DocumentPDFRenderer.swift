import AppKit
import CoreGraphics
import CoreText
import Foundation
import UniformTypeIdentifiers

/// 문서 → PDF (내장 변환, F-31). pandoc·LibreOffice 없이 AppKit 텍스트 시스템만으로 만든다.
///
/// 흐름: 문서를 `NSAttributedString` 으로 읽고(`load`) → TextKit 1 로 쪽을 나눠
/// → 쪽마다 CGContext PDF 에 그린다(`render`). 첨부 이미지(NSTextAttachment)와 표(NSTextTable)도 그대로 그려진다.
/// DOCX·ODT·RTF 의 그림은 AppKit 이 버리므로 `DocumentPictures` 가 따로 꺼내 제자리에 놓는다.
/// 웹 아카이브는 아카이브에 든 것만 쓴다: 받은 아카이브가 가리키는 이 Mac 의 파일이나 원격 그림은 싣지 않는다 (`WebArchiveLoader`).
///
/// 규칙
/// - 읽기는 확장자로 문서 종류를 정한다 (txt/text/md → 일반 텍스트, rtf, rtfd, doc, docx, odt, html/htm/xhtml, webarchive, textClipping).
///   확장자가 낯설면 UTType 이 일반 텍스트·RTF·HTML 을 따르는지 본다.
/// - HTML·웹 아카이브 읽기는 WebKit 을 거치므로 메인 스레드에서만 된다 → 읽기 함수는 @MainActor.
/// - 그리기(`render`)는 NSApp·뷰를 건드리지 않으므로 메인 스레드 밖에서 불러도 된다 (긴 문서는 runDetached 로).
/// - 화면이 다크 모드여도 PDF 는 밝은 종이 기준(aqua)으로 그린다: textColor 같은 동적 색은 검은 글자가 된다.
enum DocumentPDFRenderer {
    /// 쪽 모양 (단위: 포인트). 여백 안쪽이 본문 영역이고, 쪽 번호는 아래 여백 가운데에 "n / 전체" 로 작게 찍는다.
    struct PageStyle: Sendable {
        var pageSize: CGSize
        var margins: NSEdgeInsets
        var pageNumbers: Bool

        init(
            pageSize: CGSize,
            margins: NSEdgeInsets = NSEdgeInsets(top: 56, left: 56, bottom: 56, right: 56),
            pageNumbers: Bool = true
        ) {
            self.pageSize = pageSize
            self.margins = margins
            self.pageNumbers = pageNumbers
        }

        /// A4 (210 × 297 mm), 여백 56pt(약 2cm), 쪽 번호 있음
        static let a4 = PageStyle(pageSize: CGSize(width: 595.28, height: 841.89))
        /// US Letter (8.5 × 11 in), 여백 56pt, 쪽 번호 있음
        static let letter = PageStyle(pageSize: CGSize(width: 612, height: 792))

        /// 본문 영역 크기. 여백이 쪽보다 커도 최소 36pt 는 남긴다 (글자가 한 줄도 안 들어가는 쪽을 끝없이 만들지 않게).
        var contentSize: CGSize {
            CGSize(
                width: max(36, pageSize.width - margins.left - margins.right),
                height: max(36, pageSize.height - margins.top - margins.bottom)
            )
        }
    }

    /// 일반 텍스트의 본문 글꼴 크기
    static let bodyFontSize: CGFloat = 12
    /// 쪽 번호 글꼴 크기
    static let footerFontSize: CGFloat = 8

    // MARK: - 읽기

    /// 확장자로 정한 원본 문서 종류
    enum SourceKind: Sendable, Equatable {
        case plainText, rtf, rtfd, doc, docx, odt, html, webArchive, textClipping
    }

    /// 확장자(대소문자 무시) → 문서 종류. 모르는 확장자는 UTType 으로 한 번 더 본다. 둘 다 아니면 nil.
    static func sourceKind(for url: URL) -> SourceKind? {
        switch url.pathExtension.lowercased() {
        case "txt", "text", "md", "markdown": return .plainText
        case "rtf": return .rtf
        case "rtfd": return .rtfd
        case "doc": return .doc
        case "docx": return .docx
        case "odt": return .odt
        case "html", "htm", "xhtml": return .html
        case "webarchive": return .webArchive
        case "textclipping": return .textClipping
        default: break
        }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .rtfd) || type.conforms(to: .flatRTFD) { return .rtfd }
        if type.conforms(to: .rtf) { return .rtf }
        if type.conforms(to: .html) { return .html }
        if type.conforms(to: .webArchive) { return .webArchive }
        if type.conforms(to: .plainText) { return .plainText }
        return nil
    }

    /// 읽은 문서
    struct LoadedDocument {
        var text: NSAttributedString
        /// 넣지 못한 그림이 있으면 사용자에게 알릴 말
        var pictureNote: String?
    }

    /// AppKit 이 읽을 수 있는 문서 → 속성 문자열 (`load` 참고. 빠진 그림 안내는 버린다)
    @MainActor
    static func attributedString(contentsOf url: URL) throws -> NSAttributedString {
        try load(url, pictures: preparePictures(url)).text
    }

    /// 문서 속 그림을 미리 꺼낸다 (웹 아카이브는 든 것의 목록). 압축과 그림을 푸는 일이라 메인 스레드 밖에서 부른다. 해당 없는 형식이면 nil.
    static func preparePictures(_ url: URL) -> DocumentPictures.Preparation? {
        sourceKind(for: url).flatMap { DocumentPictures.prepare(url, kind: $0) }
    }

    /// AppKit 이 읽을 수 있는 문서 → 속성 문자열과 빠진 그림 안내.
    /// - 일반 텍스트: UTF-8 이 아니면 인코딩을 추측(BOM, CP949/EUC-KR, Shift-JIS, Windows-1252 …)해 시스템 12pt 로 꾸민다.
    /// - HTML: 글자를 먼저 문자열로 읽어(인코딩 추측) `attributedString(html:baseURL:)` 로 넘긴다. 상대 경로 이미지는 파일 옆 폴더 기준.
    /// - RTF/RTFD/DOC/DOCX/ODT/웹 아카이브: `NSAttributedString` 에 종류를 명시해 읽는다. `pictures`(`preparePictures` 의 결과)가 있으면
    ///   표식을 끼운 문서를 대신 읽고 표식을 그림으로 바꾼다. 그 문서를 읽지 못하면 원래 파일을 읽는다.
    /// - 텍스트 클리핑: RTF 가 있으면 RTF, 없으면 HTML, 없으면 일반 텍스트.
    @MainActor
    static func load(_ url: URL, pictures: DocumentPictures.Preparation?) throws -> LoadedDocument {
        let name = url.lastPathComponent
        guard let kind = sourceKind(for: url) else { throw DocumentFormatError.unsupportedType(name) }
        guard FileManager.default.fileExists(atPath: url.path) else { throw DocumentFormatError.unreadable(name) }
        switch kind {
        case .plainText:
            return LoadedDocument(text: plainAttributedString(try readText(url)))
        case .html:
            return LoadedDocument(text: try attributedString(html: try readText(url), baseURL: url.deletingLastPathComponent()))
        case .textClipping:
            let contents = try TextClipping.read(url)
            if let rtf = contents.rtf {
                let pictures = DocumentPictures.prepareRTF(rtf)
                if let document = read(pictures, as: .rtf), document.text.length > 0 { return document }
                if let text = NSAttributedString(rtf: rtf, documentAttributes: nil), text.length > 0 {
                    return LoadedDocument(text: text, pictureNote: pictures?.noteWhenUnused)
                }
            }
            if let html = contents.html, let text = try? attributedString(html: html, baseURL: nil), text.length > 0 {
                return LoadedDocument(text: text)
            }
            if let plain = contents.plainText { return LoadedDocument(text: plainAttributedString(plain)) }
            throw DocumentFormatError.emptyClipping(name)
        case .rtf, .rtfd, .doc, .docx, .odt, .webArchive:
            let type: NSAttributedString.DocumentType
            switch kind {
            case .rtf: type = .rtf
            case .rtfd: type = .rtfd
            case .doc: type = .docFormat
            case .docx: type = .officeOpenXML
            case .odt: type = .openDocument
            default: type = .webArchive
            }
            if let document = read(pictures, as: type) { return document }
            do {
                if kind == .webArchive { return try webArchive(url, pictures: pictures) }
                let text = try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil)
                return LoadedDocument(text: text, pictureNote: kind == .doc ? DocumentPictures.noteForLegacyWord(url) : pictures?.noteWhenUnused)
            } catch {
                guard FileManager.default.isReadableFile(atPath: url.path) else { throw DocumentFormatError.unreadable(name) }
                throw DocumentFormatError.cannotParse(name)
            }
        }
    }

    /// 표식을 끼운 문서를 읽어 그림을 놓는다. 읽지 못하면 nil.
    @MainActor
    private static func read(_ pictures: DocumentPictures.Preparation?, as type: NSAttributedString.DocumentType) -> LoadedDocument? {
        guard case .ready(let prepared) = pictures,
              let text = try? NSAttributedString(data: prepared.data, options: [.documentType: type], documentAttributes: nil) else { return nil }
        let placed = DocumentPictures.place(prepared, in: text)
        return LoadedDocument(text: placed.text, pictureNote: DocumentPictures.note(missing: placed.missing))
    }

    /// 웹 아카이브를 읽는다. 아카이브 밖을 가리키는 그림은 빼고 센다. `pictures` 에 목록이 없으면 여기서 읽는다.
    @MainActor
    private static func webArchive(_ url: URL, pictures: DocumentPictures.Preparation?) throws -> LoadedDocument {
        let contents = if case .archive(let prepared) = pictures { prepared } else { try WebArchiveContents(url) }
        let loader = WebArchiveLoader(contents)
        let text = NSMutableAttributedString(attributedString: try NSAttributedString(
            url: url, options: [.documentType: NSAttributedString.DocumentType.webArchive, .webResourceLoadDelegate: loader], documentAttributes: nil
        ))
        let missing = loader.removeOutsideAttachments(from: text)
        return LoadedDocument(text: text, pictureNote: DocumentPictures.note(missing: missing))
    }

    /// HTML 문자열 → 속성 문자열. 글자는 UTF-8 로 넘기고 인코딩을 명시하므로 `<meta charset>` 보다 이 문자열이 우선한다.
    /// 원격 이미지가 늦게 오면 10초에서 끊는다. WebKit 을 쓰므로 메인 스레드 전용.
    @MainActor
    static func attributedString(html: String, baseURL: URL?) throws -> NSAttributedString {
        let data = Data(html.utf8)
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
            .timeout: 10,
        ]
        if let baseURL { options[.baseURL] = baseURL }
        do {
            return try NSAttributedString(data: data, options: options, documentAttributes: nil)
        } catch {
            throw DocumentFormatError.cannotParse("HTML")
        }
    }

    /// 일반 텍스트 → 본문 글꼴(시스템 12pt, 줄 간격 3pt, 검은 글자)의 속성 문자열. 줄바꿈은 \n 으로 맞춘다.
    static func plainAttributedString(_ text: String) -> NSAttributedString {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let result = NSMutableAttributedString(string: normalized, attributes: bodyAttributes())
        // 표 하나 때문에 다른 문단까지 글꼴이 바뀌지 않게 빈 줄로 나뉜 덩이마다 본다. 머리줄과 합계처럼 떨어진 줄은 이웃한 덩이와 함께 센다.
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        let blocks = lines.split(whereSeparator: { $0.allSatisfy(\.isWhitespace) }), counts = blocks.map(alignedLineCount)
        for (index, block) in blocks.enumerated() where counts[index] > 0 {
            guard counts[max(index - 1, 0)...min(index + 1, counts.count - 1)].reduce(0, +) > 1, let first = block.first, let last = block.last else { continue }
            let range = first.startIndex..<last.endIndex
            result.replaceCharacters(in: NSRange(range, in: normalized), with: alignedAttributedString(String(normalized[range])))
        }
        return result
    }

    /// 빈칸이나 선 문자로 맞춘 줄의 수 (표, 상자 그림). 글자마다 너비가 다른 글꼴로 그리면 어긋난다. 둘이 넘으면 더 세지 않는다.
    /// 한 줄만으로는 모른다: 서명란("성명    (인)")이나 가로줄일 수 있다. 두 칸씩 띄운 줄이 함께 있으면 표로 본다 (`ls -l`).
    static func alignedLineCount(_ lines: some Sequence<Substring>) -> Int {
        let count = { (pattern: Regex<Substring>) in lines.lazy.filter { $0.contains(pattern) }.prefix(2).reduce(0) { count, _ in count + 1 } }
        let aligned = count(/\S {3,}\S|[\u{2500}-\u{257F}]{3}/)
        guard aligned == 1 else { return aligned }
        // 번호·글머리표·"이름표:" 바로 뒤와 문장 끝의 빈칸은 칸을 맞춘 것이 아니다
        let isOnlyMark = count(/^\s*(?:[-*+•·○●□■▪◦※]|\(?\w{1,4}[.)]|[^\s:]+:) {3,}(?!.*\S {3,}\S)/) == 1
        return max(isOnlyMark ? 0 : 1, count(/[^\s.?!] {2,}\S/) > 1 ? 2 : 0)
    }

    /// 너비가 같은 글꼴로. 한글·한자·가나는 로마자 두 칸이 되게 자간을 더한다.
    private static func alignedAttributedString(_ text: String) -> NSAttributedString {
        let latin = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular), wide = NSFont.systemFont(ofSize: 11)
        let width = { (character: String, font: NSFont) in NSAttributedString(string: character, attributes: [.font: font]).size().width }
        let spacing = 2 * width("0", latin) - width("한", wide)
        let result = NSMutableAttributedString(string: text, attributes: bodyAttributes(font: latin))
        for match in text.matches(of: /[\u{1100}-\u{115F}\u{2E80}-\u{A4CF}\u{AC00}-\u{D7A3}\u{FF01}-\u{FF60}]+/) {
            result.addAttributes([.font: wide, .kern: spacing], range: NSRange(match.range, in: text))
        }
        return result
    }

    /// 일반 텍스트 본문의 속성. 한글은 낱자가 아니라 어절 단위로 줄을 바꾼다 (hangulWordPriority).
    static func bodyAttributes(font: NSFont = .systemFont(ofSize: bodyFontSize)) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineBreakStrategy = [.standard, .hangulWordPriority]
        return [
            .font: font,
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraph,
        ]
    }

    /// 텍스트 파일 읽기. 실패하면 DocumentFormatError (읽기 실패 / 인코딩 모름).
    static func readText(_ url: URL) throws -> String {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw DocumentFormatError.unreadable(url.lastPathComponent)
        }
        guard let text = decodeText(data) else { throw DocumentFormatError.unknownEncoding(url.lastPathComponent) }
        return text
    }

    /// 바이트 → 문자열. 순서: BOM(UTF-8/16/32) → UTF-8 → 인코딩 추측(한국어 우선 CP949·EUC-KR, 그다음 Shift-JIS·Windows-1252·Mac Roman).
    /// 빈 데이터는 빈 문자열. 어느 것도 손실 없이 풀리지 않으면 nil.
    static func decodeText(_ data: Data) -> String? {
        if data.isEmpty { return "" }
        let bytes = [UInt8](data.prefix(4))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        if bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]) || bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]) {
            return String(data: data, encoding: .utf32)
        }
        if bytes.starts(with: [0xFE, 0xFF]) || bytes.starts(with: [0xFF, 0xFE]) { return String(data: data, encoding: .utf16) }
        if let text = String(data: data, encoding: .utf8) { return text }

        let suggested: [String.Encoding] = [
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue))),
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.EUC_KR.rawValue))),
            .shiftJIS, .windowsCP1252, .macOSRoman,
        ]
        var converted: NSString?
        var lossy = ObjCBool(false)
        let detected = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: suggested.map(\.rawValue),
                .allowLossyKey: false,
                .likelyLanguageKey: "ko",
            ],
            convertedString: &converted,
            usedLossyConversion: &lossy
        )
        if detected != 0, let converted, !lossy.boolValue { return converted as String }
        for encoding in suggested {
            if let text = String(data: data, encoding: encoding) { return text }
        }
        return nil
    }

    // MARK: - 그리기

    /// 속성 문자열 → PDF 파일.
    ///
    /// - 쪽 나누기는 `DocumentPageLayout` (TextKit 1). 표의 행은 통째로 옮기고, 한 쪽보다 긴 행과 여러 행에 걸친 칸만 줄 사이에서 나눈다.
    /// - 본문 영역보다 큰 첨부 이미지는 비율을 지켜 줄인다 (쪽보다 큰 이미지는 어느 쪽에도 들어가지 못하므로).
    /// - 쪽마다 CGContext 를 뒤집어 NSGraphicsContext(flipped: true) 로 감싸고 배경(표 테두리·문단 배경) → 글리프 순으로 그린다.
    /// - 제목은 PDF 정보 사전의 Title 로, 만든 이(Creator)는 "톡톡".
    /// - 빈 문자열은 빈 쪽 하나(쪽 번호 없음).
    /// - 메인 스레드가 아니어도 된다. 같은 `text` 를 다른 스레드에서 동시에 고치지만 않으면 된다.
    static func render(_ text: NSAttributedString, to url: URL, title: String, style: PageStyle = .a4) throws {
        let name = url.lastPathComponent
        let contentSize = style.contentSize
        let storage = NSTextStorage(attributedString: text)
        prepareAttachments(in: storage, maxSize: CGSize(width: contentSize.width, height: contentSize.height * LineFittingAttachment.maximumPageShare))

        let layout = DocumentPageLayout(storage, contentSize: contentSize)

        var mediaBox = CGRect(origin: .zero, size: style.pageSize)
        let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "톡톡"]
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, info as CFDictionary) else {
            throw DocumentFormatError.cannotCreatePDF(name)
        }
        let pageCount = max(1, layout.pages.count)
        let origin = CGPoint(x: style.margins.left, y: style.margins.top)
        let drawPages = {
            for index in 0..<pageCount {
                autoreleasepool {
                    context.beginPDFPage(nil)
                    defer { context.endPDFPage() }
                    guard index < layout.pages.count else { return }

                    context.saveGState()
                    context.translateBy(x: 0, y: style.pageSize.height)
                    context.scaleBy(x: 1, y: -1)
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                    layout.draw(layout.pages[index], at: origin, pageWidth: style.pageSize.width)
                    NSGraphicsContext.restoreGraphicsState()
                    context.restoreGState()

                    if style.pageNumbers {
                        drawFooter("\(index + 1) / \(pageCount)", in: context, style: style)
                    }
                }
            }
        }
        if let paper = NSAppearance(named: .aqua) {
            paper.performAsCurrentDrawingAppearance(drawPages)
        } else {
            drawPages()
        }
        context.closePDF()
        guard FileManager.default.fileExists(atPath: url.path) else { throw DocumentFormatError.cannotCreatePDF(name) }
    }

    /// 일반 문자열 → PDF (본문 글꼴은 `bodyAttributes()`)
    static func renderPlainText(_ text: String, to url: URL, title: String, style: PageStyle = .a4) throws {
        try render(plainAttributedString(text), to: url, title: title, style: style)
    }

    /// 쪽 번호: 아래 여백의 가운데, 작은 회색 글자. CoreText 로 그린다 (뒤집지 않은 PDF 좌표).
    private static func drawFooter(_ text: String, in context: CGContext, style: PageStyle) {
        let font = CTFontCreateUIFontForLanguage(.system, footerFontSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, footerFontSize, nil)
        let string = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.45, alpha: 1),
        ])
        let line = CTLineCreateWithAttributedString(string)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let left = style.margins.left
        let contentWidth = style.contentSize.width
        let baseline = max(6, style.margins.bottom / 2 - footerFontSize / 3)
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: left + (contentWidth - width) / 2, y: baseline)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// 배치하기 전에 첨부를 손본다. 바꿀 것만 새 첨부(그림 + bounds)로 바꿔 끼우고, 그림을 알 수 없는 첨부는 그대로 둔다.
    /// - 본문 영역보다 큰 그림은 비율을 지켜 줄인다. RTFD·HTML 에서 읽은 첨부는 NSTextAttachmentCell 이 그림을 원래 크기로
    ///   그리고 bounds 를 보지 않으므로, 큰 첨부는 셀 없는 새 첨부로 바꿔야 줄어든다.
    /// - 데이터만 든 첨부(셀도 `image` 도 없음, `NSTextAttachment(data:ofType:)`)는 크기와 상관없이 그림을 풀어 `image` 로 쥐게 한다.
    ///   그대로 두면 AppKit 이 배치 중에 푼 그림을 자기 NSCache 에만 맡긴다. 앱이 메모리 압박 경고를 받은 뒤에 만들어진
    ///   NSCache 는 넣은 것을 바로 버리므로, AppKit 이 이미 해제된 NSImage 에 `size` 를 보내 충돌한다.
    /// - 첨부 객체는 원본 속성 문자열과 공유되므로 고치지 않고 새로 만든다 (호출한 쪽의 문서가 바뀌지 않게).
    /// - 그림이 든 문단은 줄 높이 제한을 푼다 (`makeRoom`).
    static func prepareAttachments(in storage: NSTextStorage, maxSize: CGSize) {
        guard storage.length > 0 else { return }
        var replacements: [(NSRange, NSTextAttachment)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            // LineFittingAttachment 는 제 그림을 쥐고 있고 스스로 줄어든다
            guard let attachment = value as? NSTextAttachment, !(attachment is LineFittingAttachment),
                  let replacement = replacement(for: attachment, maxSize: maxSize) else { return }
            replacements.append((range, replacement))
        }
        for (range, attachment) in replacements {
            storage.addAttribute(.attachment, value: attachment, range: range)
        }

        var heights: [(Int, CGFloat)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            heights.append((range.location, placedSize(of: attachment)?.height ?? 0))
        }
        for (location, height) in heights { makeRoom(for: height, at: location, in: storage) }
    }

    /// 줄 높이가 고정이거나 배수인 문단에서는 그림 줄도 그 높이가 되어, 윗글을 덮거나 쪽 밖으로 잘린다. 그림이 든 문단만 푼다.
    private static func makeRoom(for height: CGFloat, at location: Int, in text: NSMutableAttributedString) {
        let paragraph = (text.string as NSString).paragraphRange(for: NSRange(location: location, length: 1))
        var changes: [(NSRange, NSParagraphStyle)] = []
        text.enumerateAttributes(in: paragraph) { attributes, range, _ in
            guard let style = attributes[.paragraphStyle] as? NSParagraphStyle else { return }
            let font = attributes[.font] as? NSFont
            let textHeight = font.map { $0.ascender - $0.descender + $0.leading } ?? 0
            let isFixed = style.maximumLineHeight > 0 && style.maximumLineHeight < height
            // 글자만 한 그림은 글줄과 같이 늘고 줄어도 된다
            let isScaled = style.lineHeightMultiple > 0 && style.lineHeightMultiple != 1 && height > textHeight
            guard isFixed || isScaled, let relaxed = style.mutableCopy() as? NSMutableParagraphStyle else { return }
            if isFixed { relaxed.maximumLineHeight = 0 }
            if isScaled {
                // 글줄 사이는 배수만큼 그대로 벌린다
                relaxed.lineSpacing += max(0, style.lineHeightMultiple - 1) * textHeight
                relaxed.lineHeightMultiple = 0
            }
            changes.append((range, relaxed))
        }
        for (range, style) in changes { text.addAttribute(.paragraphStyle, value: style, range: range) }
    }

    /// 첨부가 그려지는 크기. 셀이 있으면 `bounds` 가 아니라 셀의 그림 크기로 그린다.
    static func placedSize(of attachment: NSTextAttachment) -> CGSize? {
        if let image = (attachment.attachmentCell as? NSTextAttachmentCell)?.image { return image.size }
        let placed = attachment.bounds.size
        return placed.width > 0 && placed.height > 0 ? placed : image(of: attachment)?.size
    }

    /// 바꿔 끼울 첨부. 그대로 써도 되면(제 그림을 쥐고 있고 본문 영역에 들어감) nil.
    private static func replacement(for attachment: NSTextAttachment, maxSize: CGSize) -> NSTextAttachment? {
        let cellImage = (attachment.attachmentCell as? NSTextAttachmentCell)?.image
        guard let image = cellImage ?? image(of: attachment), let size = placedSize(of: attachment) else { return nil }
        guard size.width > 0, size.height > 0 else { return nil }

        let scale = min(1, maxSize.width / size.width, maxSize.height / size.height)
        let holdsItsImage = attachment.attachmentCell != nil || attachment.image != nil
        if scale == 1, holdsItsImage { return nil }

        let replacement = LineFittingAttachment()
        replacement.image = image
        replacement.bounds = scale == 1
            ? CGRect(origin: attachment.bounds.origin, size: size)
            : CGRect(x: 0, y: 0, width: (size.width * scale).rounded(.down), height: (size.height * scale).rounded(.down))
        return replacement
    }

    /// 첨부의 그림: image → 파일 내용(fileWrapper, contents) 순
    private static func image(of attachment: NSTextAttachment) -> NSImage? {
        if let image = attachment.image, image.size.width > 0 { return image }
        // 폴더 래퍼에 regularFileContents 를 물으면 예외가 난다
        let wrapper = attachment.fileWrapper.flatMap { $0.isRegularFile ? $0 : nil }
        return (wrapper?.regularFileContents ?? attachment.contents).flatMap(NSImage.init(data:))
    }
}

/// 줄에 들어갈 너비와 쪽에 들어갈 높이까지만 커지는 그림 첨부. 표 칸 안에서는 칸 너비가 그 줄의 너비라, 칸보다 넓은 그림이 쪽 밖으로 나가지 않는다.
final class LineFittingAttachment: NSTextAttachment {
    /// 줄이 이보다 좁으면 (잘못된 표 너비) 더 줄이지 않는다
    private static let minimumWidth: CGFloat = 12
    /// 쪽 높이에서 그림이 차지할 수 있는 몫. 나머지는 같은 줄의 글자와 표 테두리의 자리다.
    static let maximumPageShare: CGFloat = 0.95

    /// 있으면 `bounds` 의 너비 대신 줄 너비 × 이 비율로 그린다 (비율은 `bounds` 대로)
    var relativeWidth: Double?

    override func attachmentBounds(
        for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect, glyphPosition position: CGPoint, characterIndex charIndex: Int
    ) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return bounds }
        let available = max(Self.minimumWidth, lineFrag.width - indents(of: textContainer, at: charIndex, lineWidth: lineFrag.width))
        let width = relativeWidth.map { available * $0 } ?? min(bounds.width, available)
        let tallest = (textContainer as? LongTextContainer).map { $0.pageHeight * Self.maximumPageShare } ?? .greatestFiniteMagnitude
        let scale = min(width / bounds.width, tallest / bounds.height)
        return scale == 1 ? bounds : CGRect(origin: bounds.origin, size: CGSize(width: bounds.width * scale, height: bounds.height * scale))
    }

    /// 문단 들여쓰기가 줄에서 가져가는 너비. `lineFrag` 는 들여쓰기를 빼지 않은 너비로 온다.
    private func indents(of textContainer: NSTextContainer?, at index: Int, lineWidth: CGFloat) -> CGFloat {
        guard let storage = textContainer?.layoutManager?.textStorage, index < storage.length,
              let style = storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle else { return 0 }
        let isFirst = (storage.string as NSString).paragraphRange(for: NSRange(location: index, length: 0)).location == index
        let leading = isFirst ? style.firstLineHeadIndent : max(style.firstLineHeadIndent, style.headIndent)
        // 양수는 왼쪽부터 잰 끝 자리, 음수는 오른쪽에서 뺀 길이
        let trailing = style.tailIndent > 0 ? lineWidth - style.tailIndent : -style.tailIndent
        return max(0, leading) + max(0, trailing)
    }
}
