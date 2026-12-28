import Foundation

/// textutil 이 쓴 결과 문서에서 표식이 놓인 자리를 알아낸다: 표 칸의 너비, 문단의 고정 줄 높이, 글자 묶음의 서식.
/// 표식의 위치(`offsets`)는 바이트이고 앞에서부터 온다. 결과의 값들은 그 순서대로이고, `positions` 는 그 자리를 가리킨다.

/// 문서에서 바꿀 바이트와 그 자리에 넣을 글
typealias DocumentChange = (range: Range<Int>, text: String)

/// 표 칸에서 글이 놓이는 너비
enum TableCellWidth {
    /// 이보다 좁은 칸은 잘못 적힌 것으로 본다
    private static let minimum = 12.0

    static func usable(_ width: Double) -> Double { max(minimum, width) }
}

/// RTF: 칸은 `\trowd … \cellxN` 으로 적은 다음 `\cell` 로 하나씩 끝난다. 겹친 표는 `\itap2` 와 `\nestcell` 을 쓴다.
struct RTFPictureSurroundings {
    /// 칸에서 문단이 쓸 수 있는 너비 (포인트). 표 밖이면 nil.
    private(set) var cellWidths: [Double?] = []
    private static let maximumNumber = Int(Int32.max)

    private var fixedLines: [FixedLine?] = []
    private var mergeStarts: [[Int]] = []

    /// 줄 높이가 `\sl-N` 으로 고정된 문단
    private struct FixedLine {
        let start: Int
        /// 다음 문단이 시작하는 자리. 다음 문단이 `\pard` 로 새로 시작하면 nil.
        var end: Int?
        let height: Int
    }

    private struct Cell {
        /// 오른쪽 끝 (트윕)
        let right: Int
        /// 왼쪽 칸에 합쳐진 칸 `\clmrg`, 합치기를 시작하는 칸 `\clmgf`
        let isMerged: Bool, startsMerge: Bool
        /// `\cellxN` 의 자리
        let offset: Int
    }

    private struct Row {
        var left = 0
        var gap = 108
        /// `\trwWidthN\trftsWidth3`: 너비가 정해진 표. 칸의 `\cellx` 는 그래도 쪽 너비로 적혀 있다.
        var width = 0
        var hasFixedWidth = false
        var cells: [Cell] = []
        var index = 0

        var cellWidth: Double? {
            guard cells.indices.contains(index), let end = cells.last?.right else { return nil }
            let start = index == 0 ? left : cells[index - 1].right
            let scale = hasFixedWidth && width > 0 && end > left ? min(1, Double(width) / Double(end - left)) : 1
            return (Double(cells[lastMerged].right - start) * scale - Double(2 * gap)) / 20
        }

        /// 지금 칸에 합쳐진 마지막 칸
        private var lastMerged: Int {
            var last = index
            while last + 1 < cells.count, cells[last + 1].isMerged { last += 1 }
            return last
        }

        /// 합치기를 시작한다고 적지 않은 채 오른쪽 칸들이 합쳐져 있으면 그 칸의 `\cellxN` 자리
        var unmarkedMergeStart: Int? {
            guard cells.indices.contains(index), lastMerged > index, !cells[index].isMerged, !cells[index].startsMerge else { return nil }
            return cells[index].offset
        }
    }

    private var index = 0
    private var rows: [Int: Row] = [:]
    private var level = 1
    private var isInTable = false
    private var isMergedCell = false
    private var startsMerge = false
    private var indents: [String: Int] = [:]
    private var paragraphStart = 0
    private var fixedHeight: Int?
    /// 지금 문단에 있는 표식들
    private var markersInParagraph: [Int] = []

    init(_ bytes: [UInt8], offsets: [Int]) {
        for offset in offsets {
            read(bytes, to: offset)
            markersInParagraph.append(cellWidths.count)
            cellWidths.append(cellWidth)
            mergeStarts.append(isInTable ? rows.filter { $0.key <= level }.compactMap(\.value.unmarkedMergeStart) : [])
            fixedLines.append(fixedHeight.map { FixedLine(start: paragraphStart, end: nil, height: $0) })
        }
        while !markersInParagraph.isEmpty, index < bytes.count { read(bytes, to: index + 1) }
    }

