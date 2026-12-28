import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ToktokCore

/// AppKit 이 문서를 읽으며 버리는 그림을 되살린다 (DOCX·ODT·RTF → 내장 PDF 렌더러, textutil 변환).
///
/// `NSAttributedString` 은 이 세 형식의 그림을 자리 표시도 없이 버린다. 그래서
/// 1. `prepare`: 그림 자리마다 표식 글자를 끼운 문서와 그림들을 만든다 (Core 의 `…PictureMarkup`). 메인 스레드 밖에서 부른다.
/// 2. AppKit 이 그 문서를 읽는다.
/// 3. `place`: 글에 남은 표식을 그림 첨부로 바꾼다. 표식이 없거나 그릴 수 없는 그림은 빠진 수로 센다.
///
/// textutil 로 바꿀 때는 2에서 textutil 이 그 문서를 읽고, 3에서 `insert` 가 결과 파일의 표식을 바꾼다 (DocumentPictureExport).
///
/// 문서 묶음 안의 그림만 쓴다. 다른 파일이나 웹을 가리키는 그림은 읽지 않는다.
enum DocumentPictures {
    /// `prepare` 의 결과. 그림이 없는 문서는 nil 이다.
    enum Preparation: Sendable {
        case ready(Prepared)
        /// 웹 아카이브에 든 것. 그림은 AppKit 이 읽으므로 꺼내지 않고, 아카이브 밖의 것을 가려내는 데만 쓴다.
        case archive(WebArchiveContents)
        /// 그림이 있는지 확인하지 못했다. 글은 원래 파일에서 읽는다 (그림 때문에 글까지 잃지 않게).
        case failed

        /// 그림을 넣지 못하고 원래 파일을 읽었을 때의 안내
        var noteWhenUnused: String? {
            switch self {
            case .ready(let prepared): return note(missing: prepared.pictures.count)
            case .archive: return nil
            case .failed: return "문서 속 그림을 확인하지 못해 빠졌을 수 있습니다"
            }
        }
    }

    /// AppKit 에 넘길 문서와 표식 번호별 그림
    struct Prepared: Sendable {
        let data: Data
        /// `data` 의 형식 (docx, odt, rtf)
        let fileExtension: String
        let marker: PictureMarker
        /// 표식 번호 순. 그릴 수 없는 것은 nil.
        let pictures: [Picture?]
    }

    /// 놓을 준비가 된 그림
    struct Picture: Sendable {
        enum Content: Sendable {
            /// `file` 은 풀기 전의 그림 파일
            case bitmap(CGImage, file: Data, naturalSize: CGSize)
            /// SVG·PDF. 그릴 때 푼다.
            case vector(Data, naturalSize: CGSize)
        }

        let content: Content
        let placement: PicturePlacement
        /// 들어갈 줄 너비에 대한 비율 (`EmbeddedPicture.relativeWidth`)
        let relativeWidth: Double?
        let isInTableCell: Bool
    }

    /// 한 그림의 픽셀 상한. 이보다 크다고 적힌 그림은 풀지 않는다 (작은 파일이 수 GB 비트맵이 되지 않게).
    static let maximumPixels = 200_000_000

    // MARK: - 준비

    /// 그림이 없으면 nil
    static func prepare(_ url: URL, kind: DocumentPDFRenderer.SourceKind) -> Preparation? {
        do {
            switch kind {
            case .docx: return try prepareWord(try ZipReader(url: url)).map(Preparation.ready)
            case .odt: return try prepareOpenDocument(try ZipReader(url: url)).map(Preparation.ready)
            case .rtf: return prepareRTF(try Data(contentsOf: url, options: .mappedIfSafe))
            case .webArchive: return .archive(try WebArchiveContents(url))
            default: return nil
            }
        } catch {
            DebugLog.log("document pictures skipped (\(kind)): \(error.localizedDescription)")
            return .failed
        }
    }

    static func prepareRTF(_ rtf: Data) -> Preparation? {
        guard let markup = RTFPictureMarkup.extract(from: rtf) else {
            return rtf.range(of: Data("\\pict".utf8)) == nil ? nil : .failed
        }
        guard !markup.pictures.isEmpty else { return nil }
        return .ready(Prepared(data: markup.data, fileExtension: "rtf", marker: markup.marker, pictures: markup.pictures.map { picture in
            guard case .data(let data) = picture.source else { return nil }
            return decode(data).map { Self.picture(picture, content: $0) }
        }))
    }

