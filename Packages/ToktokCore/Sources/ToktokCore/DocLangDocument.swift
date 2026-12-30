import Foundation

/// DocLang XML (rhwp 가 HWP·HWPX 에서 뽑아 준 글의 짜임) → 한 파일짜리 HTML.
///
/// 글꼴·색·여백은 DocLang 에 없다. 제목, 문단, 목록, 표, 그림, 강조, 링크만 옮긴다. 다른 변환기(textutil, pandoc)가 이어받으므로
/// 뜻이 분명한 기본 태그만 쓴다.
public struct DocLangDocument {
    public struct ReadingError: Error {}

    public struct Page: Sendable {
        public let html: String
        /// 넣지 못한 그림의 수
        public let missingPictures: Int
        /// 번호가 있다는데 무엇인지 모르는 항목의 수
        public let missingNumbers: Int
        /// 그린 문서에는 보이는데 옮기지 못한 줄의 수
        public let missingLines: Int
        /// 그린 문서에는 보이지 않는데 들어간 문단의 수 (숨은 설명)
        public let hiddenParagraphs: Int
    }

    private let root: Element

    public init(_ data: Data) throws {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), let root = reader.root, root.name == "doclang" else { throw ReadingError() }
        self.root = root
    }

    /// 본문에 있는 그림의 주소들. 문서 순서.
    public var pictureAddresses: [String] {
        func addresses(in element: Element) -> [String] {
            element.name == "picture" ? [element.pictureAddress ?? ""] : element.elements.flatMap(addresses)
        }
        return addresses(in: root)
    }

    /// 머리말·꼬리말·각주 밖에 있는 그림의 수
    public var bodyPictureCount: Int {
        func count(in element: Element) -> Int {
            switch element.name {
            case "picture": 1
            case "page_header", "page_footer", "footnote": 0
            default: element.elements.reduce(0) { $0 + count(in: $1) }
            }
        }
        return count(in: root)
    }

    /// 자동 번호가 붙지 않는 문단들: 제목, 번호 목록의 첫 문단, 각주의 첫 문단이 아닌 것
    private static func plainTexts(in element: Element) -> [String] {
        if ["text", "caption"].contains(element.name) { return [element.text] }
        var result: [String] = [], isNumbered = element.name == "footnote"
        for part in element.elements {
            if part.name == "ldiv" {
                isNumbered = element.attributes["class"] == "ordered"
            } else {
                if part.name != "text" || !isNumbered { result += plainTexts(in: part) }
                isNumbered = false
            }
        }
        return result
    }

    /// `picture` 는 문서에 적힌 그림 주소를 HTML 에 넣을 주소로 바꾼다. 넣지 못하면 nil.
    /// `rendered` 가 있으면 자동 번호를 되살리고, 빠지거나 더 들어간 글을 센다.
    public func page(title: String, rendered: RenderedDocumentText? = nil, picture: @escaping (String) -> String?) -> Page {
        var rendered = rendered
        let isRunning = { (element: Element) in ["page_header", "page_footer"].contains(element.name) }
        rendered?.markPlain(root.elements.filter { !isRunning($0) }.flatMap(Self.plainTexts), running: root.elements.filter(isRunning).flatMap(Self.plainTexts))
        var writer = Writer(rendered: rendered, picture: picture)
        let content = writer.blocks(root.children)
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <title>\(HTMLText.escaped(title))</title>
        <style>
        body { font-family: -apple-system, "Apple SD Gothic Neo", sans-serif; }
        table { border-collapse: collapse; }
        th, td { border: 1px solid #999999; padding: 4px 8px; text-align: left; vertical-align: top; }
        img { max-width: 100%; }
        </style>
        </head>
        <body>
        \((writer.beginnings + content + writer.endings).joined(separator: "\n"))
        </body>
        </html>

        """
        return Page(
            html: html, missingPictures: writer.missingPictures, missingNumbers: writer.missingNumbers,
            missingLines: rendered?.linesMissing(from: writer.text, hasFormulas: writer.hasFormulas) ?? 0,
            hiddenParagraphs: rendered?.paragraphsMissing(writer.paragraphs) ?? 0
        )
    }

    // MARK: - 읽기

    private enum Child {
        case text(String)
        case element(Element)
    }

    private struct Element {
        let name: String
        let attributes: [String: String]
        var children: [Child] = []

        var elements: [Element] {
            children.compactMap { if case .element(let element) = $0 { element } else { nil } }
        }

        var pictureAddress: String? { elements.first { $0.name == "src" }?.attributes["uri"] }

        func trimmingLeadingSpaces() -> Element {
            guard case .text(let text) = children.first else { return self }
            var copy = self
            copy.children[0] = .text(String(text.drop { $0 == " " }))
            return copy
        }

        /// 요소 안의 보이는 글 전체
        var text: String {
            children.reduce(into: "") { result, child in
                switch child {
                case .text(let text): result += text
                case .element(let element) where Writer.emphasis[element.name] != nil || element.name == "href": result += element.text
                case .element: break
                }
            }
        }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        private(set) var root: Element?
        private var open: [Element] = []
        /// 아직 붙이지 않은 글. 파서는 `&amp;` 앞뒤를 따로 준다: 이어 붙여야 잇단 빈칸이 보인다.
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            appendText()
            open.append(Element(name: name, attributes: attributes))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            appendText()
            let finished = open.removeLast()
            if open.isEmpty { root = finished } else { open[open.count - 1].children.append(.element(finished)) }
        }

        private func appendText() {
            if !text.isEmpty, !open.isEmpty { open[open.count - 1].children.append(.text(text)) }
            text = ""
        }
    }

    // MARK: - 쓰기

    private struct Writer {
        private var rendered: RenderedDocumentText?
        private let picture: (String) -> String?
        private(set) var missingPictures = 0
        private(set) var missingNumbers = 0
        /// 문서 앞에 둘 머리말과 끝에 둘 꼬리말
        private(set) var beginnings: [String] = []
        private(set) var endings: [String] = []
        /// 옮긴 글 전체와 본문의 문단들 (그린 문서와 견줄 때)
        private(set) var text = ""
        private(set) var paragraphs: [String] = []
        private(set) var hasFormulas = false
        private var notes = 0
        private var runningTexts: Set<String> = []

        fileprivate static let emphasis = ["bold": "strong", "italic": "em", "underline": "u", "strikethrough": "s", "superscript": "sup", "subscript": "sub"]
        private static let linkSchemes: Set<String> = ["http", "https", "mailto", "tel"]

        init(rendered: RenderedDocumentText?, picture: @escaping (String) -> String?) {
            self.rendered = rendered
            self.picture = picture
        }

        mutating func blocks(_ children: [Child]) -> [String] {
            var result: [String] = []
            /// 각주가 달린 문단의 자리
            var noted: Int?
            let elements = children.compactMap { if case .element(let element) = $0 { element } else { nil } }
            for (index, element) in elements.enumerated() {
                if element.name == "footnote" {
                    let (mark, note) = footnote(element)
                    if let noted { result[noted] = Self.marked(result[noted], with: mark) }
                    result += note
                } else {
                    let added = block(element, isBeforeFormula: index + 1 < elements.count && elements[index + 1].name == "formula")
                    result += added
                    if !added.isEmpty { noted = result.count - 1 }
                }
            }
            return result
        }

        private mutating func block(_ element: Element, isBeforeFormula: Bool) -> [String] {
            switch element.name {
            case "text":
                paragraphs.append(element.text)
                // 번호가 있던 자리에는 빈칸이 이어져 있다 ("[그림  ] 매출")
                guard rendered?.pass(element.text) != true, element.text.contains("  "), let numbered = numberedLine(element) else { return paragraph(element) }
                return ["<p>\(numbered)</p>"]
            case "heading":
                paragraphs.append(element.text)
                let level = min(max(Int(element.attributes["level"] ?? "") ?? 1, 1), 6)
                let number = rendered?.label(for: element.text, goesOn: isBeforeFormula)
                if rendered != nil, number == nil, element.text.contains(where: { !$0.isWhitespace }) { missingNumbers += 1 }
                let content = line(element, number: number ?? "")
                return content.isEmpty ? [] : ["<h\(level)>\(content)</h\(level)>"]
            case "list":
                return element.attributes["class"] == "ordered" ? numberedItems(element, isBeforeFormula: isBeforeFormula) : [bulletedList(element)]
            case "table":
                return [table(element)]
            case "picture":
                guard let source = element.pictureAddress.flatMap(picture) else {
                    missingPictures += 1
                    return []
                }
                return ["<p><img src=\"\(HTMLText.escaped(source))\" alt=\"\"></p>"]
            case "formula":
                hasFormulas = true
                return ["<p><code>\(inline(element.children))</code></p>"]
            case "page_header":
                beginnings += newRunningText(element)
                return []
            case "page_footer":
                endings += newRunningText(element)
                return []
            case "group":
                return blocks(element.children)
            default:
                // thread, custom, location, page_break
                return []
            }
        }

        private mutating func paragraph(_ element: Element, number: String = "") -> [String] {
            let content = line(element, number: number)
            return content.isEmpty ? [] : ["<p>\(content)</p>"]
        }

        private mutating func line(_ element: Element, number: String) -> String {
            text += number
            let content = inline(element.children)
            guard !number.isEmpty else { return content }
            // "제1조(목적)" 은 붙여 쓴다
            return HTMLText.escaped(number) + (content.hasPrefix("(") ? "" : " ") + content
        }

        /// 구역마다 되풀이되는 머리말과 꼬리말은 처음 한 번만. 첫 쪽에 감춘 머리말은 숨은 글이 아니다.
        private mutating func newRunningText(_ element: Element) -> [String] {
            let known = paragraphs
            defer { paragraphs = known }
            // 쪽 번호만 있던 줄은 기호만 남는다 ("-  -")
            guard element.elements.contains(where: { $0.name != "text" || $0.text.contains { $0.isLetter || $0.isNumber } }) else { return [] }
            return blocks(element.children).filter { runningTexts.insert("\(element.name) \($0)").inserted }
        }

        /// DocLang 은 문장 속 자동 번호를 빼고 적는다 ("표   매출"): 그린 문서에서 같은 줄을 찾아 쓴다
        private mutating func numberedLine(_ element: Element) -> String? {
            guard element.elements.isEmpty, let line = rendered?.numbered(element.text) else { return nil }
            text += line
            return Self.keepingSpaces(HTMLText.escaped(line))
        }

        // MARK: 각주

        /// 본문에 붙일 표시와 각주의 글. DocLang 은 각주와 미주를 가리지 않아, 번호는 그린 문서에서 찾고 없으면 차례로 센다.
        private mutating func footnote(_ element: Element) -> (mark: String, note: [String]) {
            notes += 1
            let known = paragraphs
            defer { paragraphs = known }
            guard let first = element.elements.first, first.name == "text" else {
                return ("\(notes))", ["<p>\(notes))</p>"] + blocks(element.children))
            }
            // 글 앞의 빈칸은 번호가 있던 자리다
            let start = first.trimmingLeadingSpaces()
            let label = rendered?.label(for: start.text, expecting: "\(notes))", onlyWhole: true) ?? ""
            let mark = label.isEmpty ? "\(notes))" : label
            let opening = paragraph(start, number: mark)
            let rest = element.children.drop { if case .element = $0 { false } else { true } }.dropFirst()
            return (mark, opening + blocks(Array(rest)))
        }

        /// 문단의 끝에 각주 표시를 붙인다. DocLang 에는 문단 안 어디에 달렸는지가 없다.
        private static func marked(_ block: String, with mark: String) -> String {
            guard let end = ["</li>\n</ul>", "</p>"].first(where: block.hasSuffix) ?? block.firstMatch(of: /<\/h[1-6]>$/).map({ String($0.output) }) else { return block }
            return "\(block.dropLast(end.count))<sup>\(HTMLText.escaped(mark))</sup>\(end)"
        }

        // MARK: 칸과 줄

        /// 칸과 목록 항목 안의 내용. 문단은 줄바꿈으로 잇는다.
        private mutating func compact(_ children: [Child]) -> String {
            var result = "", endsWithText = false
            for part in blocks(children) {
                let isText = part.hasPrefix("<p>") && part.hasSuffix("</p>")
                if !result.isEmpty { result += isText && endsWithText ? "<br>" : "\n" }
                result += isText ? String(part.dropFirst(3).dropLast(4)) : part
                endsWithText = isText
            }
            return result
        }

        private mutating func inline(_ children: [Child]) -> String {
            children.reduce(into: "") { result, child in
                switch child {
                case .text(let text):
                    self.text += text
                    result += Self.keepingSpaces(HTMLText.escaped(text)).replacing("\n", with: "<br>")
                case .element(let element):
                    if let tag = Self.emphasis[element.name] {
                        result += "<\(tag)>\(inline(element.children))</\(tag)>"
                    } else if element.name == "href" {
                        let address = element.attributes["uri"] ?? "", text = inline(element.children)
                        let scheme = address.prefix { $0 != ":" }.lowercased()
                        result += Self.linkSchemes.contains(scheme) ? "<a href=\"\(HTMLText.escaped(address))\">\(text)</a>" : text
                    }
                }
            }
        }

        /// 서식의 빈칸("성    명")이 한 칸으로 줄지 않게 한다. 줄을 바꿀 수 있게 마지막 한 칸은 보통 빈칸으로 둔다.
        private static func keepingSpaces(_ text: String) -> String {
            text.replacing(/\ {2,}/) { String(repeating: "\u{A0}", count: $0.output.count - 1) + " " }
        }

        // MARK: 목록

        private func items(_ element: Element) -> [(marker: String?, children: [Child])] {
            var items: [(marker: String?, children: [Child])] = []
            for child in element.children {
                if case .element(let part) = child, part.name == "ldiv" {
                    items.append((part.elements.first { $0.name == "marker" }?.text, []))
                } else if !items.isEmpty {
                    items[items.count - 1].children.append(child)
                }
            }
            return items
        }

        private mutating func bulletedList(_ element: Element) -> String {
            "<ul>\n\(items(element).map { "<li>\(compact($0.children))</li>\n" }.joined())</ul>"
        }

        /// 번호를 `<ol>` 로 새로 매기지 않는다: 본문이 끼면 목록이 나뉘어 "제2조" 가 1 이 되고, "가." 나 "제1조" 같은 모양도 사라진다.
        private mutating func numberedItems(_ element: Element, isBeforeFormula: Bool) -> [String] {
            items(element).flatMap { item -> [String] in
                guard case .element(let first)? = item.children.first, first.name == "text" else {
                    missingNumbers += 1
                    return blocks(item.children)
                }
                let number = item.marker ?? rendered?.label(for: first.text, goesOn: isBeforeFormula) ?? ""
                if number.isEmpty { missingNumbers += 1 }
                paragraphs.append(first.text)
                let opening = paragraph(first, number: number), rest = Array(item.children.dropFirst())
                return opening + blocks(rest)
            }
        }

        // MARK: 표

        private struct Cell {
            let row: Int
            let column: Int
            let isHeader: Bool
            var rowSpan = 1
            var columnSpan = 1
            var children: [Child] = []
        }

        /// 칸은 격자 자리마다 표식 하나로 적혀 있다: ched·fcel·ecel 은 새 칸, lcel 은 왼쪽 칸, ucel 은 위 칸에 이어진다.
        private mutating func table(_ element: Element) -> String {
            var cells: [Cell] = []
            /// 자리마다 그 자리를 차지한 칸의 번호
            var grid: [[Int]] = [[]]
            var caption = ""
            for child in element.children {
                guard case .element(let part) = child else { continue }
                let row = grid.count - 1, column = grid[row].count
                switch part.name {
                case "caption":
                    caption = "<caption>\(numberedLine(part) ?? inline(part.children))</caption>\n"
                case "nl":
                    grid.append([])
                case "ched", "fcel", "ecel", "lcel", "ucel", "xcel":
                    let left = part.name == "lcel" && column > 0 ? grid[row][column - 1] : nil
                    let above = ["ucel", "xcel"].contains(part.name) && row > 0 && column < grid[row - 1].count ? grid[row - 1][column] : nil
                    let owner: Int
                    if let joined = left ?? above {
                        owner = joined
                        cells[owner].rowSpan = max(cells[owner].rowSpan, row - cells[owner].row + 1)
                        cells[owner].columnSpan = max(cells[owner].columnSpan, column - cells[owner].column + 1)
                    } else {
                        owner = cells.count
                        cells.append(Cell(row: row, column: column, isHeader: part.name == "ched"))
                    }
                    grid[row].append(owner)
                default:
                    if !cells.isEmpty { cells[cells.count - 1].children.append(child) }
                }
            }
            if grid.last?.isEmpty == true { grid.removeLast() }
            var rows = Array(repeating: "", count: grid.count)
            for cell in cells {
                let tag = cell.isHeader ? "th" : "td"
                let spans = (cell.rowSpan > 1 ? " rowspan=\"\(cell.rowSpan)\"" : "") + (cell.columnSpan > 1 ? " colspan=\"\(cell.columnSpan)\"" : "")
                rows[cell.row] += "<\(tag)\(spans)>\(compact(cell.children))</\(tag)>"
            }
            return "<table>\n\(caption)\(rows.map { "<tr>\($0)</tr>\n" }.joined())</table>"
        }
    }
}
