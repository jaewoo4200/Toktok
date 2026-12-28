import Foundation

/// 결과 문서에 넣을 그림 파일. 자르기와 회전은 이미 끝난 그림이고, 크기 단위는 포인트다.
public struct PictureFile: Equatable, Sendable {
    public enum Format: String, Sendable {
        case png, jpeg, gif

        var mediaType: String { "image/\(rawValue)" }
    }

    public var data: Data
    public var format: Format
    public var width: Double
    public var height: Double
    /// 글이 놓이는 너비에 대한 비율. 있으면 `width` 보다 우선한다 (`EmbeddedPicture.relativeWidth`).
    public var relativeWidth: Double?
    /// 원래 문서에서 표 칸 안에 있었다: `relativeWidth` 는 칸 너비에 대한 비율이다
    public var isInTableCell: Bool
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(
        data: Data, format: Format, width: Double, height: Double, relativeWidth: Double? = nil, isInTableCell: Bool = false,
        pixelWidth: Int, pixelHeight: Int
    ) {
        self.data = data
        self.format = format
        self.width = width
        self.height = height
        self.relativeWidth = relativeWidth
        self.isInTableCell = isInTableCell
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    /// 표 칸이나 쪽에 들어가게 비율을 지켜 줄인 크기
    fileprivate func size(in area: PageArea, cellWidth: Double? = nil) -> (width: Double, height: Double) {
        let available = min(area.width, cellWidth ?? area.width)
        // 표 칸의 비율은 칸 너비를 알 때만 쓴다 (textutil 의 DOCX 에는 표가 없다)
        let share = isInTableCell && cellWidth == nil ? nil : relativeWidth
        let scale = min((share.map { available * $0 } ?? min(width, available)) / width, area.height * PageArea.maximumPictureShare / height)
        return (width * scale, height * scale)
    }
}

/// 한 쪽에서 글이 놓이는 크기 (포인트)
struct PageArea: Equatable {
    /// 쪽 높이에서 그림이 차지할 수 있는 몫. 나머지는 같은 줄의 글자 자리다.
    static let maximumPictureShare = 0.95
    /// 이보다 좁거나 낮다고 적힌 쪽은 잘못 적힌 것으로 본다
    private static let minimumSide = 36.0

    var width: Double
    var height: Double

    /// Letter, 좌우 1.25인치·위아래 1인치 (RTF 와 Word 의 기본값)
    static let letter = PageArea(width: 432, height: 648)

    init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    /// 적히지 않았거나 이상하면 `letter`
    init(page: (width: Double, height: Double), horizontalMargins: Double, verticalMargins: Double) {
        let area = PageArea(width: page.width - horizontalMargins, height: page.height - verticalMargins)
        let isUsable = area.width >= Self.minimumSide && area.height >= Self.minimumSide && area.width.isFinite && area.height.isFinite
        self = isUsable ? area : .letter
    }
}

/// 변환된 문서에 남은 표식(`PictureMarker`)을 그 형식의 그림 표기로 바꾼다.
///
/// textutil 은 그림을 버리므로, 표식을 끼운 문서를 변환한 다음 결과의 표식 자리에 그림을 넣는다. 나머지 글은 한 글자도 바꾸지 않는다.
/// 표식은 모두 없앤다: 넣을 그림이 없는 것(`files[i]` 가 nil)과 두 번째로 나온 같은 표식은 지우기만 한다.
public enum PictureInsertion {
    /// 그림을 넣을 수 있는 결과 형식. 원시값은 확장자다.
    public enum Target: String, Sendable {
        case html, rtf, docx, odt

        public init?(_ format: FileFormat) {
            switch format {
            case .html: self = .html
            case .rtf: self = .rtf
            case .docx: self = .docx
            case .odt: self = .odt
            default: return nil
            }
        }
    }

    /// 묶음(DOCX·ODT)에 함께 넣을 그림 파일
    public struct Media: Equatable, Sendable {
        /// 문서가 이 그림을 가리키는 이름 (DOCX 의 관계 ID)
        public let id: String
        public let name: String
        public let format: PictureFile.Format
        public let data: Data
    }

    public struct Result: Sendable {
        public var data: Data
        /// 넣은 그림 수
        public var placed: Int
        public var media: [Media] = []
    }

    // MARK: - 한 파일짜리 문서