    private static func prepareWord(_ zip: ZipReader) throws -> Prepared? {
        let part = try OOXMLPackage.mainDocumentPath(in: zip) ?? "word/document.xml"
        guard let markup = WordPictureMarkup.extract(from: try zip.data(for: part)) else { throw ContainerFormatError.corruptEntry(part) }
        guard !markup.pictures.isEmpty else { return nil }
        let relationships = try OOXMLPackage.readRelationships(for: part, in: zip)
        return try package(zip, as: "docx", replacing: part, with: markup) { relationships[$0]?.target }
    }

    private static func prepareOpenDocument(_ zip: ZipReader) throws -> Prepared? {
        let part = "content.xml"
        guard let markup = OpenDocumentPictureMarkup.extract(from: try zip.data(for: part)) else { throw ContainerFormatError.corruptEntry(part) }
        guard !markup.pictures.isEmpty else { return nil }
        return try package(zip, as: "odt", replacing: part, with: markup) { reference in
            // "../그림.png" 는 문서 옆 파일, "https:…" 는 웹이다
            reference.hasPrefix("..") || reference.contains(":") ? nil : PackagePath.resolve(reference, relativeTo: part)
        }
    }

    /// 본문만 바꾼 문서 묶음. AppKit 이 읽지 않는 그림 파일은 넣지 않는다.
    private static func package(
        _ zip: ZipReader, as fileExtension: String, replacing part: String, with markup: PictureMarkup, path: (String) -> String?
    ) throws -> Prepared {
        var decoded: [String: Picture.Content?] = [:]
        func content(at path: String) -> Picture.Content? {
            if let known = decoded[path] { return known }
            let content = (try? zip.data(for: path)).flatMap(decode)
            decoded[path] = .some(content)
            return content
        }
        let pictures = markup.pictures.map { picture -> Picture? in
            guard case .references(let references) = picture.source else { return nil }
            return references.lazy.compactMap(path).compactMap(content).first.map { Self.picture(picture, content: $0) }
        }

        let data = try zip.archiveData(replacing: part, with: markup.data, omitting: isPictureFile)
        return Prepared(data: data, fileExtension: fileExtension, marker: markup.marker, pictures: pictures)
    }

    private static func isPictureFile(_ path: String) -> Bool {
        ["word/media/", "pictures/", "thumbnails/"].contains { path.lowercased().hasPrefix($0) }
    }

    // MARK: - 그림 풀기