    /// 그림이 잘리지 않게 문서에서 바꿀 것
    func changes(for positions: [Int]) -> [DocumentChange] {
        // 고정 줄 높이에서는 그림이 한 줄 높이로 잘린다: 그 문단만 `\slN` (최소 높이)으로 바꿨다가 되돌린다
        var paragraphs = Set<Int>()
        let lines = positions.compactMap { fixedLines[$0] }.filter { paragraphs.insert($0.start).inserted }.flatMap { line in
            [(line.start..<line.start, "\\sl\(line.height) ")] + (line.end.map { [($0..<$0, "\\sl-\(line.height) ")] } ?? [])
        }
        // textutil 은 DOCX 의 합친 칸을 `\clmrg` 만으로 적는다. 시작하는 칸을 적어 주지 않으면 LibreOffice 는 합치지 않는다.
        return lines + Set(positions.flatMap { mergeStarts[$0] }).sorted().map { ($0..<$0, "\\clmgf ") }
    }

    private var cellWidth: Double? {
        guard isInTable else { return nil }
        // 안쪽 표가 바깥 칸보다 넓게 적힐 수 있다
        guard let width = rows.filter({ $0.key <= level }).compactMap(\.value.cellWidth).min() else { return nil }
        // 내어쓰기(음수)는 그만큼 넓어지지 않는 것으로 본다: 목록에서는 번호가 그 자리를 차지한다
        return TableCellWidth.usable(width - Double(indents.values.reduce(0) { $0 + max(0, $1) }) / 20)
    }

    private mutating func read(_ bytes: [UInt8], to limit: Int) {
        while index < min(limit, bytes.count) {
            index = bytes[index] == UInt8(ascii: "\\") ? readControl(in: bytes, at: index + 1) : index + 1
        }
    }

    /// `\` 다음부터 읽고, 그 다음 자리를 돌려준다
    private mutating func readControl(in bytes: [UInt8], at start: Int) -> Int {
        var end = start
        while end < bytes.count, (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(bytes[end] | 0x20) { end += 1 }
        guard end > start else {
            // `\` 와 줄바꿈은 문단의 끝이다. `\\`, `\{`, `\'e9` 처럼 글자가 아닌 것은 한 글자만 건너뛴다.
            if start < bytes.count, [0x0A, 0x0D].contains(bytes[start]) { endParagraph(nextStart: start + 1) }
            return start + 1
        }
        let word = String(decoding: bytes[start..<end], as: UTF8.self)
        let numberStart = end
        if end < bytes.count, bytes[end] == UInt8(ascii: "-") { end += 1 }
        while end < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[end]) { end += 1 }
        // 터무니없는 값(잘못된 문서)끼리 더해도 넘치지 않게 한다
        let number = Int(String(decoding: bytes[numberStart..<end], as: UTF8.self)).map { min(max($0, -Self.maximumNumber), Self.maximumNumber) }
        // 제어어 바로 뒤의 빈칸 하나는 글이 아니다
        if end < bytes.count, bytes[end] == UInt8(ascii: " ") { end += 1 }
        handle(word, number, in: (start - 1)..<end)
        return end
    }

    private mutating func endParagraph(nextStart: Int?) {
        for marker in markersInParagraph { fixedLines[marker]?.end = nextStart }
        markersInParagraph = []
        if let nextStart { paragraphStart = nextStart }
    }

