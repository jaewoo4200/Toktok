import AppKit
import Foundation
import ImageIO
import ToktokCore
import UniformTypeIdentifiers

/// 문서 속 그림을 textutil 이 만든 결과 문서에 넣는다.
extension DocumentPictures {
    /// SVG·PDF 그림을 비트맵으로 만들 때, 놓이는 크기에 대한 배율 (216dpi) 과 한 변의 상한
    private static let vectorScale = 3.0
    private static let maximumVectorSide = 4_000.0
    /// 다시 굳히는 JPEG 의 품질
    private static let jpegQuality = 0.9

    // MARK: - 첨부로 든 그림

    /// 그림이 첨부로 든 문서(RTFD·웹 아카이브)를 읽은 것. 그림은 아직 풀지 않았다.
    struct AttachedPictures: Sendable {
        /// 첨부 자리에 표식을 끼운 문서
        fileprivate let data: Data
        fileprivate let fileExtension: String
        fileprivate let marker: PictureMarker
        /// 표식 번호 순. 내용이나 크기를 알 수 없는 것은 nil.
        fileprivate let files: [(data: Data, size: CGSize)?]

        func prepared() -> Prepared {
            Prepared(data: data, fileExtension: fileExtension, marker: marker, pictures: files.map { file in
                autoreleasepool { file.flatMap { DocumentPictures.picture(ofAttached: $0.data, size: $0.size) } }
            })
        }
    }

    /// 그림 첨부가 없으면 nil. 웹 아카이브는 `archive` 를 함께 주고 메인 스레드에서만 읽는다.
    /// 표식을 끼운 문서는 목표 형식으로 바로 쓴다 (textutil 과 같은 작성기). RTF 나 HTML 을 한 번 더 거치면 제목·색·들여쓰기가 달라진다.
    static func readAttachments(
        _ url: URL, type: NSAttributedString.DocumentType, archive: WebArchiveContents? = nil, writingAs target: PictureInsertion.Target
    ) throws -> AttachedPictures? {
        var attributes: NSDictionary?
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: type, .timeout: 10]
        let loader = archive.map(WebArchiveLoader.init)
        if let loader { options[.webResourceLoadDelegate] = loader }
        let source = try NSAttributedString(url: url, options: options, documentAttributes: &attributes)
        let text = NSMutableAttributedString(attributedString: source)
        let marker = PictureMarker()
        let attachments = attachments(in: text)
        // 웹 아카이브 밖에 있던 그림은 넣지 않고 빠진 것으로 센다
        let files = attachments.filter { fileName(of: $0.attachment) == nil }.map { found in
            file(of: found.attachment).flatMap { loader?.contains($0.data) == false ? nil : $0 }
        }
        guard !files.isEmpty else { return nil }

        var number = files.count
        // 뒤에서부터 바꿔야 앞의 자리가 밀리지 않는다
        for (range, attachment) in attachments.reversed() {
            let name = fileName(of: attachment)
            if name == nil { number -= 1 }
            text.replaceCharacters(in: range, with: name ?? marker.text(number))
        }
        text.removeAttribute(.attachment, range: NSRange(location: 0, length: text.length))
        if target == .rtf { unlinkLineBreaks(in: text) }