    /// 비트맵은 파일에 적힌 픽셀 그대로 쓴다: Word 와 LibreOffice 는 사진의 EXIF 방향을 보지 않고 문서에 적힌 회전만 따른다.
    static func decode(_ data: Data) -> Picture.Content? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int {
            guard width > 0, height > 0, width <= maximumPixels / height,
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return .bitmap(image, file: data, naturalSize: CGSize(
                width: Double(width) * 72 / resolution(properties[kCGImagePropertyDPIWidth]),
                height: Double(height) * 72 / resolution(properties[kCGImagePropertyDPIHeight])
            ))
        }
        return autoreleasepool {
            guard let size = NSImage(data: data)?.size, size.width > 0, size.height > 0 else { return nil }
            return .vector(data, naturalSize: size)
        }
    }

    /// 그림 파일에 적힌 dpi. 없거나 이상하면 96 (Word·LibreOffice 와 같다).
    static func resolution(_ value: Any?) -> Double {
        guard let dpi = value as? Double, dpi.isFinite, dpi >= 1 else { return 96 }
        return dpi
    }

    static func picture(_ picture: EmbeddedPicture, content: Picture.Content) -> Picture {
        let natural: CGSize
        switch content {
        case .bitmap(_, _, let size), .vector(_, let size): natural = size
        }
        return Picture(
            content: content, placement: PicturePlacement(picture, naturalWidth: natural.width, naturalHeight: natural.height),
            // 비율은 돌리기 전 너비의 것이라, 누운 그림에는 쓸 수 없다
            relativeWidth: picture.quarterTurns % 2 == 0 ? picture.relativeWidth : nil,
            isInTableCell: picture.isInTableCell
        )
    }

    // MARK: - 놓기

    /// 표식을 그림으로 바꾼 글과, 넣지 못한 그림 수
    static func place(_ prepared: Prepared, in text: NSAttributedString) -> (text: NSAttributedString, missing: Int) {
        let result = NSMutableAttributedString(attributedString: text)
        var placed = Set<Int>()
        // 뒤에서부터 바꿔야 앞의 자리가 밀리지 않는다
        for match in prepared.marker.matches(in: text.string).reversed() {
            guard prepared.pictures.indices.contains(match.index), let picture = prepared.pictures[match.index],
                  placed.insert(match.index).inserted else {
                result.deleteCharacters(in: match.range)
                continue
            }
            var attributes = result.attributes(at: match.range.location, effectiveRange: nil)
            attributes[.attachment] = attachment(for: picture)
            result.replaceCharacters(in: match.range, with: NSAttributedString(string: "\u{FFFC}", attributes: attributes))
        }
        return (result, prepared.pictures.count - placed.count)
    }

    /// 빠진 그림에 대한 안내 (없으면 nil)
    static func note(missing: Int) -> String? {
        missing > 0 ? "그림 \(missing)개는 넣지 못했습니다 (문서 밖 그림이거나 그릴 수 없는 형식)" : nil
    }

    /// 구버전 Word 문서(.doc)는 그림 자리를 알 수 없어 넣지 못한다. 그림이 든 것 같으면 알린다.
    static func noteForLegacyWord(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        // JPEG 은 셋째 표식까지 본다 (JFIF, Exif, ICC, Photoshop, Adobe, 양자화 표). FF D8 FF 만으로는 우연히 맞을 수 있다.
        let signatures = [Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])]
            + [0xE0, 0xE1, 0xE2, 0xED, 0xEE, 0xDB].map { Data([0xFF, 0xD8, 0xFF, $0]) }
        guard signatures.contains(where: { data.range(of: $0) != nil }) else { return nil }
        return "구버전 Word 문서(.doc)의 그림은 넣지 못했습니다. Word 나 Pages 에서 DOCX 로 저장하면 그림이 남습니다"
    }

    /// textutil 과 내장 EPUB 작성기는 HTML 의 그림을 옮기지 않는다. 그림이 있으면 알린다.
    static func noteForWebPage(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              String(decoding: data, as: UTF8.self).range(of: "<img", options: .caseInsensitive) != nil else { return nil }
        return "그림은 넣지 못했습니다. pandoc 을 설치하면 들어갑니다"
    }

    private static func attachment(for picture: Picture) -> NSTextAttachment {
        let size = CGSize(width: picture.placement.width, height: picture.placement.height)
        let content = picture.content
        let placement = picture.placement
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(content, placement: placement, in: rect, context: context)
            return true
        }
        // 비트맵으로 굳히지 않고 PDF 에 원본 그림(JPEG 은 JPEG 그대로)을 넣는다
        image.cacheMode = .never
        let attachment = LineFittingAttachment()
        attachment.image = image
        attachment.bounds = CGRect(origin: .zero, size: size)
        attachment.relativeWidth = picture.relativeWidth
        return attachment
    }

    /// 보이는 부분이 `rect` 를 채우게 그린다. 자르기 → 뒤집기 → 회전(시계 방향 90° 단위) 순.
    static func draw(_ content: Picture.Content, placement: PicturePlacement, in rect: CGRect, context: CGContext) {
        let sideways = placement.quarterTurns % 2 != 0
        let box = CGSize(width: sideways ? rect.height : rect.width, height: sideways ? rect.width : rect.height)
        let visible = placement.visible
        let whole = CGSize(width: box.width / visible.width, height: box.height / visible.height)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        context.translateBy(x: rect.midX, y: rect.midY)
        context.rotate(by: -CGFloat(placement.quarterTurns) * .pi / 2)
        context.scaleBy(x: placement.flipsHorizontally ? -1 : 1, y: placement.flipsVertically ? -1 : 1)
        // 그림 좌표는 왼쪽 아래가 원점, visible 은 왼쪽 위가 원점
        let target = CGRect(
            x: -box.width / 2 - visible.x * whole.width,
            y: -box.height / 2 - (1 - visible.y - visible.height) * whole.height,
            width: whole.width, height: whole.height
        )
        switch content {
        case .bitmap(let image, _, _): context.draw(image, in: target)
        case .vector(let data, _): autoreleasepool { _ = NSImage(data: data)?.draw(in: target) }
        }
    }
}