    private mutating func handle(_ word: String, _ number: Int?, in range: Range<Int>) {
        switch word {
        case "pard": (isInTable, fixedHeight, indents) = (false, nil, [:])
        case "par": endParagraph(nextStart: range.upperBound)
        case "li", "ri", "fi": indents[word] = number ?? 0
        case "sl":
            fixedHeight = number.flatMap { $0 < 0 ? -$0 : nil }
            paragraphStart = range.upperBound
        case "intbl": isInTable = true
        case "itap": level = max(1, number ?? 1)
        case "trowd":
            rows = rows.filter { $0.key < level }
            rows[level] = Row()
            (isMergedCell, startsMerge) = (false, false)
        case "trleft": rows[level]?.left = number ?? 0
        case "trgaph": rows[level]?.gap = number ?? 0
        case "trwWidth": rows[level]?.width = number ?? 0
        case "trftsWidth": rows[level]?.hasFixedWidth = number == 3
        case "clmrg": isMergedCell = true
        case "clmgf": startsMerge = true
        case "cellx":
            rows[level]?.cells.append(Cell(right: number ?? 0, isMerged: isMergedCell, startsMerge: startsMerge, offset: range.lowerBound))
            (isMergedCell, startsMerge) = (false, false)
        case "cell", "nestcell":
            endParagraph(nextStart: nil)
            rows[word == "cell" ? 1 : level]?.index += 1
        default: break
        }
    }
}

/// ODT: textutil 은 칸 너비를 언제나 똑같이 나눈다
struct OpenDocumentPictureSurroundings {
    /// textutil 이 칸 양쪽에 두는 여백 (0.0382인치씩)
    private static let cellPadding = 6.0
    /// 고정 줄 높이를 푼 스타일의 이름에 붙인다
    private static let relaxedSuffix = "tk"

    /// 칸에서 문단이 쓸 수 있는 너비 (포인트). 표 밖이면 nil.
    private(set) var cellWidths: [Double?] = []
    /// 표식이 든 문단의 스타일 이름이 적힌 자리
    private var styleReferences: [Range<Int>?] = []
    private var styles: [String: Style] = [:]
    private let bytes: [UInt8]

    /// 자리는 모두 문서의 바이트
    private struct Style {
        var range: Range<Int>
        let name: Range<Int>
        /// 고정 줄 높이가 있으면 그 속성 이름 ` fo:line-height=`
        var fixedLineHeight: Range<Int>?
        var indent = 0.0
    }

    init(_ bytes: [UInt8], offsets: [Int], areaWidth: Double) {
        self.bytes = bytes
        var scanner = XMLTagScanner(bytes)
        var remaining = offsets[...]
        var columns: [Int] = []
        var style: Style?, reference: Range<Int>?
        // 목록은 문단의 들여쓰기에 단계별 들여쓰기를 더한다. 안쪽 목록은 바깥 목록의 스타일을 잇는다.
        var lists: [String] = []
        var listStyle = "", listLevel = 0
        var listIndents: [String: [Int: Double]] = [:]

        while !remaining.isEmpty {
            let tag = scanner.next()
            while let offset = remaining.first, offset < tag?.range.lowerBound ?? .max {
                remaining.removeFirst()
                let indent = (reference.flatMap { styles[text($0)]?.indent } ?? 0) + (lists.last.flatMap { listIndents[$0]?[lists.count] } ?? 0)
                cellWidths.append(columns.isEmpty ? nil : TableCellWidth.usable(columns.reduce(areaWidth) {
                    TableCellWidth.usable($0 / Double(max(1, $1)) - Self.cellPadding)
                } - indent))
                styleReferences.append(reference)
            }
            guard let tag else { return }
            switch (tag.prefix, tag.name, tag.kind) {
            case ("table", "table", .open): columns.append(0)
            case ("table", "table", .close): _ = columns.popLast()
            case ("table", "table-column", .open), ("table", "table-column", .empty):
                guard !columns.isEmpty else { break }
                // 되풀이 수는 문서가 적은 값이라 상한을 둔다
                let count = scanner.attributes(of: tag)["number-columns-repeated"].flatMap(Int.init) ?? 1
                columns[columns.count - 1] += min(max(1, count), 1_000)
            case ("text", "p", .open), ("text", "h", .open): reference = value(of: "text:style-name", in: tag.range)
            case ("text", "list", .open): lists.append(scanner.attributes(of: tag)["style-name"] ?? lists.last ?? "")
            case ("text", "list", .close): _ = lists.popLast()
            case ("text", "list-style", .open): listStyle = scanner.attributes(of: tag)["name"] ?? ""
            case ("text", "list-level-style-bullet", .open), ("text", "list-level-style-number", .open):
                listLevel = scanner.attributes(of: tag)["level"].flatMap(Int.init) ?? 0
            case ("style", "list-level-properties", .open), ("style", "list-level-properties", .empty):
                listIndents[listStyle, default: [:]][listLevel] = Self.length(of: ["space-before", "min-label-width"], in: scanner.attributes(of: tag))
            case ("style", "style", .open): style = value(of: "style:name", in: tag.range).map { Style(range: tag.range, name: $0) }
            case ("style", "style", .close):
                if var finished = style {
                    finished.range = finished.range.lowerBound..<tag.range.upperBound
                    styles[text(finished.name)] = finished
                }
                style = nil
            case ("style", "paragraph-properties", .open), ("style", "paragraph-properties", .empty):
                let attributes = scanner.attributes(of: tag)
                style?.indent = Self.length(of: ["margin-left", "margin-right", "text-indent"], in: attributes)
                // 퍼센트와 `normal` 은 글자 크기를 따라가므로 그림이 잘리지 않는다
                if let height = attributes["line-height"], PictureLength.points(height) != nil {
                    style?.fixedLineHeight = bytes[tag.range].firstRange(of: Array(" fo:line-height=".utf8))
                }
            default: break
            }
        }
    }

