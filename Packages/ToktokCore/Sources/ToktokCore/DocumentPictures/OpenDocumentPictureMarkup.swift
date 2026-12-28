import Foundation

/// ODT 본문(`content.xml`)의 그림 자리에 표식을 끼운다.
///
/// - 그림은 `draw:frame` 안의 `draw:image` 다. 한 틀에 여럿이면 같은 그림의 다른 형식(SVG + PNG)이라 하나로 센다.
/// - 틀이 문단 안에 있으면 문단 글자로, 쪽에 붙어 문단 밖에 있으면 새 문단으로 표식을 넣는다.
/// - 그림으로 채운 도형은 그리지 못하므로 빠진 그림으로 센다.
/// - 변경 추적으로 지운 내용, 각주, 메모의 그림은 목록에도 넣지 않는다 (글도 결과에 나오지 않는다). 머리글·바닥글은 다른 부품이다.
public enum OpenDocumentPictureMarkup {
    /// 올바른 XML 이 아니면 nil (그림 없이 원래대로 읽으면 된다)
    public static func extract(from content: Data, marker: PictureMarker = PictureMarker()) -> PictureMarkup? {
        var parser = Parser(marker: marker, scanner: XMLTagScanner([UInt8](content)))
        return parser.run()
    }

    private struct Style {
        var clip: PictureInsets?
        var mirror: [Substring] = []
        var isFilledWithPicture = false
    }

    private struct Frame {
        var depth: Int
        var insertion: (offset: Int, needsParagraph: Bool)?
        var attributes: [String: String]
        var hasImage = false
        var references: [String] = []
    }

    /// 글자를 바로 담을 수 있는 요소
    private static let textContainers: Set<String> = ["p", "h", "span", "a", "ruby-base", "meta"]
    /// 문단을 담을 수 있는 요소
    private static let paragraphContainers: Set<String> = ["text", "section", "table-cell", "text-box", "list-item", "index-body"]
    private static let skippedContainers: Set<String> = ["tracked-changes", "note", "annotation"]
    private static let fillableShapes: Set<String> = ["custom-shape", "rect", "ellipse", "circle", "polygon", "regular-polygon", "path"]

    private struct Parser: XMLPictureParser {
        let marker: PictureMarker
        var scanner: XMLTagScanner
        var path: [XMLElement] = []
        var pictures: [EmbeddedPicture] = []
        var edits = ByteEdits()
        private var frames: [Frame] = []
        private var styles: [String: Style] = [:]
        private var styleName: String?

        init(marker: PictureMarker, scanner: XMLTagScanner) {
            self.marker = marker
            self.scanner = scanner
        }

        mutating func open(_ tag: XMLTag) {
            switch (tag.prefix, tag.name) {
            case ("style", "style"):
                styleName = scanner.attributes(of: tag)["name"]
            case ("style", "graphic-properties"):
                guard let styleName else { return }
                let attributes = scanner.attributes(of: tag)
                styles[styleName] = Style(
                    clip: attributes["clip"].flatMap(Self.clip), mirror: (attributes["mirror"] ?? "").split(separator: " "),
                    isFilledWithPicture: attributes["fill"] == "bitmap"
                )
            case ("draw", "frame"):
                frames.append(Frame(depth: path.count, insertion: insertionPoint(for: tag), attributes: scanner.attributes(of: tag)))
            case ("draw", "image"):
                guard ancestor(0) == "frame", !frames.isEmpty else { return }
                frames[frames.count - 1].hasImage = true
                if let href = scanner.attributes(of: tag)["href"], !href.isEmpty { frames[frames.count - 1].references.append(href) }
            case ("draw", let name) where OpenDocumentPictureMarkup.fillableShapes.contains(name):
                guard let style = scanner.attributes(of: tag)["style-name"], styles[style]?.isFilledWithPicture == true, !isSkipped else { return }
                pictures.append(EmbeddedPicture(source: .unsupported))
            default:
                break
            }
        }

