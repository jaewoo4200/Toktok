import AppKit
import ToktokCore

/// 속성 문자열을 쪽으로 나누고 그린다 (TextKit 1).
///
/// 쪽마다 텍스트 상자를 하나씩 주면 TextKit 은 쪽 끝에 걸린 표 행을 찌그러뜨리고(넘친 글은 그리지 않는다), 그림 앞에서 끝없이 돌기도 한다.
/// 그래서 긴 상자 하나에 한 번만 앉히고, 어느 줄이 어느 쪽에 갈지는 `DocumentPagination` 이 정한다.
struct DocumentPageLayout {
    let pages: [DocumentPagination.Page]
    private let storage: NSTextStorage
    private let outlines: [ObjectIdentifier: CGRect]
    private let layoutManager = NSLayoutManager()

    /// 강제 쪽 나눔 문자
    private static let pageBreak: unichar = 0x0C
    /// 한 문서의 최대 쪽 수 (잘못된 입력으로 끝없이 쪽을 만들지 않게)
    static let maximumPages = 20_000

    /// `storage` 의 문단 모양을 바꿀 수 있다 (칸보다 넓은 들여쓰기)
    init(_ storage: NSTextStorage, contentSize: CGSize) {
        self.storage = storage
        layoutManager.allowsNonContiguousLayout = false
        storage.addLayoutManager(layoutManager)
        let container = LongTextContainer(width: contentSize.width, pageHeight: contentSize.height, pageCount: Self.maximumPages)
        layoutManager.addTextContainer(container)

        Self.releaseSqueezedParagraphs(in: storage, layoutManager: layoutManager, container: container)
        let laidOut = layoutManager.glyphRange(for: container)
        let tables = TableOutlines(storage: storage, layoutManager: layoutManager, container: container, laidOut: laidOut)
        outlines = tables.outlines
        pages = DocumentPagination.pages(
            lines: Self.lines(in: storage, layoutManager: layoutManager, laidOut: laidOut, tables: tables),
            cells: tables.cells, pageHeight: contentSize.height, maximumPages: Self.maximumPages
        )
    }

