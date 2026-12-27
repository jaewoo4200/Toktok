import Foundation
import Testing
@testable import ToktokCore

@Suite("문서 쪽 나누기")
struct DocumentPaginationTests {
    private typealias Line = DocumentPagination.Line
    private typealias Cell = DocumentPagination.Cell

    /// 높이가 같은 줄을 `top` 부터 이어 놓는다. 글리프는 줄마다 하나.
    private func lines(_ count: Int, from top: Double = 0, height: Double = 10, glyph: Int = 0, cells: [Int] = []) -> [Line] {
        (0..<count).map { index in
            let y = top + Double(index) * height
            return Line(glyphs: NSRange(location: glyph + index, length: 1), top: y, bottom: y + height, cells: cells)
        }
    }

    private func cell(_ glyph: Int, _ length: Int, _ top: Double, _ bottom: Double, table: Int = 0, row: Int = 0, span: Int = 1) -> Cell {
        Cell(glyphs: NSRange(location: glyph, length: length), top: top, bottom: bottom, table: table, rows: row..<(row + span))
    }

    private func pages(_ lines: [Line], cells: [Cell] = [], height: Double = 100, maximum: Int = 100) -> [DocumentPagination.Page] {
        DocumentPagination.pages(lines: lines, cells: cells, pageHeight: height, maximumPages: maximum)
    }

    /// 모든 줄이 꼭 한 번씩, 쪽 안에 온전히 놓였는지
    private func expectComplete(_ pages: [DocumentPagination.Page], _ lines: [Line], height: Double = 100, sourceLocation: SourceLocation = #_sourceLocation) {
        let placed = pages.flatMap(\.lines).flatMap { Array($0.location..<NSMaxRange($0)) }
        #expect(placed.sorted() == lines.map(\.glyphs.location).sorted(), sourceLocation: sourceLocation)
        for page in pages {
            for line in lines where page.lines.contains(where: { NSLocationInRange(line.glyphs.location, $0) }) {
                #expect(line.top >= page.top - 0.01 && line.bottom <= page.bottom + 0.01, sourceLocation: sourceLocation)
                #expect(line.bottom - page.top <= height + 0.51, sourceLocation: sourceLocation)
            }
        }
    }

    /// 칸의 글이 놓인 쪽의 수
    private func pageCount(of cell: Cell, in pages: [DocumentPagination.Page]) -> Int {
        pages.count { page in page.lines.contains { NSIntersectionRange($0, cell.glyphs).length > 0 } }
    }

    @Test func linesFillPagesWithoutBeingCut() {
        let body = lines(25, height: 9)
        let result = pages(body)
        #expect(result.map(\.lines) == [[NSRange(location: 0, length: 11)], [NSRange(location: 11, length: 11)], [NSRange(location: 22, length: 3)]])
        #expect(result.map(\.top) == [0, 99, 198])
        expectComplete(result, body)
        #expect(pages([]).isEmpty)
    }

    /// 문단 뒤 간격은 쪽 아래로 넘쳐도 된다. `bottom` 은 간격을 뺀 값이다.
    @Test func spaceAfterTheLastLineDoesNotPushItAway() {
        let body = [
            Line(glyphs: NSRange(location: 0, length: 1), top: 0, bottom: 50), Line(glyphs: NSRange(location: 1, length: 1), top: 50, bottom: 100.3),
            Line(glyphs: NSRange(location: 2, length: 1), top: 130, bottom: 140),
        ]
        #expect(pages(body).map(\.lines) == [[NSRange(location: 0, length: 2)], [NSRange(location: 2, length: 1)]])
    }

    @Test func forcedBreaksStartANewPage() {
        var body = lines(6)
        for index in [1, 2, 5] { body[index].breaksPage = true }
        #expect(pages(body).map { $0.lines.map(\.length) } == [[2], [1], [3]], "마지막 줄 뒤의 쪽 나눔은 빈 쪽을 만들지 않는다")
        // 쪽 끝에 걸려 다음 쪽으로 간 줄의 쪽 나눔도 지킨다
        var tall = lines(4, height: 45)
        tall[2].breaksPage = true
        #expect(pages(tall).map { $0.lines.map(\.length) } == [[2], [1], [1]])
    }