    /// 그림을 문서 안에 담는다 (data URI). textutil 이 만든 HTML 은 포인트를 그대로 px 로 적으므로 그림 크기도 그렇게 적는다.
    /// 창보다 넓은 그림은 비율을 지켜 줄어든다. 한도를 `100%` 로 적으면 표에서 그림 칸이 거의 0 으로 눌린다.
    public static func html(_ html: Data, marker: PictureMarker, files: [PictureFile?]) -> Result {
        insert(placements(of: files, marker: marker, in: html), into: [UInt8](html)) { file, _ in
            // 같은 까닭으로 표 칸 안에서는 비율 대신 적힌 크기를 쓴다
            let share = file.isInTableCell ? nil : file.relativeWidth
            let size = share.map { "width=\"\(decimal($0 * 100))%\"" } ?? "width=\"\(pixels(file.width))\" height=\"\(pixels(file.height))\""
            let style = "max-width: 95vw; height: auto; aspect-ratio: \(decimal(file.width)) / \(decimal(file.height))"
            return "<img src=\"data:\(file.format.mediaType);base64,\(file.data.base64EncodedString())\" alt=\"\" \(size) style=\"\(style)\">"
        }
    }

    /// GIF 는 RTF 에 넣을 수 없으므로 빠진다
    public static func rtf(_ rtf: Data, marker: PictureMarker, files: [PictureFile?]) -> Result {
        let area = rtfPageArea(String(decoding: rtf, as: UTF8.self))
        let bytes = [UInt8](rtf)
        let placements = placements(of: files.map { $0?.format == .gif ? nil : $0 }, marker: marker, in: rtf)
        let surroundings = RTFPictureSurroundings(bytes, offsets: placements.map(\.range.lowerBound))
        return insert(placements, into: bytes, with: surroundings.changes(for: filled(placements))) { file, position in
            let size = file.size(in: area, cellWidth: surroundings.cellWidths[position])
            return "{\\pict\(file.format == .jpeg ? "\\jpegblip" : "\\pngblip")\\picw\(file.pixelWidth)\\pich\(file.pixelHeight)"
                + "\\picwgoal\(twips(size.width))\\pichgoal\(twips(size.height))\n\(hexadecimal(file.data))}"
        }
    }

    // MARK: - DOCX

    /// word/document.xml. 결과의 `media` 는 `word/media/` 에 넣고 관계와 형식 목록에 적어야 한다.
    /// 그림마다 글자 묶음(`w:r`)을 따로 둔다: pandoc 은 한 묶음에서 첫 그림만 읽고 글은 버린다.
    public static func word(_ document: Data, marker: PictureMarker, files: [PictureFile?]) -> Result {
        let area = wordPageArea(String(decoding: document, as: UTF8.self))
        let bytes = [UInt8](document)
        let placements = placements(of: files, marker: marker, in: document)
        let surroundings = WordPictureSurroundings(bytes, offsets: placements.map(\.range.lowerBound))
        var media = MediaList()
        var number = 0
        var result = insert(placements, into: bytes) { file, position in
            number += 1
            let size = file.size(in: area)
            let drawing = wordDrawing(media.add(file), number: number, width: emu(size.width), height: emu(size.height))
            // 표식은 언제나 <w:t> 안에 있다
            return "</w:t></w:r><w:r>\(drawing)</w:r><w:r>\(surroundings.runProperties[position])<w:t xml:space=\"preserve\">"
        }
        result.media = media.items
        return result
    }

    private static func wordDrawing(_ item: Media, number: Int, width: Int, height: Int) -> String {
        let picture = "http://schemas.openxmlformats.org/drawingml/2006/picture"
        return "<w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"\(width)\" cy=\"\(height)\"/>"
            + "<wp:docPr id=\"\(number)\" name=\"Picture \(number)\"/>"
            + "<a:graphic xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><a:graphicData uri=\"\(picture)\"><pic:pic xmlns:pic=\"\(picture)\">"
            + "<pic:nvPicPr><pic:cNvPr id=\"\(number)\" name=\"\(item.name)\"/><pic:cNvPicPr/></pic:nvPicPr>"
            + "<pic:blipFill><a:blip r:embed=\"\(item.id)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>"
            + "<pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(width)\" cy=\"\(height)\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr>"
            + "</pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing>"
    }