    /// 고정 줄 높이에서는 그림이 한 줄 높이로 잘린다: 그 문단에만 최소 높이로 바꾼 스타일을 쓴다
    func changes(for positions: [Int]) -> [DocumentChange] {
        var copied = Set<Int>(), changed = Set<Int>()
        return positions.flatMap { position -> [DocumentChange] in
            guard let reference = styleReferences[position], let style = styles[text(reference)], let height = style.fixedLineHeight,
                  changed.insert(reference.lowerBound).inserted else { return [] }
            let rename = (reference.upperBound..<reference.upperBound, Self.relaxedSuffix)
            guard copied.insert(style.range.lowerBound).inserted else { return [rename] }
            let copy = text(style.range.lowerBound..<style.name.upperBound) + Self.relaxedSuffix + text(style.name.upperBound..<height.lowerBound)
                + " style:line-height-at-least=" + text(height.upperBound..<style.range.upperBound)
            return [(style.range.upperBound..<style.range.upperBound, copy), rename]
        }
    }

    /// 속성들에 적힌 길이의 합. 음수와 비율은 셈하지 않는다.
    private static func length(of names: [String], in attributes: [String: String]) -> Double {
        names.reduce(0) { $0 + max(0, attributes[$1].flatMap(PictureLength.points) ?? 0) }
    }

    private func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    /// 태그 안에서 속성값이 적힌 자리 (따옴표 안)
    private func value(of attribute: String, in tag: Range<Int>) -> Range<Int>? {
        guard let start = bytes[tag].firstRange(of: Array(" \(attribute)=\"".utf8))?.upperBound,
              let end = bytes[start..<tag.upperBound].firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        return start..<end
    }
}

/// DOCX: 표식이 든 글자 묶음(`w:r`)의 서식(`<w:rPr>…</w:rPr>`)
struct WordPictureSurroundings {
    private(set) var runProperties: [String] = []

    init(_ bytes: [UInt8], offsets: [Int]) {
        var scanner = XMLTagScanner(bytes)
        var remaining = offsets[...]
        var isInRun = false
        var start: Int?
        var properties = ""

        while let tag = scanner.next() {
            while let offset = remaining.first, offset < tag.range.lowerBound {
                remaining.removeFirst()
                runProperties.append(properties)
            }
            guard !remaining.isEmpty else { return }
            guard tag.prefix == "w" else { continue }
            switch (tag.name, tag.kind) {
            case ("r", .open): (isInRun, properties) = (true, "")
            case ("r", .close): (isInRun, properties) = (false, "")
            case ("rPr", .open) where isInRun: start = tag.range.lowerBound
            case ("rPr", .close):
                if let start { properties = String(decoding: bytes[start..<tag.range.upperBound], as: UTF8.self) }
                start = nil
            default: break
            }
        }
        runProperties.append(contentsOf: remaining.map { _ in "" })
    }
}