    // MARK: - 표

    /// 한 쪽에 들어가는 행은 나누지 않고, 칸의 위 테두리부터 다음 쪽에 놓는다
    @Test func rowsMoveToTheNextPageWhole() {
        let body = lines(8) + lines(3, from: 92, glyph: 9, cells: [0])
        let result = pages(body, cells: [cell(9, 3, 88, 126)])
        #expect(result.map(\.lines) == [[NSRange(location: 0, length: 8)], [NSRange(location: 9, length: 3)]])
        #expect(result[1].top == 88 && result[0].bottom == 88)
        #expect(result[1].bottom >= 126)
    }

    /// 한 쪽보다 긴 행은 줄 사이에서 나뉜다. 글이 끝난 옆 칸도 테두리를 이어 그리도록 알린다.
    @Test func tallRowsSplitBetweenLines() {
        let cells = [cell(0, 1, 0, 254), cell(1, 25, 0, 254), cell(26, 1, 0, 254)]
        let body = lines(1, from: 2, cells: [0]) + lines(25, from: 2, glyph: 1, cells: [1]) + lines(1, from: 2, glyph: 26, cells: [2])
        let result = pages(body, cells: cells)
        #expect(result.count == 3)
        expectComplete(result, body)
        let sides = [NSRange(location: 0, length: 1), NSRange(location: 26, length: 1)]
        #expect(result.map(\.emptyCells) == [[], sides, sides])
        #expect(result[0].bottom <= 100, "이어지는 칸은 쪽 아래로 나가지 않는다")
    }

    /// 마지막 줄까지 들어간 행은 아래 여백과 테두리가 쪽 아래로 조금 나가도 그 쪽에서 닫는다
    @Test func theLastPageOfARowShowsItsBottomBorder() {
        let body = lines(20, from: 2, height: 9.7, cells: [0]) + lines(1, from: 230, glyph: 20)
        let result = pages(body, cells: [cell(0, 20, 0, 214)])
        #expect(result.map(\.top) == [0, 99, 230])
        #expect(result[1].bottom == 214)
    }

    /// 한 쪽보다 긴 행의 첫 줄이 들어가지 않으면 칸의 위 끝부터 다음 쪽에서 시작한다. 앞 쪽에 빈 상자를 남기지 않는다.
    @Test func tallRowsWithoutRoomForTheirFirstLineStartOnTheNextPage() {
        let body = lines(8) + lines(20, from: 95, glyph: 8, cells: [0])
        let result = pages(body, cells: [cell(8, 20, 82, 310)])
        #expect(result[0].bottom == 82 && result[0].emptyCells.isEmpty)
        #expect(result[1].top == 82)
        expectComplete(result, body)
        // 여백이 커서 칸의 위 끝부터는 첫 줄이 한 쪽에 들어가지 않을 때도 빈 상자는 그리지 않는다
        let picture = Line(glyphs: NSRange(location: 1, length: 1), top: 50, bottom: 148, cells: [0])
        let padded = pages([lines(1)[0], picture], cells: [cell(1, 1, 10, 188)])
        #expect(padded.map(\.top) == [0, 50] && padded[0].emptyCells.isEmpty)
    }

    /// 옆 칸의 줄과 높이가 어긋나도 칸마다 제 자리에서 나뉜다
    @Test func columnsBreakIndependently() {
        // 둘째 칸: 짧은 줄, 30~120 을 차지하는 그림, 짧은 줄
        let side = [(0.0, 30.0), (30, 120), (120, 130)].enumerated().map {
            Line(glyphs: NSRange(location: 20 + $0.offset, length: 1), top: $0.element.0, bottom: $0.element.1, cells: [1])
        }
        let body = lines(20, cells: [0]) + side
        let result = pages(body, cells: [cell(0, 20, 0, 200), cell(20, 3, 0, 200)])
        expectComplete(result, body)
        #expect(result[0].lines == [NSRange(location: 0, length: 10), NSRange(location: 20, length: 1)])
        #expect(result[1].top == 30)
    }