    /// [Content_Types].xml 에 그림 형식을 더한다
    public static func wordContentTypes(_ xml: Data, adding media: [Media]) -> Data {
        let text = String(decoding: xml, as: UTF8.self)
        let formats = media.map(\.format).reduce(into: [PictureFile.Format]()) { if !$0.contains($1) { $0.append($1) } }
        let missing = formats.filter { text.range(of: "Extension=\"\($0.rawValue)\"", options: .caseInsensitive) == nil }
        return adding(missing.map { "<Default Extension=\"\($0.rawValue)\" ContentType=\"\($0.mediaType)\"/>" }.joined(), toRoot: "Types", of: text)
    }

    /// word/_rels/document.xml.rels 에 그림을 더한다
    public static func wordRelationships(_ xml: Data, adding media: [Media]) -> Data {
        let type = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
        let entries = media.map { "<Relationship Id=\"\($0.id)\" Type=\"\(type)\" Target=\"media/\($0.name)\"/>" }
        return adding(entries.joined(), toRoot: "Relationships", of: String(decoding: xml, as: UTF8.self))
    }

    // MARK: - ODT

    /// content.xml. 결과의 `media` 는 `Pictures/` 에 넣고 manifest 에 적어야 한다. 쪽 크기는 styles.xml 에 있다.
    public static func openDocument(_ content: Data, styles: Data?, marker: PictureMarker, files: [PictureFile?]) -> Result {
        let area = openDocumentPageArea(styles.map { String(decoding: $0, as: UTF8.self) } ?? "")
        let bytes = [UInt8](content)
        let placements = placements(of: files, marker: marker, in: content)
        let surroundings = OpenDocumentPictureSurroundings(bytes, offsets: placements.map(\.range.lowerBound), areaWidth: area.width)
        var media = MediaList()
        var number = 0
        var result = insert(placements, into: bytes, with: surroundings.changes(for: filled(placements))) { file, position in
            number += 1
            let size = file.size(in: area, cellWidth: surroundings.cellWidths[position])
            return "<draw:frame draw:name=\"Picture \(number)\" text:anchor-type=\"as-char\" svg:width=\"\(decimal(size.width))pt\" svg:height=\"\(decimal(size.height))pt\">"
                + "<draw:image xlink:href=\"Pictures/\(media.add(file).name)\" xlink:type=\"simple\" xlink:show=\"embed\" xlink:actuate=\"onLoad\"/></draw:frame>"
        }
        result.media = media.items
        return result
    }

    /// META-INF/manifest.xml 에 그림을 더한다
    public static func openDocumentManifest(_ xml: Data, adding media: [Media]) -> Data {
        let entries = media.map { "<manifest:file-entry manifest:media-type=\"\($0.format.mediaType)\" manifest:full-path=\"Pictures/\($0.name)\"/>" }
        return adding(entries.joined(), toRoot: "manifest:manifest", of: String(decoding: xml, as: UTF8.self))
    }

    // MARK: - 표식 바꾸기

    /// 표식 하나와 그 자리에 넣을 그림. 그림이 없으면 표식을 지우기만 한다.
    private struct Placement {
        let range: Range<Int>
        let file: PictureFile?
    }

    /// 문서에 나온 순서대로. 두 번째로 나온 같은 표식에는 그림이 없다.
    private static func placements(of files: [PictureFile?], marker: PictureMarker, in source: Data) -> [Placement] {
        // Latin-1 로 풀면 글자의 자리가 곧 바이트의 자리다. 표식은 ASCII 라 원래 인코딩과 상관없이 찾는다.
        let text = String(data: source, encoding: .isoLatin1) ?? ""
        var placed = Set<Int>()
        return marker.matches(in: text).map { match in
            let range = match.range.location..<NSMaxRange(match.range)
            guard files.indices.contains(match.index), let file = files[match.index], placed.insert(match.index).inserted else {
                return Placement(range: range, file: nil)
            }
            return Placement(range: range, file: file)
        }
    }

    /// 그림이 들어갈 자리들
    private static func filled(_ placements: [Placement]) -> [Int] { placements.indices.filter { placements[$0].file != nil } }