        mutating func close(_ element: XMLElement) {
            guard let frame = frames.last, frame.depth == path.count else { return }
            frames.removeLast()
            guard frame.hasImage, !isSkipped else { return }
            if let insertion = frame.insertion {
                let text = marker.text(pictures.count)
                edits.insert(insertion.needsParagraph ? "<text:p>\(text)</text:p>" : text, at: insertion.offset)
            }
            let style = frame.attributes["style-name"].flatMap { styles[$0] } ?? Style()
            pictures.append(EmbeddedPicture(
                source: frame.references.isEmpty ? .unsupported : .references(frame.references),
                width: frame.attributes["width"].flatMap(PictureLength.points),
                height: frame.attributes["height"].flatMap(PictureLength.points),
                // 글상자 안의 비율은 본문이 아니라 글상자 너비의 것이다 (LibreOffice 는 캡션 달린 그림을 100% 로 적는다)
                relativeWidth: path.contains { $0.name == "text-box" } ? nil : frame.attributes["rel-width"].flatMap(Self.fraction),
                isInTableCell: path.contains { $0.name == "table-cell" },
                crop: style.clip.map(PictureCrop.points) ?? .none,
                quarterTurns: frame.attributes["transform"].map(Self.rotation) ?? 0,
                flipsHorizontally: style.mirror.contains("horizontal"), flipsVertically: style.mirror.contains("vertical")
            ))
        }

        private var isSkipped: Bool {
            path.contains { OpenDocumentPictureMarkup.skippedContainers.contains($0.name) }
        }

        /// 그림을 감싼 링크·묶음(`draw:a`, `draw:g`) 바깥 앞. 글자도 문단도 놓을 수 없는 곳이면 nil.
        private func insertionPoint(for tag: XMLTag) -> (offset: Int, needsParagraph: Bool)? {
            var offset = tag.range.lowerBound
            var index = path.count - 1
            while index >= 0, path[index].prefix == "draw", path[index].name == "a" || path[index].name == "g" {
                offset = path[index].start
                index -= 1
            }
            guard index >= 0 else { return nil }
            let parent = path[index].name
            if OpenDocumentPictureMarkup.textContainers.contains(parent) { return (offset, false) }
            return OpenDocumentPictureMarkup.paragraphContainers.contains(parent) ? (offset, true) : nil
        }

        /// "rect(위, 오른쪽, 아래, 왼쪽)" → 잘라 낸 길이. 잘라 낸 것이 없으면 nil.
        private static func clip(_ text: String) -> PictureInsets? {
            guard text.hasPrefix("rect("), text.hasSuffix(")") else { return nil }
            let sides = text.dropFirst(5).dropLast().split(whereSeparator: { $0 == "," || $0 == " " }).map { PictureLength.points(String($0)) ?? 0 }
            guard sides.count == 4 else { return nil }
            let insets = PictureInsets(left: sides[3], top: sides[0], right: sides[1], bottom: sides[2])
            return insets.isZero ? nil : insets
        }

        /// "50.0%" → 0.5. "scale" 같은 낱말은 nil (svg 크기를 쓴다).
        private static func fraction(_ text: String) -> Double? {
            guard text.hasSuffix("%"), let value = Double(text.dropLast()), value > 0, value.isFinite else { return nil }
            return min(1, value / 100)
        }

        /// "rotate (1.5708) translate (…)" → 시계 방향 90° 회전 수 (ODF 는 라디안, 반시계 방향)
        private static func rotation(_ transform: String) -> Int {
            guard let name = transform.range(of: "rotate"), let open = transform[name.upperBound...].firstIndex(of: "("),
                  let end = transform[open...].firstIndex(of: ")"),
                  let radians = Double(transform[transform.index(after: open)..<end].trimmingCharacters(in: .whitespaces)) else { return 0 }
            return quarterTurns(degrees: -radians * 180 / .pi)
        }
    }
}