    /// 뒤집힌 좌표계인 지금의 그래픽 문맥에 한 쪽을 그린다. `origin` 은 본문 영역의 왼쪽 위.
    func draw(_ page: DocumentPagination.Page, at origin: CGPoint, pageWidth: CGFloat) {
        let shifted = CGPoint(x: origin.x, y: origin.y - page.top)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: CGRect(x: 0, y: origin.y, width: pageWidth, height: page.bottom - page.top)).addClip()
        drawBackgrounds(page, at: shifted)
        NSGraphicsContext.restoreGraphicsState()
        for line in page.lines { layoutManager.drawGlyphs(forGlyphRange: line, at: shifted) }
    }

    /// 배경과 테두리. 글리프를 주면 감싼 표와 칸을 바깥부터 모두 칠하므로, 여러 도막일 때 둘째부터는 새로 나온 표나 칸의 자리만 칠한다
    /// (바깥 칸의 배경이 먼저 칠한 안쪽 칸을 덮지 않게).
    private func drawBackgrounds(_ page: DocumentPagination.Page, at origin: CGPoint) {
        var painted = Set<ObjectIdentifier>()
        for (index, glyphs) in (page.lines + page.emptyCells).enumerated() {
            let area = NSBezierPath()
            var found = Set<ObjectIdentifier>()
            var isTranslucent = false
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, line, _ in
                let around = Self.tableBlocks(at: layoutManager.characterIndexForGlyph(at: line.location), in: storage).flatMap { [$0.table, $0] }
                let outermost = around.map(ObjectIdentifier.init).first { !painted.contains($0) }
                let isKnown = outermost.map(found.contains) ?? false
                found.formUnion(around.map(ObjectIdentifier.init))
                guard !isKnown else { return }
                isTranslucent = isTranslucent || around.contains { (0.001..<0.999).contains($0.backgroundColor?.alphaComponent ?? 1) }
                area.appendRect((outermost.flatMap { outlines[$0] } ?? fragment).offsetBy(dx: origin.x, dy: origin.y))
            }
            NSGraphicsContext.saveGraphicsState()
            if index > 0 {
                area.addClip()
                if isTranslucent {
                    // 바깥 배경이 이 자리에 이미 칠해져 있다: 겹쳐 칠하면 진해지므로 종이부터 다시 칠한다
                    NSColor.white.setFill()
                    area.fill()
                }
            }
            layoutManager.drawBackground(forGlyphRange: glyphs, at: origin)
            NSGraphicsContext.restoreGraphicsState()
            painted.formUnion(found)
        }
    }

    /// 들여쓰기가 표 칸보다 넓은 문단은 글이 놓일 너비가 없어 그려지지 않는다: 들여쓰기를 없앤다
    private static func releaseSqueezedParagraphs(in storage: NSTextStorage, layoutManager: NSLayoutManager, container: NSTextContainer) {
        let visible = CharacterSet.whitespacesAndNewlines.inverted
        let text = storage.string as NSString
        var squeezed = IndexSet()
        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: container)) { _, used, _, glyphs, _ in
            guard used.width <= 0 else { return }
            let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            guard !squeezed.contains(characters.location), text.rangeOfCharacter(from: visible, range: characters).location != NSNotFound,
                  let paragraph = Range(text.paragraphRange(for: characters)) else { return }
            squeezed.insert(integersIn: paragraph)
        }
        guard !squeezed.isEmpty else { return }
        storage.beginEditing()
        for range in squeezed.rangeView {
            storage.enumerateAttribute(.paragraphStyle, in: NSRange(range)) { value, range, _ in
                guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
                (style.firstLineHeadIndent, style.headIndent, style.tailIndent) = (0, 0, 0)
                storage.addAttribute(.paragraphStyle, value: style, range: range)
            }
        }
        storage.endEditing()
    }

    // MARK: - 줄과 칸

    /// 그 자리의 문단을 감싼 표 칸들 (바깥부터)
    fileprivate static func tableBlocks(at index: Int, in storage: NSTextStorage) -> [NSTextTableBlock] {
        tableBlocks((storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle))
    }

    fileprivate static func tableBlocks(_ style: NSParagraphStyle?) -> [NSTextTableBlock] {
        (style?.textBlocks ?? []).compactMap { $0 as? NSTextTableBlock }
    }

    private static func lines(
        in storage: NSTextStorage, layoutManager: NSLayoutManager, laidOut: NSRange, tables: TableOutlines
    ) -> [DocumentPagination.Line] {
        let text = storage.string as NSString
        var lines: [DocumentPagination.Line] = []
        layoutManager.enumerateLineFragments(forGlyphRange: laidOut) { fragment, used, _, glyphs, _ in
            let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            guard characters.length > 0 else { return }
            // 쓰인 자리에는 문단 앞뒤 간격이 들지 않는다: 쪽의 맨 위와 맨 아래에서는 간격을 버린다
            let occupied = used.height > 0 ? used : fragment
            let cells = tableBlocks(at: characters.location, in: storage).compactMap { tables.indexes[ObjectIdentifier($0)] }
            lines.append(DocumentPagination.Line(
                glyphs: glyphs, top: occupied.minY, bottom: occupied.maxY, cells: cells,
                // 칸 안의 쪽 나눔은 따르지 않는다 (LibreOffice 처럼): 따르면 행이 옆 칸까지 갈린다
                breaksPage: cells.isEmpty && text.character(at: NSMaxRange(characters) - 1) == pageBreak
            ))
        }
        return lines
    }
}

/// 배치된 표와 칸의 자리
private struct TableOutlines {
    /// 표와 칸마다 테두리까지의 자리
    private(set) var outlines: [ObjectIdentifier: CGRect] = [:]
    private(set) var cells: [DocumentPagination.Cell] = []
    /// 칸 → `cells` 의 번호
    private(set) var indexes: [ObjectIdentifier: Int] = [:]

    private struct Placed {
        let block: NSTextTableBlock
        let glyphs: NSRange
        /// TextKit 이 칸에 준 자리. 표 자체의 테두리와, 합친 테두리의 절반은 이 밖에 그려진다.
        let frame: CGRect
    }

