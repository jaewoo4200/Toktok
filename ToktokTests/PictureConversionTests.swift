import AppKit
import Foundation
import ImageIO
import Testing
import ToktokCore
import UniformTypeIdentifiers
@testable import Toktok

/// textutil 변환이 문서 속 그림을 잃지 않는지. 결과 문서를 톡톡의 PDF 렌더러로 다시 읽어 그림의 자리와 크기를 잰다.
/// AppKit 은 HTML 에 적힌 그림 크기를 보지 않으므로 (언제나 원래 크기), HTML 결과는 적힌 크기를 붙여서 잰다 (`shown`).
@Suite("문서 속 그림 → 다른 문서 형식")
struct PictureConversionTests: PictureDocumentTesting {
    enum Source: CaseIterable { case docx, odt, rtf, rtfd, webarchive }

    private let targets: [FileFormat] = [.html, .rtf, .docx, .odt]

    // MARK: - 견본

    /// 빨강(120×80, 글 사이) → 초록(60×40) → 파랑(90×30, JPEG, 끝). `expectThreePictures` 와 같은 배치.
    private func threePictures(_ source: Source, in directory: URL) throws -> (url: URL, format: FileFormat) {
        let red = try image([[.red]]), green = try image([[.green]]), blue = try image([[.blue]], type: .jpeg)
        switch source {
        case .docx:
            let body = "<w:p>\(words("앞"))\(drawing("a", 120, 80))\(words("뒤"))</w:p><w:p>\(drawing("b", 60, 40))</w:p><w:p>\(drawing("c", 90, 30))</w:p>"
            return (try docx(body, media: ["a": red, "b": green, "c": blue], in: directory), .docx)
        case .odt:
            func frame(_ name: String, _ width: Int, _ height: Int) -> String {
                "<draw:frame svg:width=\"\(width)pt\" svg:height=\"\(height)pt\"><draw:image xlink:href=\"Pictures/\(name)\"/></draw:frame>"
            }
            let body = "<text:p>앞\(frame("a.png", 120, 80))뒤</text:p><text:p>\(frame("b.png", 60, 40))</text:p><text:p>\(frame("c.jpg", 90, 30))</text:p>"
            return (try odt(body, media: ["a.png": red, "b.png": green, "c.jpg": blue], in: directory), .odt)
        case .rtf:
            func pict(_ data: Data, _ kind: String, _ width: Int, _ height: Int) -> String {
                "{\\pict\\\(kind)\\picwgoal\(width * 20)\\pichgoal\(height * 20) \(hex(data))}"
            }
            let rtf = "{\\rtf1\\ansi\\pard \\u-15010?\(pict(red, "pngblip", 120, 80))\\u-19292?\\par \(pict(green, "pngblip", 60, 40))\\par \(pict(blue, "jpegblip", 90, 30))\\par}"
            let url = directory.appending(path: "문서.rtf")
            try Data(rtf.utf8).write(to: url)
            return (url, .rtf)
        case .rtfd, .webarchive:
            let text = NSMutableAttributedString(string: "앞")
            text.append(try attached(red, "a.png", 120, 80))
            text.append(NSAttributedString(string: "뒤\n"))
            text.append(try attached(green, "b.png", 60, 40))
            text.append(NSAttributedString(string: "\n"))
            text.append(try attached(blue, "c.jpg", 90, 30))
            let url = directory.appending(path: source == .rtfd ? "문서.rtfd" : "문서.webarchive")
            let type: NSAttributedString.DocumentType = source == .rtfd ? .rtfd : .webArchive
            let wrapper = try text.fileWrapper(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: type])
            try wrapper.write(to: url, originalContentsURL: nil)
            return (url, source == .rtfd ? .rtfd : .webarchive)
        }
    }

    /// 파일로 붙은 그림. 놓이는 크기는 그림 파일의 해상도로 정한다 (RTFD 는 그림의 본래 크기로 놓는다).
    private func attached(_ data: Data, _ name: String, _ width: Int, _ height: Int, orientation: Int = 1) throws -> NSAttributedString {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let pixels = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let resized = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        resized.interpolationQuality = .none
        resized.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
        let file = NSMutableData()
        let type = name.hasSuffix("png") ? UTType.png : .jpeg
        let destination = try #require(CGImageDestinationCreateWithData(file, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(resized.makeImage()), [
            kCGImageDestinationLossyCompressionQuality: 1, kCGImagePropertyOrientation: orientation,
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let wrapper = FileWrapper(regularFileWithContents: file as Data)
        wrapper.preferredFilename = name
        return NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper))
    }

    private func convert(
        _ url: URL, _ format: FileFormat, to target: FileFormat, keepsPictures: Bool = true
    ) async throws -> (url: URL, notes: [String]) {
        let output = url.deletingLastPathComponent().appending(path: "결과-\(format.rawValue).\(target.preferredExtension)")
        let notes = ConversionNotes()
        let request = ConversionRequest(
            input: url, inputFormat: format, target: target, output: output, multipleOutputDirectory: nil,
            baseName: "문서", quality: 0.9, progress: { _ in }, keepsPictures: keepsPictures
        )
        let produced = try await ConversionNotes.$current.withValue(notes) { try await TextutilBackend().convert(request) }
        #expect(produced == [output])
        return (output, notes.all)
    }

    /// 결과 문서를 보이는 대로 그린 것
    private func shown(_ url: URL) throws -> (text: String, note: String?, paints: [PicturePaint: CGRect], pdf: Data) {
        guard url.pathExtension == "html" else { return try render(url) }
        let html = try String(contentsOf: url, encoding: .utf8)
        let sizes = html.matches(of: /<img [^>]*width="(\d+)" height="(\d+)"/).map { CGSize(width: Int($0.1)!, height: Int($0.2)!) }
        let text = NSMutableAttributedString(attributedString: try DocumentPDFRenderer.load(url, pictures: nil).text)
        var found: [(NSRange, NSImage)] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? NSTextAttachmentCell, let image = cell.image else { return }
            found.append((range, image))
        }
        try #require(found.count == sizes.count)
        for ((range, image), size) in zip(found, sizes) {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(origin: .zero, size: size)
            text.addAttribute(.attachment, value: attachment, range: range)
        }
        let output = url.deletingPathExtension().appendingPathExtension("pdf")
        try DocumentPDFRenderer.render(text, to: output, title: "그림")
        return (text.string, nil, try paints(in: output), try Data(contentsOf: output))
    }

    /// 묶음이면 모든 부품까지 풀어, 표식이 어디에도 남지 않았는지
    private func containsMarker(_ url: URL) throws -> Bool {
        let token = Data("TKPIC".utf8)
        guard let zip = try? ZipReader(url: url) else { return try Data(contentsOf: url).range(of: token) != nil }
        return try zip.entries.filter { !$0.isDirectory }.contains { try zip.data(for: $0.path).range(of: token) != nil }
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    // MARK: - 그림이 남는지

    @Test(arguments: Source.allCases)
    func picturesStayInPlace(_ source: Source) async throws {
        try await withFolder { directory in
            let document = try threePictures(source, in: directory)
            for target in targets where target != document.format {
                let result = try await convert(document.url, document.format, to: target)
                #expect(result.notes.isEmpty, "\(target)")
                #expect(try !containsMarker(result.url), "\(target)")
                try expectThreePictures(try shown(result.url))
            }
        }
    }

    @Test func originalFilesAreKeptByteForByte() async throws {
        try await withFolder { directory in
            let photo = try image([[.red, .green]], type: .jpeg), logo = try image([[.blue]])
            let url = try docx(
                "<w:p>\(drawing("photo", 80, 40))\(drawing("logo", 20, 20))\(drawing("logo", 40, 40))</w:p>", media: ["photo": photo, "logo": logo], in: directory
            )
            let word = try ZipReader(url: try await convert(url, .docx, to: .odt).url)
            #expect(word.entries.first?.path == "mimetype", "ODT 는 mimetype 이 맨 앞이다")
            let pictures = word.entries.map(\.path).filter { $0.hasPrefix("Pictures/") }
            #expect(pictures == ["Pictures/picture1.jpeg", "Pictures/picture2.png"], "같은 그림은 한 번만 담는다")
            let stored = try pictures.map { try word.data(for: $0) }
            #expect(stored == [photo, logo], "원본 파일 그대로")
            let html = try String(contentsOf: try await convert(url, .docx, to: .html).url, encoding: .utf8)
            #expect(html.contains("data:image/jpeg;base64,\(photo.base64EncodedString())"))
        }
    }

    // MARK: - 자르기·회전·형식

    /// 왼쪽 절반(빨강 위 초록)만 남기고 시계 방향으로 돌린 그림: 왼쪽 초록, 오른쪽 빨강
    @Test func croppedAndTurnedPicturesLookTheSame() async throws {
        try await withFolder { directory in
            let url = try docx(
                "<w:p>\(drawing("a", 40, 80, crop: "<a:srcRect r=\"50000\"/>", rotation: 90))</w:p>",
                media: ["a": image([[.red, .blue], [.green, .blue]])], in: directory
            )
            for target in targets where target != .docx {
                let paints = try shown(try await convert(url, .docx, to: target).url).paints
                #expect(isClose(paints[.red], width: 40, height: 40) && isClose(paints[.green], width: 40, height: 40), "\(target) \(paints)")
                #expect(paints[.blue] == nil, "잘라 낸 부분은 보이지 않는다")
                let red = try #require(paints[.red]), green = try #require(paints[.green])
                #expect(green.maxX <= red.minX + 2, "\(target)")
            }
        }
    }

    /// 브라우저는 사진의 EXIF 방향을 따르지만 Word 문서는 그러지 않는다
    @Test func photosKeepTheDirectionTheDocumentShows() async throws {
        try await withFolder { directory in
            let photo = try turnedPhoto()
            let url = try docx("<w:p>\(drawing("a", 80, 40))</w:p>", media: ["a": photo], in: directory)
            for target in targets where target != .docx {
                let paints = try shown(try await convert(url, .docx, to: target).url).paints
                #expect(isClose(paints[.red], width: 40, height: 40), "\(target) \(paints)")
                let red = try #require(paints[.red]), green = try #require(paints[.green])
                #expect(red.maxX <= green.minX + 2, "\(target)")
            }
            // TextEdit 문서는 방향을 따라 보인다: 6 은 시계 방향 90도이므로 빨강이 위, 초록이 아래
            let text = NSMutableAttributedString(string: "사진 ")
            let wrapper = FileWrapper(regularFileWithContents: photo)
            wrapper.preferredFilename = "photo.jpg"
            text.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
            let rtfd = directory.appending(path: "사진.rtfd")
            try text.fileWrapper(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
                .write(to: rtfd, originalContentsURL: nil)
            let original = try render(rtfd).paints
            let originalRed = try #require(original[.red]), originalGreen = try #require(original[.green])
            for target in targets {
                let paints = try shown(try await convert(rtfd, .rtfd, to: target).url).paints
                let red = try #require(paints[.red]), green = try #require(paints[.green])
                #expect(isClose(red, width: originalRed.width, height: originalRed.height), "\(target) \(paints) \(original)")
                #expect(isClose(green, width: originalGreen.width, height: originalGreen.height), "\(target) \(paints) \(original)")
                let isRedAbove = red.maxY <= green.minY + 2, wasRedAbove = originalRed.maxY <= originalGreen.minY + 2
                #expect(isRedAbove == wasRedAbove, "\(target)")
            }
        }
    }

    /// 왼쪽 빨강·오른쪽 초록인 40×20 JPEG 에 EXIF 방향 6
    private func turnedPhoto() throws -> Data {
        let source = try #require(CGImageSourceCreateWithData(try image([[.red, .green]]) as CFData, nil))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), [
            kCGImageDestinationLossyCompressionQuality: 1, kCGImagePropertyOrientation: 6,
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func otherFormatsBecomePNG() async throws {
        try await withFolder { directory in
            let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"><rect width=\"40\" height=\"20\" fill=\"rgb(20,20,220)\"/></svg>".utf8)
            let url = try docx(
                "<w:p>\(drawing("tiff", 40, 40))</w:p><w:p>\(drawing("gif", 60, 30))</w:p><w:p>\(drawing("svg", 80, 40))</w:p>",
                media: ["tiff": image([[.red]], type: .tiff), "gif": image([[.green]], type: .gif), "svg": svg], in: directory
            )
            for target in targets where target != .docx {
                let result = try await convert(url, .docx, to: target)
                let paints = try shown(result.url).paints
                #expect(result.notes.isEmpty)
                #expect(isClose(paints[.red], width: 40, height: 40) && isClose(paints[.green], width: 60, height: 30) && isClose(paints[.blue], width: 80, height: 40), "\(target) \(paints)")
            }
        }
    }

    // MARK: - 첨부로 든 그림

    /// 그림 하나가 든 웹 아카이브
    private func webArchive(_ body: String, picture: Data, extra: [(address: String, type: String, data: Data)] = [], in directory: URL) throws -> URL {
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

    @Test func webArchivesKeepTheirStructure() async throws {
        try await withFolder { directory in
            let body = "<h1>제목</h1><figure><img src=\"a.png\"><figcaption>설명</figcaption></figure><blockquote>인용</blockquote>"
                + "<div><img src=\"a.png\"><table border=\"1\"><tr><td>가</td><td>나</td></tr></table></div><div><img src=\"a.png\"><ul><li>하나</li><li>둘</li></ul></div>"
            let url = try webArchive(body, picture: image([[.red]]), in: directory)
            for target in targets {
                let result = try await convert(url, .webarchive, to: target)
                #expect(try result.notes.isEmpty && !containsMarker(result.url), "\(target) \(result.notes)")
                // 그림 뒤의 글은 제 문단에 남는다
                let lines = try DocumentPDFRenderer.load(result.url, pictures: DocumentPDFRenderer.preparePictures(result.url)).text.string
                    .components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                #expect(lines.filter { $0 == "\u{FFFC}" }.count == 3, "\(target) \(lines)")
                #expect(lines.contains("설명") && lines.contains("인용"), "\(target) \(lines)")
            }
            for keepsPictures in [true, false] {
                let html = try String(contentsOf: try await convert(url, .webarchive, to: .html, keepsPictures: keepsPictures).url, encoding: .utf8)
                #expect(html.contains("<h1") && html.contains("<blockquote") && html.contains("<table") && html.contains("<ul"))
                #expect(html.components(separatedBy: "<img").count == (keepsPictures ? 4 : 1))
            }
        }
    }

    /// 결과는 그림이 있어도 textutil 이 바로 바꾼 것과 같아야 한다
    @Test func webArchivesKeepTheirFormatting() async throws {
        try await withFolder { directory in
            let body = "<p>참고 <a href=\"http://localhost/x\">아주 긴 링크 제목입니다</a> 끝</p><p style=\"margin-left:40px;text-indent:20px\">들여쓰기 x<sub>2</sub></p>"
                + "<p dir=\"rtl\">שלום עולם</p><p><img src=\"a.png\"></p>"
            let url = try webArchive(body, picture: image([[.red]]), in: directory)
            let html = try String(contentsOf: try await convert(url, .webarchive, to: .html).url, encoding: .utf8)
            #expect(html.contains("<title>회의록</title>") && html.contains("text-indent: 20.0px") && html.contains("data:image/png"))
            #expect(html.contains("color: #000000"), "링크 색이 본문에 번지지 않는다")
            let document = try ZipReader(url: try await convert(url, .webarchive, to: .docx).url).data(for: "word/document.xml")
            let xml = String(decoding: document, as: UTF8.self)
            #expect(xml.contains("<w:bidi/>") && !xml.contains("<w:jc w:val=\"right\"/>") && xml.contains("<w:drawing>"))
        }
    }

    /// 받은 아카이브가 이 Mac 의 파일을 가리켜도 그 내용이 결과에 실리지 않는다
    @Test func webArchivesDoNotPullInFilesFromOutside() async throws {
        try await withFolder { directory in
            let secret = directory.appending(path: "secret.png")
            let secretData = try image([[.green, .blue]])
            try secretData.write(to: secret)
            let inline = try image([[.blue]])
            let body = "<p>가 <img src=\"\(secret.absoluteString)\"> 나 <img src=\"a.png\"> 다 <img src=\"data:image/png;base64,\(inline.base64EncodedString())\"></p>"
            let url = try webArchive(body, picture: image([[.red]]), in: directory)
            for target in targets {
                let result = try await convert(url, .webarchive, to: target)
                let paints = try shown(result.url).paints
                #expect(paints[.red] != nil && paints[.blue] != nil && paints[.green] == nil, "\(target)")
                #expect(result.notes == ["문서: \(try #require(DocumentPictures.note(missing: 1)))"], "\(target) \(result.notes)")
            }
        }
    }

    /// 아카이브에는 주소가 `[1]`, `|` 그대로 적히지만 요청은 퍼센트로 적혀 온다
    @Test func webArchiveAddressesWithOddCharactersAreFound() async throws {
        try await withFolder { directory in
            let body = "<link rel=\"stylesheet\" href=\"s.css?family=A|B\"><p>글 <span class=\"hidden\">감춘</span></p><p><img src=\"b[1]%20100%.png?w[]=1\"></p>"
            let url = try webArchive(body, picture: image([[.red]]), extra: [
                ("http://localhost/s.css?family=A|B", "text/css", Data(".hidden { display: none }".utf8)),
                ("http://localhost/b[1]%20100%.png?w[]=1", "image/png", image([[.blue]])),
            ], in: directory)
            for target in targets {
                let result = try await convert(url, .webarchive, to: target)
                let shown = try shown(result.url)
                #expect(result.notes.isEmpty && shown.paints[.blue] != nil && !shown.text.contains("감춘"), "\(target) \(result.notes) \(shown.text)")
            }
        }
    }

    /// 줄바꿈까지 걸친 링크 뒤의 그림도 고정 줄 높이에 잘리지 않고, 다른 문단의 줄 높이는 그대로다
    @Test func picturesAfterLinkedLinesAreNotCut() async throws {
        try await withFolder { directory in
            let style = NSMutableParagraphStyle()
            (style.minimumLineHeight, style.maximumLineHeight) = (17, 17)
            let text = NSMutableAttributedString(string: "참고 ")
            text.append(NSAttributedString(string: "홈페이지\n", attributes: [.link: URL(string: "https://example.com")!]))
            let wrapper = FileWrapper(regularFileWithContents: try image([[.red]]))
            wrapper.preferredFilename = "a.png"
            text.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
            text.append(NSAttributedString(string: "\n끝\n"))
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            let url = directory.appending(path: "링크.rtfd")
            try text.fileWrapper(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
                .write(to: url, originalContentsURL: nil)

            let result = try await convert(url, .rtfd, to: .rtf).url
            let read = try NSAttributedString(url: result, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
            let limits = read.string.components(separatedBy: "\n").dropLast().reduce(into: (location: 0, limits: [CGFloat]())) { state, line in
                let found = read.attribute(.paragraphStyle, at: state.location, effectiveRange: nil) as? NSParagraphStyle
                state.limits.append(found?.maximumLineHeight ?? -1)
                state.location += (line as NSString).length + 1
            }.limits
            #expect(limits == [17, 0, 17], "\(limits)")
        }
    }

    private func richTextBundle(_ parts: [(name: String, data: Data)], in directory: URL) throws -> URL {
        let text = NSMutableAttributedString(string: "첨부 ")
        for part in parts {
            let wrapper = FileWrapper(regularFileWithContents: part.data)
            wrapper.preferredFilename = part.name
            text.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
            text.append(NSAttributedString(string: "\n"))
        }
        let url = directory.appending(path: "첨부-\(UUID().uuidString).rtfd")
        try text.fileWrapper(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
            .write(to: url, originalContentsURL: nil)
        return url
    }

    @Test func attachedFilesAreNotPictures() async throws {
        try await withFolder { directory in
            let memo = Data("메모".utf8)
            let files = try await convert(richTextBundle([("memo.txt", memo)], in: directory), .rtfd, to: .html)
            #expect(try files.notes.isEmpty && String(contentsOf: files.url, encoding: .utf8).contains("memo.txt"))
            let mixed = try richTextBundle([("memo.txt", memo), ("a.png", image([[.red]])), ("이름만", image([[.green]]))], in: directory)
            for target in targets {
                let result = try await convert(mixed, .rtfd, to: target)
                let shown = try shown(result.url)
                #expect(result.notes.isEmpty && shown.text.contains("memo.txt"), "\(target) \(result.notes)")
                #expect(shown.paints[.red] != nil && shown.paints[.green] != nil, "\(target)")
            }
            // 이름으로 그림인 줄 모르는 첨부는 파일 아이콘 크기(32×32)가 아니라 제 크기로 놓는다
            let sizes = try await convert(richTextBundle([("a.png", image([[.red]])), ("이름만", image([[.red]]))], in: directory), .rtfd, to: .html)
            let widths = try String(contentsOf: sizes.url, encoding: .utf8).matches(of: /width="(\d+)" height="(\d+)"/).map { "\($0.1)x\($0.2)" }
            #expect(widths.count == 2 && widths[0] == widths[1] && widths[0] != "32x32", "\(widths)")
        }
    }

    /// HTML 에 담긴 그림들
    private func embeddedImages(_ url: URL) throws -> [(type: String, image: CGImage)] {
        try String(contentsOf: url, encoding: .utf8).matches(of: /data:image\/(\w+);base64,([^"]+)"/).map { match in
            let data = try #require(Data(base64Encoded: String(match.2)))
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            return (String(match.1), try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))
        }
    }

    /// 바깥쪽이 투명한 빨간 그림
    private func bitmap(width: Int, height: Int, space: CFString = CGColorSpace.sRGB, isFloat: Bool = false) throws -> CGImage {
        let info = isFloat
            ? CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
            : CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: isFloat ? 16 : 8, bytesPerRow: 0, space: CGColorSpace(name: space)!, bitmapInfo: info
        ))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        return try #require(context.makeImage())
    }

    private func encoded(_ images: [(CGImage, [CFString: Any])], as type: UTType) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, images.count, nil))
        for (image, properties) in images { CGImageDestinationAddImage(destination, image, properties as CFDictionary) }
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func attachedPicturesKeepTransparencyAndSharpness() async throws {
        try await withFolder { directory in
            let turned = try encoded([(bitmap(width: 40, height: 20), [kCGImagePropertyOrientation: 6])], as: .png)
            func resolution(_ dpi: Int) -> [CFString: Any] { [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] }
            let layered = try encoded([(bitmap(width: 50, height: 30), resolution(72)), (bitmap(width: 100, height: 60), resolution(144))], as: .tiff)
            let result = try await convert(richTextBundle([("turned.png", turned), ("layered.tiff", layered)], in: directory), .rtfd, to: .html)
            let images = try embeddedImages(result.url)
            #expect(images.map(\.type) == ["png", "png"] && images.allSatisfy { $0.image.alphaInfo != .none }, "투명한 부분이 흰 상자가 되지 않는다")
            #expect(images.map(\.image.width) == [20, 100], "두 배 그림을 쓴다")
            #expect(try String(contentsOf: result.url, encoding: .utf8).contains("width=\"50\" height=\"30\""))
        }
    }

    @Test func highRangePicturesAreKept() async throws {
        try await withFolder { directory in
            let tiff = try encoded([(bitmap(width: 40, height: 40, space: CGColorSpace.extendedLinearSRGB, isFloat: true), [:])], as: .tiff)
            let result = try await convert(docx("<w:p>\(drawing("a", 40, 40))</w:p>", media: ["a": tiff], in: directory), .docx, to: .html)
            #expect(try result.notes.isEmpty && embeddedImages(result.url).map(\.type) == ["png"])
        }
    }

    // MARK: - 넣지 못한 그림

    @Test func missingPicturesLeaveANoteAndNoMarker() async throws {
        try await withFolder { directory in
            let url = try docx(
                "<w:p>\(words("글"))\(drawing("web", 10, 10))\(drawing("emf", 10, 10))\(drawing("ok", 40, 40))</w:p>",
                media: ["emf": Data([1, 0, 0, 0, 0x6C, 0, 0, 0]), "ok": image([[.red]])], external: ["web": "https://example.com/a.png"], in: directory
            )
            for target in targets where target != .docx {
                let result = try await convert(url, .docx, to: target)
                #expect(result.notes == ["문서: 그림 2개는 넣지 못했습니다 (문서 밖 그림이거나 그릴 수 없는 형식)"])
                #expect(try !containsMarker(result.url))
                #expect(isClose(try shown(result.url).paints[.red], width: 40, height: 40))
            }
        }
    }

    @Test func textOnlyRoutesSayPicturesAreLost() async throws {
        try await withFolder { directory in
            let document = try threePictures(.docx, in: directory)
            // DOCX → HTML → Markdown·EPUB 의 첫 단계
            let result = try await convert(document.url, .docx, to: .html, keepsPictures: false)
            #expect(result.notes == ["문서: 그림 3개는 넣지 못했습니다 (이 변환은 글만 옮깁니다)"])
            #expect(try !String(contentsOf: result.url, encoding: .utf8).contains("<img"))
            // RTFD 의 그림 자리에 깨진 주소를 남기지 않는다
            let bundle = try threePictures(.rtfd, in: directory)
            let web = try await convert(bundle.url, .rtfd, to: .html, keepsPictures: false)
            #expect(try !String(contentsOf: web.url, encoding: .utf8).contains("<img"))
            #expect(web.notes.count == 1)
            // Pages 로 갈 때 거치는 DOC
            let word = try await convert(bundle.url, .rtfd, to: .doc)
            #expect(word.notes == ["문서: 그림 3개는 넣지 못했습니다 (이 변환은 글만 옮깁니다)"])
            // 텍스트로 바꿀 때 그림이 없는 것은 당연하다
            let text = try await convert(document.url, .docx, to: .txt)
            #expect(try text.notes.isEmpty && !containsMarker(text.url))
        }
    }

    @Test func webPagesSayTheirPicturesAreLost() async throws {
        try await withFolder { directory in
            let page = directory.appending(path: "쪽.html")
            try Data("<html><body><p>글<IMG src=\"a.png\"></p></body></html>".utf8).write(to: page)
            #expect(try await convert(page, .html, to: .rtf).notes == ["문서: 그림은 넣지 못했습니다. pandoc 을 설치하면 들어갑니다"])
            #expect(try await convert(page, .html, to: .txt).notes.isEmpty)
            let notes = ConversionNotes()
            let book = ConversionRequest(
                input: page, inputFormat: .html, target: .epub, output: directory.appending(path: "책.epub"), multipleOutputDirectory: nil,
                baseName: "책", quality: 0.9, progress: { _ in }
            )
            _ = try await ConversionNotes.$current.withValue(notes) { try await BuiltinTextBackend().convert(book) }
            #expect(notes.all == ["책: 그림은 넣지 못했습니다. pandoc 을 설치하면 들어갑니다"])
            try Data("<html><body><p>글</p></body></html>".utf8).write(to: page)
            #expect(try await convert(page, .html, to: .docx).notes.isEmpty)
        }
    }

    /// 본문이 UTF-16 이면 표식을 끼우지 못한다. textutil 은 읽는다.
    @Test func documentsWhosePicturesCannotBeFoundStillConvertTheirText() async throws {
        try await withFolder { directory in
            let source = try ZipReader(url: try docx("<w:p>\(words("앞 글"))\(drawing("a", 40, 40))</w:p>", media: ["a": image([[.red]])], in: directory))
            let part = "word/document.xml"
            let body = String(decoding: try source.data(for: part), as: UTF8.self).replacingOccurrences(of: "UTF-8", with: "UTF-16")
            var writer = ZipWriter()
            writer.copyEntries(of: source) { $0 != part }
            writer.addFile(part, data: try #require(body.data(using: .utf16)))
            let url = directory.appending(path: "유니코드.docx")
            try writer.archiveData().write(to: url)
            let result = try await convert(url, .docx, to: .html)
            #expect(try String(contentsOf: result.url, encoding: .utf8).contains("앞 글"))
            #expect(result.notes == ["문서: \(try #require(DocumentPictures.Preparation.failed.noteWhenUnused))"])
        }
    }

    @Test func documentsWithoutPicturesConvertAsBefore() async throws {
        try await withFolder { directory in
            let url = try docx("<w:p>\(words("그림 없는 글"))</w:p>", media: [:], in: directory)
            let result = try await convert(url, .docx, to: .html)
            #expect(try String(contentsOf: result.url, encoding: .utf8).contains("그림 없는 글"))
            #expect(result.notes.isEmpty)
        }
    }
}