    /// 여러 행에 걸친 칸은 행을 붙들지 않는다
    @Test func spanningCellsDoNotHoldRowsTogether() {
        let rows = (0..<6).map { cell(2 + $0, 1, Double($0) * 30, Double($0 + 1) * 30, row: $0) }
        let body = lines(2, cells: [0]) + (0..<6).map { index in
            Line(glyphs: NSRange(location: 2 + index, length: 1), top: Double(index) * 30 + 5, bottom: Double(index) * 30 + 15, cells: [1 + index])
        }
        let result = pages(body, cells: [cell(0, 2, 0, 180, span: 6)] + rows)
        #expect(result.map(\.top) == [0, 90])
        #expect(result.map(\.emptyCells) == [[], [NSRange(location: 0, length: 1)]], "걸친 칸의 테두리가 둘째 쪽에 이어진다")
        expectComplete(result, body)
    }

    /// 걸친 칸의 가운데에 놓인 글이 쪽 경계 바로 뒤에 있어도, 이미 지나간 칸의 위 끝으로 돌아가지 않는다
    @Test func centeredTextInASpanningCellDoesNotRewindThePage() {
        let rows = (0..<8).map { cell(1 + $0, 1, Double($0) * 25, Double($0 + 1) * 25, row: $0) }
        let body = [Line(glyphs: NSRange(location: 0, length: 1), top: 95, bottom: 105, cells: [0])] + (0..<8).map { index in
            Line(glyphs: NSRange(location: 1 + index, length: 1), top: Double(index) * 25 + 5, bottom: Double(index) * 25 + 15, cells: [1 + index])
        }
        let result = pages(body, cells: [cell(0, 1, 0, 200, span: 8)] + rows)
        #expect(result.map(\.top) == [0, 95, 175])
        #expect(result[0].emptyCells == [NSRange(location: 0, length: 1)])
        expectComplete(result, body)
    }

    /// 겹친 표: 바깥 행이 길어 나뉘어도 안쪽 행은 통째로 옮긴다
    @Test func innerRowsStayWholeInsideTallRows() {
        let body = lines(9, cells: [0]) + lines(4, from: 90, glyph: 9, cells: [0, 1]) + lines(7, from: 130, glyph: 13, cells: [0])
        let result = pages(body, cells: [cell(0, 20, 0, 200), cell(9, 4, 90, 130, table: 1)])
        #expect(result.map(\.top) == [0, 90, 190])
    }

    /// 나란한 두 칸에 표가 하나씩: 쪽 끝에 걸린 행만 다음 쪽으로 가고, 옆 표의 행은 쪽을 채운다
    @Test func sideBySideTablesFillTheirPages() {
        var body: [Line] = [], cells: [Cell] = []
        let heights = [18.0, 26.0], total = 18.0 * 78
        cells = [cell(0, 78, 0, total), cell(78, 54, 0, total)]
        for (column, height) in heights.enumerated() {
            for row in 0..<Int(total / height) {
                let glyph = column * 78 + row, top = Double(row) * height
                body.append(Line(glyphs: NSRange(location: glyph, length: 1), top: top + 3, bottom: top + height - 3, cells: [column, cells.count]))
                cells.append(cell(glyph, 1, top, top + height, table: 1 + column, row: row))
            }
        }
        let result = pages(body, cells: cells)
        expectComplete(result, body)
        #expect(result.count <= 19, "\(result.count)쪽 (내용은 14쪽 남짓)")
    }