    init(storage: NSTextStorage, layoutManager: NSLayoutManager, container: NSTextContainer, laidOut: NSRange) {
        let placed = Self.placedBlocks(storage: storage, layoutManager: layoutManager, container: container, laidOut: laidOut)
        var lastRows: [ObjectIdentifier: Int] = [:]
        for cell in placed {
            let table = ObjectIdentifier(cell.block.table)
            let outline = cell.frame.expanded(by: cell.block.table.collapsesBorders ? cell.block.widths([.border], share: 0.5) : NSEdgeInsets())
            outlines[ObjectIdentifier(cell.block)] = outline
            outlines[table] = [outlines[table], outline, cell.frame.expanded(by: cell.block.table.widths([.border, .padding]))]
                .compactMap { $0 }.reduce(outline) { $0.union($1) }
            lastRows[table] = max(lastRows[table] ?? 0, cell.block.startingRow)
        }
        var numbers: [ObjectIdentifier: Int] = [:]
        for cell in placed {
            let table = ObjectIdentifier(cell.block.table), block = ObjectIdentifier(cell.block)
            guard let whole = outlines[table], let outline = outlines[block], let lastRow = lastRows[table] else { continue }
            let rows = cell.block.startingRow..<(cell.block.startingRow + max(1, cell.block.rowSpan))
            numbers[table] = numbers[table] ?? numbers.count
            indexes[block] = cells.count
            cells.append(DocumentPagination.Cell(
                glyphs: cell.glyphs, top: rows.lowerBound == 0 ? whole.minY : outline.minY, bottom: rows.upperBound > lastRow ? whole.maxY : outline.maxY,
                table: numbers[table] ?? 0, rows: rows
            ))
        }
    }

    private static func placedBlocks(
        storage: NSTextStorage, layoutManager: NSLayoutManager, container: NSTextContainer, laidOut: NSRange
    ) -> [Placed] {
        // RTF 에서 읽은 바깥 칸은 안쪽 표의 행 사이가 끊겨 있기도 하다
        var pieces: [ObjectIdentifier: [NSRange]] = [:]
        var blocks: [NSTextTableBlock] = []
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            for block in DocumentPageLayout.tableBlocks(value as? NSParagraphStyle) {
                let id = ObjectIdentifier(block)
                guard let known = pieces[id], let last = known.last else {
                    pieces[id] = [range]
                    blocks.append(block)
                    continue
                }
                pieces[id] = NSMaxRange(last) == range.location ? known.dropLast() + [NSUnionRange(last, range)] : known + [range]
            }
        }
        return blocks.compactMap { block in
            let glyphs = (pieces[ObjectIdentifier(block)] ?? [])
                .map { NSIntersectionRange(layoutManager.glyphRange(forCharacterRange: $0, actualCharacterRange: nil), laidOut) }.filter { $0.length > 0 }
            guard let first = glyphs.first, let last = glyphs.last else { return nil }
            let frames = glyphs.map { piece in
                // `boundsRect(for:glyphRange:)` 는 배치하면서 글리프 수가 달라진 칸(벵골어, 태국어 등)에서 빈 자리를 준다
                let frame = layoutManager.boundsRect(for: block, at: piece.location, effectiveRange: nil)
                return frame.isEmpty ? layoutManager.boundingRect(forGlyphRange: piece, in: container) : frame
            }
            return Placed(block: block, glyphs: NSUnionRange(first, last), frame: frames.reduce(frames[0]) { $0.union($1) })
        }
    }
}

private extension NSTextBlock {
    /// 네 변에서 `layers` 가 차지하는 너비. 비율로 적힌 것은 보지 않는다.
    func widths(_ layers: [NSTextBlock.Layer], share: CGFloat = 1) -> NSEdgeInsets {
        func total(_ edge: NSRectEdge) -> CGFloat {
            layers.filter { widthValueType(for: $0, edge: edge) == .absoluteValueType }.reduce(0) { $0 + width(for: $1, edge: edge) } * share
        }
        return NSEdgeInsets(top: total(.minY), left: total(.minX), bottom: total(.maxY), right: total(.maxX))
    }
}

private extension CGRect {
    func expanded(by insets: NSEdgeInsets) -> CGRect {
        CGRect(x: minX - insets.left, y: minY - insets.top, width: width + insets.left + insets.right, height: height + insets.top + insets.bottom)
    }
}

/// 문서 전체를 담는 긴 상자
final class LongTextContainer: NSTextContainer {
    /// 쪽 하나의 본문 높이. 그림은 이보다 커지지 않는다.
    let pageHeight: CGFloat

    init(width: CGFloat, pageHeight: CGFloat, pageCount: Int) {
        self.pageHeight = pageHeight
        super.init(size: CGSize(width: width, height: pageHeight * CGFloat(pageCount)))
        lineFragmentPadding = 0
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("LongTextContainer 는 저장하지 않는다")
    }
}