    /// `markup` 은 그림과 그 순번(`placements` 의 자리)을 받는다
    private static func insert(
        _ placements: [Placement], into bytes: [UInt8], with changes: [DocumentChange] = [], markup: (PictureFile, Int) -> String
    ) -> Result {
        var edits = ByteEdits()
        for change in changes { edits.replace(change.range, with: change.text) }
        for (position, placement) in placements.enumerated() {
            edits.replace(placement.range, with: placement.file.map { markup($0, position) } ?? "")
        }
        return Result(data: edits.applied(to: bytes), placed: placements.count { $0.file != nil })
    }

    /// 같은 그림은 한 번만 담는다
    private struct MediaList {
        private(set) var items: [Media] = []
        private var known: [Data: Int] = [:]

        mutating func add(_ file: PictureFile) -> Media {
            if let index = known[file.data] { return items[index] }
            let number = items.count + 1
            known[file.data] = items.count
            items.append(Media(id: "tkpic\(number)", name: "picture\(number).\(file.format.rawValue)", format: file.format, data: file.data))
            return items[number - 1]
        }
    }

    /// 뿌리 요소의 끝에 더한다. 뿌리가 `<Relationships …/>` 처럼 비어 있으면 연다.
    private static func adding(_ entries: String, toRoot name: String, of xml: String) -> Data {
        guard !entries.isEmpty else { return Data(xml.utf8) }
        if let end = xml.range(of: "</\(name)>", options: .backwards) {
            return Data((xml[..<end.lowerBound] + entries + xml[end.lowerBound...]).utf8)
        }
        guard let empty = xml.range(of: "/>", options: .backwards) else { return Data(xml.utf8) }
        return Data((xml[..<empty.lowerBound] + ">" + entries + "</\(name)>").utf8)
    }

    // MARK: - 쪽 크기

    private static func rtfPageArea(_ rtf: String) -> PageArea {
        func value(_ word: String, _ standard: Double) -> Double {
            firstMatch("\\\\\(word)([0-9]+)", in: rtf).flatMap { Double($0) } ?? standard
        }
        return PageArea(
            page: (value("paperw", 12_240) / 20, value("paperh", 15_840) / 20),
            horizontalMargins: (value("margl", 1_800) + value("margr", 1_800)) / 20, verticalMargins: (value("margt", 1_440) + value("margb", 1_440)) / 20
        )
    }

    private static func wordPageArea(_ xml: String) -> PageArea {
        let page = firstMatch("(<w:pgSz [^>]*>)", in: xml) ?? "", margins = firstMatch("(<w:pgMar [^>]*>)", in: xml) ?? ""
        func value(_ name: String, in tag: String) -> Double {
            (firstMatch(" w:\(name)=\"([0-9.]+)\"", in: tag).flatMap { Double($0) } ?? 0) / 20
        }
        return PageArea(
            page: (value("w", in: page), value("h", in: page)),
            horizontalMargins: value("left", in: margins) + value("right", in: margins), verticalMargins: value("top", in: margins) + value("bottom", in: margins)
        )
    }

    private static func openDocumentPageArea(_ styles: String) -> PageArea {
        let tag = firstMatch("(<style:page-layout-properties [^>]*>)", in: styles) ?? ""
        func value(_ name: String) -> Double { firstMatch(" fo:\(name)=\"([^\"]+)\"", in: tag).flatMap(PictureLength.points) ?? 0 }
        return PageArea(
            page: (value("page-width"), value("page-height")),
            horizontalMargins: value("margin-left") + value("margin-right"), verticalMargins: value("margin-top") + value("margin-bottom")
        )
    }

    /// 첫 묶음 `(…)` 에 맞은 글
    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    // MARK: - 숫자

    /// 언어 설정과 상관없이 소수점 아래 한 자리
    private static func decimal(_ value: Double) -> String { "\((value * 10).rounded() / 10)" }

    private static func pixels(_ points: Double) -> Int { whole(points) }

    private static func twips(_ points: Double) -> Int { whole(points * 20) }

    private static func emu(_ points: Double) -> Int { whole(points * 12_700) }

    /// 잘못된 문서에는 정수로 바꿀 수 없을 만큼 큰 크기가 적혀 있기도 하다
    private static func whole(_ value: Double) -> Int { Int(min(max(1, value.rounded()), Double(Int32.max))) }

    private static func hexadecimal(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(data.count * 2)
        for byte in data {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