    /// 앞 쪽에서 끝난 옆 표의 칸은 다음 쪽에 다시 그리지 않는다
    @Test func finishedCellsAreNotRepeated() {
        // 바깥 행의 두 칸. 왼쪽 안쪽 표: 0~75, 75~110 행. 오른쪽 안쪽 표: 0~98 을 차지하는 여러 행에 걸친 칸.
        let cells = [
            cell(0, 2, 0, 160), cell(2, 3, 0, 160),
            cell(0, 1, 0, 75, table: 1), cell(1, 1, 75, 110, table: 1, row: 1), cell(2, 1, 0, 98, table: 2, span: 2),
        ]
        let body = [
            Line(glyphs: NSRange(location: 0, length: 1), top: 5, bottom: 15, cells: [0, 2]), Line(glyphs: NSRange(location: 1, length: 1), top: 80, bottom: 90, cells: [0, 3]),
            Line(glyphs: NSRange(location: 2, length: 1), top: 5, bottom: 15, cells: [1, 4]), Line(glyphs: NSRange(location: 3, length: 1), top: 100, bottom: 110, cells: [1]),
            Line(glyphs: NSRange(location: 4, length: 1), top: 140, bottom: 150, cells: [1]),
        ]
        let result = pages(body, cells: cells)
        #expect(result.map(\.top) == [0, 75])
        #expect(result[1].emptyCells.isEmpty)
        expectComplete(result, body)
    }

    // MARK: - 끝나는지

    /// 쪽보다 큰 줄은 한 쪽을 혼자 쓴다. 글 없는 긴 자리는 건너뛴다.
    @Test func oversizedLinesAndEmptyStretchesDoNotStall() {
        let tall = Line(glyphs: NSRange(location: 1, length: 1), top: 10, bottom: 400)
        let body = [lines(1)[0], tall, Line(glyphs: NSRange(location: 2, length: 1), top: 400, bottom: 410)]
        #expect(pages(body).map(\.lines) == [[NSRange(location: 0, length: 1)], [NSRange(location: 1, length: 1)], [NSRange(location: 2, length: 1)]])
        // 5000 높이의 칸 한가운데에 글 한 줄
        let centered = [Line(glyphs: NSRange(location: 0, length: 1), top: 2500, bottom: 2510, cells: [0]), Line(glyphs: NSRange(location: 1, length: 1), top: 5000, bottom: 5010)]
        #expect(pages(centered, cells: [cell(0, 1, 0, 5000)]).map(\.top) == [2500, 5000])
        // 여백 40 안쪽의, 한 쪽에 겨우 들어가는 행
        let inner = [Line(glyphs: NSRange(location: 0, length: 1), top: 45, bottom: 55, cells: [0, 1]), Line(glyphs: NSRange(location: 1, length: 1), top: 120, bottom: 130, cells: [0, 1])]
        #expect(pages(inner, cells: [cell(0, 2, 0, 180), cell(0, 2, 40, 138, table: 1)]).map(\.top) == [40])
    }

    @Test func neverExceedsTheMaximumPageCount() {
        #expect(pages(lines(1000), maximum: 7).count == 7)
    }

    /// 무작위 표(걸친 칸, 나란한 안쪽 표 포함)에서도 줄을 잃거나 자르지 않고, 한 쪽에 들어가는 행을 나누지 않고, 쪽을 낭비하지 않는다
    @Test func randomTablesKeepEveryLine() {
        var random = SeededGenerator(seed: 7)
        for _ in 0..<400 {
            var builder = RandomTables(random: random)
            for _ in 0..<Int.random(in: 1...8, using: &builder.random) { builder.addRow() }
            random = builder.random
            let result = pages(builder.lines, cells: builder.cells, maximum: 1000)
            expectComplete(result, builder.lines)
            for cell in builder.cells where cell.rows.count == 1 && cell.bottom - cell.top <= 100 {
                #expect(pageCount(of: cell, in: result) == 1, "한 쪽에 들어가는 행은 나뉘지 않는다")
            }
            // 걸친 행은 높아야 100 이라 두 쪽마다 적어도 한 쪽 분량은 나아간다
            #expect(Double(result.count) <= 2 * builder.bottom / 100 + 2, "\(result.count)쪽, 높이 \(builder.bottom)")
        }
    }

