import AppKit
import CoreGraphics
import CoreText
import Foundation
import UniformTypeIdentifiers

/// 문서 → PDF (내장 변환, F-31). pandoc·LibreOffice 없이 AppKit 텍스트 시스템만으로 만든다.
///
/// 흐름: 문서를 `NSAttributedString` 으로 읽고(`attributedString(contentsOf:)`) → TextKit 1 로 쪽을 나눠
/// → 쪽마다 CGContext PDF 에 그린다(`render`). 첨부 이미지(NSTextAttachment)와 표(NSTextTable)도 그대로 그려진다.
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
    /// 한 문서의 최대 쪽 수 (잘못된 입력으로 끝없이 쪽을 만들지 않게)
    static let maximumPages = 20_000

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

    /// AppKit 이 읽을 수 있는 문서 → 속성 문자열.
    /// - 일반 텍스트: UTF-8 이 아니면 인코딩을 추측(BOM, CP949/EUC-KR, Shift-JIS, Windows-1252 …)해 시스템 12pt 로 꾸민다.
    /// - HTML: 글자를 먼저 문자열로 읽어(인코딩 추측) `attributedString(html:baseURL:)` 로 넘긴다. 상대 경로 이미지는 파일 옆 폴더 기준.
    /// - RTF/RTFD/DOC/DOCX/ODT/웹 아카이브: `NSAttributedString(url:options:documentAttributes:)` 에 종류를 명시해 읽는다.
    /// - 텍스트 클리핑: RTF 가 있으면 RTF, 없으면 HTML, 없으면 일반 텍스트.
    @MainActor
    static func attributedString(contentsOf url: URL) throws -> NSAttributedString {
        let name = url.lastPathComponent
        guard let kind = sourceKind(for: url) else { throw DocumentFormatError.unsupportedType(name) }
        guard FileManager.default.fileExists(atPath: url.path) else { throw DocumentFormatError.unreadable(name) }
        switch kind {
        case .plainText:
            return plainAttributedString(try readText(url))
        case .html:
            return try attributedString(html: try readText(url), baseURL: url.deletingLastPathComponent())
        case .textClipping:
            let contents = try TextClipping.read(url)
            if let rtf = contents.rtf, let text = NSAttributedString(rtf: rtf, documentAttributes: nil), text.length > 0 {
                return text
            }
            if let html = contents.html, let text = try? attributedString(html: html, baseURL: nil), text.length > 0 {
                return text
            }
            if let plain = contents.plainText { return plainAttributedString(plain) }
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
            do {
                return try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil)
            } catch {
                guard FileManager.default.isReadableFile(atPath: url.path) else { throw DocumentFormatError.unreadable(name) }
                throw DocumentFormatError.cannotParse(name)
            }
        }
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
        return NSAttributedString(string: normalized, attributes: bodyAttributes())
    }

    /// 일반 텍스트 본문의 속성. 한글은 낱자가 아니라 어절 단위로 줄을 바꾼다 (hangulWordPriority).
    static func bodyAttributes() -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineBreakStrategy = [.standard, .hangulWordPriority]
        return [
            .font: NSFont.systemFont(ofSize: bodyFontSize),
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
    /// - TextKit 1: NSTextStorage + NSLayoutManager 에 본문 영역 크기의 NSTextContainer 를 하나씩 붙여
    ///   모든 글리프가 배치될 때까지 쪽을 늘린다. 쪽 하나에 글리프가 하나도 안 들어가면(쪽보다 큰 것) 거기서 멈춘다.
    /// - 본문 영역보다 큰 첨부 이미지는 비율을 지켜 줄인다 (쪽보다 큰 이미지는 어느 쪽에도 들어가지 못하므로).
    /// - 쪽마다 CGContext 를 뒤집어 NSGraphicsContext(flipped: true) 로 감싸고 배경(표 테두리·문단 배경) → 글리프 순으로 그린다.
    /// - 제목은 PDF 정보 사전의 Title 로, 만든 이(Creator)는 "톡톡".
    /// - 빈 문자열은 빈 쪽 하나(쪽 번호 없음).
    /// - 메인 스레드가 아니어도 된다. 같은 `text` 를 다른 스레드에서 동시에 고치지만 않으면 된다.
    static func render(_ text: NSAttributedString, to url: URL, title: String, style: PageStyle = .a4) throws {
        let name = url.lastPathComponent
        let contentSize = style.contentSize
        let storage = NSTextStorage(attributedString: text)
        prepareAttachments(in: storage, maxSize: CGSize(width: contentSize.width, height: contentSize.height * 0.95))

        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        storage.addLayoutManager(layoutManager)
        var containers: [NSTextContainer] = []
        if storage.length > 0 {
            while containers.count < maximumPages {
                let container = NSTextContainer(size: contentSize)
                container.lineFragmentPadding = 0
                layoutManager.addTextContainer(container)
                let range = layoutManager.glyphRange(for: container)
                if range.length == 0 {
                    // 쪽보다 큰 줄(또는 그림) — 더 늘려도 들어가지 않는다
                    layoutManager.removeTextContainer(at: layoutManager.textContainers.count - 1)
                    break
                }
                containers.append(container)
                if NSMaxRange(range) >= layoutManager.numberOfGlyphs { break }
            }
        }

        var mediaBox = CGRect(origin: .zero, size: style.pageSize)
        let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "톡톡"]
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, info as CFDictionary) else {
            throw DocumentFormatError.cannotCreatePDF(name)
        }
        let pageCount = max(1, containers.count)
        let origin = CGPoint(x: style.margins.left, y: style.margins.top)
        let drawPages = {
            for index in 0..<pageCount {
                autoreleasepool {
                    context.beginPDFPage(nil)
                    defer { context.endPDFPage() }
                    guard index < containers.count else { return }
                    let glyphRange = layoutManager.glyphRange(for: containers[index])

                    context.saveGState()
                    context.translateBy(x: 0, y: style.pageSize.height)
                    context.scaleBy(x: 1, y: -1)
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                    layoutManager.drawBackground(forGlyphRange: glyphRange, at: origin)
                    layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: origin)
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
    static func prepareAttachments(in storage: NSTextStorage, maxSize: CGSize) {
        guard storage.length > 0 else { return }
        var replacements: [(NSRange, NSTextAttachment)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let attachment = value as? NSTextAttachment,
                  let replacement = replacement(for: attachment, maxSize: maxSize) else { return }
            replacements.append((range, replacement))
        }
        for (range, attachment) in replacements {
            storage.addAttribute(.attachment, value: attachment, range: range)
        }
    }

    /// 바꿔 끼울 첨부. 그대로 써도 되면(제 그림을 쥐고 있고 본문 영역에 들어감) nil.
    private static func replacement(for attachment: NSTextAttachment, maxSize: CGSize) -> NSTextAttachment? {
        let cellImage = (attachment.attachmentCell as? NSTextAttachmentCell)?.image
        guard let image = cellImage ?? image(of: attachment) else { return nil }
        let placed = attachment.bounds.size
        let size = cellImage?.size ?? (placed.width > 0 && placed.height > 0 ? placed : image.size)
        guard size.width > 0, size.height > 0 else { return nil }

        let scale = min(1, maxSize.width / size.width, maxSize.height / size.height)
        let holdsItsImage = attachment.attachmentCell != nil || attachment.image != nil
        if scale == 1, holdsItsImage { return nil }

        let replacement = NSTextAttachment()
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