        // 쪽 크기와 여백, 제목을 이어받는다
        var written = (attributes as? [NSAttributedString.DocumentAttributeKey: Any]) ?? [:]
        written[.documentType] = documentType(of: target)
        if target == .html { written[.characterEncoding] = String.Encoding.utf8.rawValue }
        let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: written)
        return AttachedPictures(data: data, fileExtension: target.rawValue, marker: marker, files: files)
    }

    /// 줄 끝까지 골라 건 링크는 줄바꿈까지 걸친다. RTF 작성기는 그런 링크의 묶음을 다음 문단에서 닫는데,
    /// 묶음이 닫히면 `PictureInsertion` 이 문단 첫머리에 적은 줄 높이도 되돌아간다. 줄바꿈의 링크는 보이지 않으므로 뗀다.
    private static func unlinkLineBreaks(in text: NSMutableAttributedString) {
        let characters = text.string as NSString
        for index in 0..<characters.length where characters.character(at: index) == 0x0A {
            text.removeAttribute(.link, range: NSRange(location: index, length: 1))
        }
    }

    private static func documentType(of target: PictureInsertion.Target) -> NSAttributedString.DocumentType {
        switch target {
        case .html: .html
        case .rtf: .rtf
        case .docx: .officeOpenXML
        case .odt: .openDocument
        }
    }

    /// 첨부가 놓인 글자(U+FFFC)들. 웹 아카이브에서는 첨부 속성이 뒤따르는 문단 끝까지 걸쳐 있기도 하다.
    private static func attachments(in text: NSAttributedString) -> [(range: NSRange, attachment: NSTextAttachment)] {
        var found: [(NSRange, NSTextAttachment)] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            let character = (text.string as NSString).range(of: "\u{FFFC}", range: range)
            if character.location != NSNotFound { found.append((character, attachment)) }
        }
        return found
    }

    /// 그림이 아닌 파일(글, 압축 파일, 폴더)을 붙인 첨부면 그 이름
    private static func fileName(of attachment: NSTextAttachment) -> String? {
        guard let wrapper = attachment.fileWrapper, let name = wrapper.preferredFilename ?? wrapper.filename else { return nil }
        guard wrapper.isRegularFile, let data = wrapper.regularFileContents else { return name }
        if isPictureName(name) { return nil }
        // 확장자가 없거나 틀린 그림
        return CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType) == nil ? name : nil
    }

    private static func isPictureName(_ name: String) -> Bool {
        UTType(filenameExtension: (name as NSString).pathExtension).map { $0.conforms(to: .image) || $0.conforms(to: .pdf) } ?? false
    }

    private static func file(of attachment: NSTextAttachment) -> (data: Data, size: CGSize)? {
        let wrapper = attachment.fileWrapper.flatMap { $0.isRegularFile ? $0 : nil }
        guard let data = wrapper?.regularFileContents ?? attachment.contents ?? attachment.image?.tiffRepresentation else { return nil }
        // 이름으로 그림인 줄 모르면 AppKit 은 파일 아이콘을 놓으므로, 그 크기를 쓰지 않는다
        let isShownAsIcon = (wrapper?.preferredFilename ?? wrapper?.filename).map { !isPictureName($0) } ?? false
        guard let size = isShownAsIcon ? NSImage(data: data)?.size : DocumentPDFRenderer.placedSize(of: attachment),
              size.width > 0, size.height > 0 else { return nil }
        return (data, size)
    }

    private static func picture(ofAttached data: Data, size: CGSize) -> Picture? {
        decode(asShown(data) ?? data).map { picture(EmbeddedPicture(source: .unsupported, width: size.width, height: size.height), content: $0) }
    }

    /// 첨부는 화면에 보이는 대로 옮긴다: EXIF 방향이 있으면 바로 세우고, 1배·2배 그림이 함께 든 TIFF 는 가장 또렷한 것을 쓴다.
    /// 파일을 그대로 써도 되면 nil.
    private static func asShown(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let index = sharpestImage(in: source)
        guard index != 0 || isTurned(source), let pixels = pixelSize(of: source, at: index),
              pixels.width > 0, pixels.height > 0, pixels.width <= maximumPixels / pixels.height,
              let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(pixels.width, pixels.height),
              ] as CFDictionary) else { return nil }
        return encode(image, as: isPhoto(source, image) ? .jpeg : .png)
    }

    /// 첫 그림과 같은 크기로 놓이는 그림 가운데 픽셀이 가장 많은 것. 크기가 다른 쪽이나 움직이는 그림의 장면은 고르지 않는다.
    private static func sharpestImage(in source: CGImageSource) -> Int {
        let count = CGImageSourceGetCount(source)
        guard count > 1, CGImageSourceGetType(source) as String? == UTType.tiff.identifier, let first = pixelSize(of: source, at: 0) else { return 0 }
        var best = (index: 0, width: first.width)
        for index in 1..<count {
            guard let size = pixelSize(of: source, at: index), size.width > best.width,
                  abs(size.points.width - first.points.width) < 1, abs(size.points.height - first.points.height) < 1 else { continue }
            best = (index, size.width)
        }
        return best.index
    }

    private static func pixelSize(of source: CGImageSource, at index: Int) -> (width: Int, height: Int, points: CGSize)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height, CGSize(
            width: Double(width) * 72 / resolution(properties[kCGImagePropertyDPIWidth]),
            height: Double(height) * 72 / resolution(properties[kCGImagePropertyDPIHeight])
        ))
    }

    // MARK: - 결과에 넣기

    /// `url` 의 표식을 그림으로 바꾸고, 넣지 못한 그림 수를 돌려준다. `keepsPictures` 가 false 면 표식만 지운다. 메인 스레드 밖에서 부른다.
    static func insert(_ prepared: Prepared, into url: URL, as target: PictureInsertion.Target, keepsPictures: Bool = true) throws -> Int {
        let files = prepared.pictures.map { picture in
            keepsPictures ? autoreleasepool { picture.flatMap { file(for: $0, target: target) } } : nil
        }
        let marker = prepared.marker
        let placed: Int
        switch target {
        case .html, .rtf:
            let source = try Data(contentsOf: url)
            let result = target == .html
                ? PictureInsertion.html(source, marker: marker, files: files) : PictureInsertion.rtf(source, marker: marker, files: files)
            try result.data.write(to: url)
            placed = result.placed
        case .docx:
            placed = try rewrite(url) { zip in
                let part = "word/document.xml", relationships = PackagePath.relationshipsPath(for: part), types = "[Content_Types].xml"
                let result = PictureInsertion.word(try zip.data(for: part), marker: marker, files: files)
                return (result, "word/media/", [
                    part: result.data,
                    types: PictureInsertion.wordContentTypes(try zip.data(for: types), adding: result.media),
                    relationships: PictureInsertion.wordRelationships(try zip.data(for: relationships), adding: result.media),
                ])
            }
        case .odt:
            placed = try rewrite(url) { zip in
                let part = "content.xml", manifest = "META-INF/manifest.xml"
                let result = PictureInsertion.openDocument(
                    try zip.data(for: part), styles: try? zip.data(for: "styles.xml"), marker: marker, files: files
                )
                return (result, "Pictures/", [
                    part: result.data,
                    manifest: PictureInsertion.openDocumentManifest(try zip.data(for: manifest), adding: result.media),
                ])
            }
        }
        return prepared.pictures.count - placed
    }

    /// 묶음에서 `parts` 만 바꾸고 그림을 더한다
    private static func rewrite(
        _ url: URL, _ change: (ZipReader) throws -> (result: PictureInsertion.Result, folder: String, parts: [String: Data])
    ) throws -> Int {
        let zip = try ZipReader(url: url)
        let (result, folder, parts) = try change(zip)
        for (path, data) in parts where !XMLParser(data: data).parse() { throw ContainerFormatError.corruptEntry(path) }
        var writer = ZipWriter()
        writer.copyEntries(of: zip) { parts[$0] == nil }
        for (path, data) in parts.sorted(by: { $0.key < $1.key }) { writer.addFile(path, data: data) }
        // PNG·JPEG 은 이미 압축되어 있다
        for media in result.media { writer.addFile(folder + media.name, data: media.data, compress: false) }
        try writer.archiveData().write(to: url)
        return result.placed
    }

    // MARK: - 그림 파일

    /// 문서에 넣을 그림 파일. 원본을 그대로 쓸 수 있으면 그대로, 아니면 보이는 모양(자르기·뒤집기·회전)대로 다시 그린다.
    private static func file(for picture: Picture, target: PictureInsertion.Target) -> PictureFile? {
        let placement = picture.placement
        func made(_ data: Data, _ format: PictureFile.Format, _ width: Int, _ height: Int) -> PictureFile {
            PictureFile(
                data: data, format: format, width: placement.width, height: placement.height, relativeWidth: picture.relativeWidth,
                isInTableCell: picture.isInTableCell, pixelWidth: width, pixelHeight: height
            )
        }
        var format = PictureFile.Format.png
        if case .bitmap(let image, let file, _) = picture.content, let source = CGImageSourceCreateWithData(file as CFData, nil) {
            let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
            let original: PictureFile.Format? = type == .png ? .png : type == .jpeg ? .jpeg : type == .gif && target != .rtf ? .gif : nil
            // 문서는 EXIF 방향을 보지 않지만 브라우저는 본다: 방향이 적힌 사진은 픽셀 그대로 다시 굳힌다
            if let original, placement.isPlain, !isTurned(source) { return made(file, original, image.width, image.height) }
            if isPhoto(source, image) { format = .jpeg }
        }
        guard let drawn = drawn(picture), let data = encode(drawn, as: format) else { return nil }
        return made(data, format, drawn.width, drawn.height)
    }

    /// 보이는 모양대로 그린 비트맵. 비트맵 그림은 원본의 픽셀 수를 지킨다.
    private static func drawn(_ picture: Picture) -> CGImage? {
        let placement = picture.placement
        let size: CGSize
        var ownSpace: CGColorSpace?
        switch picture.content {
        case .bitmap(let image, _, _):
            let visible = CGSize(width: Double(image.width) * placement.visible.width, height: Double(image.height) * placement.visible.height)
            size = placement.quarterTurns % 2 == 0 ? visible : CGSize(width: visible.height, height: visible.width)
            if let own = image.colorSpace, own.model == .rgb, own.supportsOutput { ownSpace = own }
        case .vector:
            let scale = min(vectorScale, maximumVectorSide / max(placement.width, placement.height))
            size = CGSize(width: placement.width * scale, height: placement.height * scale)
        }
        let width = max(1, Int(size.width.rounded())), height = max(1, Int(size.height.rounded()))
        func canvas(_ space: CGColorSpace?) -> CGContext? {
            space.flatMap {
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: $0,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            }
        }
        // HDR·부동소수점 그림의 색 공간으로는 8비트 비트맵을 만들지 못한다
        guard let context = canvas(ownSpace) ?? canvas(CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        context.interpolationQuality = .high
        // 벡터 그림은 NSImage 로 그린다
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(picture.content, placement: placement, in: CGRect(x: 0, y: 0, width: width, height: height), context: context)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    private static func encode(_ image: CGImage, as format: PictureFile.Format) -> Data? {
        let data = NSMutableData()
        let type = format == .jpeg ? UTType.jpeg : .png
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// JPEG 으로 다시 굳혀도 되는 사진. 투명한 부분이 있으면 아니다.
    private static func isPhoto(_ source: CGImageSource, _ image: CGImage) -> Bool {
        guard let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }) else { return false }
        return type == .jpeg || ([.heic, .heif].contains(type) && image.isOpaque)
    }

    private static func isTurned(_ source: CGImageSource) -> Bool {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return (properties?[kCGImagePropertyOrientation] as? Int ?? 1) != 1
    }
}

private extension PicturePlacement {
    /// 그림 전체를 돌리거나 뒤집지 않고 보인다
    var isPlain: Bool { visible == .full && quarterTurns == 0 && !flipsHorizontally && !flipsVertically }
}

private extension CGImage {
    var isOpaque: Bool { [.none, .noneSkipFirst, .noneSkipLast].contains(alphaInfo) }
}