    @Test func longDocumentsPaginateQuickly() {
        let rows = 40_000
        let cells = (0..<rows).flatMap { row in (0..<3).map { cell(row * 3 + $0, 1, Double(row) * 14, Double(row + 1) * 14, row: row) } }
        let body = cells.enumerated().map { Line(glyphs: $1.glyphs, top: $1.top + 2, bottom: $1.bottom - 2, cells: [$0]) }
        let clock = ContinuousClock()
        var count = 0
        let elapsed = clock.measure { count = pages(body, cells: cells, height: 730, maximum: 20_000).count }
        #expect(count == 770 && elapsed < .seconds(5))
    }
}

/// 무작위 표를 만든다: 행마다 칸 1~3개, 칸에는 줄들이나 안쪽 표. 가끔 두 행에 걸친 칸이 붙는다.
private struct RandomTables {
    var random: SeededGenerator
    var lines: [DocumentPagination.Line] = []
    var cells: [DocumentPagination.Cell] = []
    var bottom = 0.0
    private var row = 0
    private var tables = 1

    init(random: SeededGenerator) { self.random = random }

    mutating func addRow() {
        let top = bottom, span = Int.random(in: 0..<4, using: &random) == 0
        let first = cells.count
        var bottoms: [Double] = []
        if span { bottoms.append(addCell(top: top, rows: row..<(row + 2), nests: false)) }
        let beside = cells.count
        for _ in 0..<Int.random(in: 1...3, using: &random) { bottoms.append(addCell(top: top, rows: row..<(row + 1), nests: true)) }
        bottom = bottoms.max()!
        close(from: beside, at: bottom, rows: row..<(row + 1))
        row += 1
        guard span else { return }
        // 걸친 칸 옆의 둘째 행
        let second = cells.count
        let end = addCell(top: bottom, rows: row..<(row + 1), nests: true)
        close(from: second, at: end, rows: row..<(row + 1))
        bottom = end
        cells[first].bottom = end
        row += 1
    }

    /// 바깥 표의 칸들은 그 행의 가장 긴 칸에 높이를 맞춘다
    private mutating func close(from index: Int, at bottom: Double, rows: Range<Int>) {
        for position in index..<cells.count where cells[position].table == 0 && cells[position].rows == rows { cells[position].bottom = bottom }
    }

    private mutating func addCell(top: Double, rows: Range<Int>, nests: Bool) -> Double {
        let index = cells.count, first = lines.count
        cells.append(.init(glyphs: NSRange(), top: top, bottom: top, table: 0, rows: rows))
        var cursor = top + 3
        if nests, Bool.random(using: &random) {
            let table = tables
            tables += 1
            for inner in 0..<Int.random(in: 1...12, using: &random) {
                let innerTop = cursor, innerIndex = cells.count, innerFirst = lines.count
                cells.append(.init(glyphs: NSRange(), top: innerTop, bottom: innerTop, table: table, rows: inner..<(inner + 1)))
                cursor += 2
                addLines(1...3, at: &cursor, cells: [index, innerIndex])
                cursor += 2
                cells[innerIndex].bottom = cursor
                cells[innerIndex].glyphs = NSRange(location: innerFirst, length: lines.count - innerFirst)
            }
        } else {
            addLines(1...20, at: &cursor, cells: [index])
        }
        cells[index].glyphs = NSRange(location: first, length: lines.count - first)
        cells[index].bottom = cursor + 3
        return cursor + 3
    }

    private mutating func addLines(_ count: ClosedRange<Int>, at cursor: inout Double, cells: [Int]) {
        for _ in 0..<Int.random(in: count, using: &random) {
            let height = Double.random(in: 4...30, using: &random)
            lines.append(.init(glyphs: NSRange(location: lines.count, length: 1), top: cursor, bottom: cursor + height, cells: cells))
            cursor += height
        }
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 31)
    }
}
