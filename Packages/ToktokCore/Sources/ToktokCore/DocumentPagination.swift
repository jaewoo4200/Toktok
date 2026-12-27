import Foundation

/// 긴 종이 한 장에 이어서 앉힌 문서를 쪽으로 나눈다. 자리는 모두 그 종이 위의 세로 좌표다.
///
/// - 줄은 자르지 않는다. 쪽에 다 들어가지 않는 줄(그림도 줄에 놓인다)은 다음 쪽으로 간다.
/// - 한 쪽에 들어가는 표의 행은 통째로 다음 쪽으로 간다. 그 행만 간다: 나란한 칸에 든 다른 표는 제 쪽을 마저 채운다.
/// - 한 쪽보다 긴 행과 여러 행에 걸친 칸은 줄 사이에서 나뉜다. 칸마다 따로 나뉘고, 다음 쪽은 남은 줄 가운데 가장 위의 것부터 시작한다.
public struct DocumentPagination {
    public struct Line: Equatable, Sendable {
        public var glyphs: NSRange
        /// 줄의 위 끝과 아래 끝 (문단 앞뒤 간격은 빼고)
        public var top: Double
        public var bottom: Double
        /// 줄이 든 칸들의 번호 (바깥 칸부터)
        public var cells: [Int]
        /// 강제 쪽 나눔으로 끝나는 줄 (표 안의 것은 빼고)
        public var breaksPage: Bool

        public init(glyphs: NSRange, top: Double, bottom: Double, cells: [Int] = [], breaksPage: Bool = false) {
            self.glyphs = glyphs
            self.top = top
            self.bottom = bottom
            self.cells = cells
            self.breaksPage = breaksPage
        }
    }

    /// 표의 칸. 자리는 테두리까지이고, 표의 첫 행과 마지막 행은 표 자체의 테두리까지다.
    public struct Cell: Equatable, Sendable {
        public var glyphs: NSRange
        public var top: Double
        public var bottom: Double
        /// 어느 표의 (문서 전체에서 하나뿐인 번호) 어느 행들인지
        public var table: Int
        public var rows: Range<Int>

        public init(glyphs: NSRange, top: Double, bottom: Double, table: Int, rows: Range<Int>) {
            self.glyphs = glyphs
            self.top = top
            self.bottom = bottom
            self.table = table
            self.rows = rows
        }
    }

    public struct Page: Equatable, Sendable {
        /// 이 쪽에 보이는 구간. 배경과 테두리는 여기까지만 그린다.
        public let top: Double
        public let bottom: Double
        /// 이 쪽에 놓인 줄들. 옆 칸의 줄이 다른 쪽으로 가면 여러 도막이 된다.
        public let lines: [NSRange]
        /// 이 쪽에 걸쳐 있지만 글은 없는 칸마다 글리프 하나: 테두리와 배경은 이어서 그려야 한다
        public let emptyCells: [NSRange]
    }

    /// 함께 시작하고 끝나는 칸들: 한 행의 칸들, 또는 여러 행에 걸친 칸 하나
    private struct Group {
        var top: Double
        var bottom: Double
        var isRow: Bool
        var unplacedLines = 0
        var hasStarted = false
    }

    private struct RowKey: Hashable {
        let table: Int
        let row: Int
    }

    /// 이만큼 넘치는 것은 들어간 것으로 본다 (반올림)
    private static let tolerance = 0.5
    /// 마지막 줄 아래의 칸 여백과 테두리가 쪽 아래로 나갈 수 있는 길이
    private static let overhang = 24.0

    private let pageHeight: Double
    /// 위 끝 순서
    private let lines: [Line]
    private let cells: [Cell]
    private var groups: [Group] = []
    /// 칸마다 제 묶음과, 하나라도 시작했으면 칸의 위 끝이 이미 지나간 것인 묶음들
    private var groupOfCell: [Int] = []
    private var companions: [[Int]] = []
    /// 한 쪽에 들어가서 나누지 않을 행 (위 끝 순서)
    private var wholeRows: [Int] = []
    /// 두 쪽에 걸칠 수 있는 칸
    private var splitCells: [Int] = []
    /// 아직 담지 않은 줄: 앞에서 미룬 것과 `lines[next...]`
    private var postponed: [Line] = []
    private var next = 0

    /// `Line.cells` 는 `cells` 의 번호다
    public static func pages(lines: [Line], cells: [Cell], pageHeight: Double, maximumPages: Int) -> [Page] {
        var pagination = DocumentPagination(lines: lines, cells: cells, pageHeight: pageHeight)
        return pagination.run(maximumPages: maximumPages)
    }

    private init(lines: [Line], cells: [Cell], pageHeight: Double) {
        self.pageHeight = pageHeight
        self.lines = lines.sorted { ($0.top, $0.glyphs.location) < ($1.top, $1.glyphs.location) }
        self.cells = cells
        makeGroups()
        for line in lines {
            for cell in line.cells { groups[groupOfCell[cell]].unplacedLines += 1 }
        }
        wholeRows = groups.indices.filter { isWhole(groups[$0]) }.sorted { groups[$0].top < groups[$1].top }
        splitCells = cells.indices.filter { !isWhole(groups[groupOfCell[$0]]) }.sorted { cells[$0].glyphs.location < cells[$1].glyphs.location }
    }

    private func isWhole(_ group: Group) -> Bool {
        group.isRow && group.bottom - group.top <= pageHeight + Self.tolerance
    }

    private mutating func makeGroups() {
        var rows: [RowKey: Int] = [:]
        var starting: [RowKey: [Int]] = [:]
        var lastRow: [Int: Int] = [:]
        for cell in cells {
            let key = RowKey(table: cell.table, row: cell.rows.lowerBound)
            lastRow[cell.table] = max(lastRow[cell.table] ?? 0, key.row)
            if cell.rows.count <= 1, let row = rows[key] {
                groups[row].top = min(groups[row].top, cell.top)
                groups[row].bottom = max(groups[row].bottom, cell.bottom)
                groupOfCell.append(row)
                continue
            }
            groupOfCell.append(groups.count)
            starting[key, default: []].append(groups.count)
            if cell.rows.count <= 1 { rows[key] = groups.count }
            groups.append(Group(top: cell.top, bottom: cell.bottom, isRow: cell.rows.count <= 1))
        }
        companions = cells.enumerated().map { index, cell in
            guard cell.rows.count > 1 else { return [groupOfCell[index]] }
            // 잘못된 문서의 rowspan 은 표보다 훨씬 클 수 있다
            return (cell.rows.lowerBound...min(cell.rows.upperBound - 1, lastRow[cell.table] ?? 0)).flatMap { starting[RowKey(table: cell.table, row: $0)] ?? [] }
        }
    }

    // MARK: - 쪽마다

    private mutating func run(maximumPages: Int) -> [Page] {
        var pages: [Page] = []
        guard var top = firstTop(below: -.infinity) else { return pages }
        while pages.count < maximumPages {
            var placed = takeLines(from: top)
            if placed.isEmpty {
                guard let following = firstTop(below: top) else { return pages }
                // 글이 없는 자리는 건너뛴다
                guard following <= top + Self.tolerance else {
                    top = following
                    continue
                }
                // 쪽보다 큰 줄: 혼자 한 쪽을 쓴다
                guard let tallest = postponed.indices.min(by: { postponed[$0].top < postponed[$1].top }) else { return pages }
                placed = [postponed.remove(at: tallest)]
            }
            for group in Set(placed.flatMap(\.cells).map { groupOfCell[$0] }) { groups[group].hasStarted = true }
            for cell in placed.flatMap(\.cells) { groups[groupOfCell[cell]].unplacedLines -= 1 }
            let following = firstTop(below: top)
            pages.append(page(from: top, following: following, placed, shownTo: pages.last?.bottom ?? -.infinity))
            guard let following else { return pages }
            top = following
        }
        return pages
    }

    /// `top` 에서 시작하는 쪽에 놓을 줄들
    private mutating func takeLines(from top: Double) -> [Line] {
        let end = top + pageHeight
        while next < lines.count, lines[next].top < end {
            postponed.append(lines[next])
            next += 1
        }
        let cut = min(end, postponed.filter(\.breaksPage).map(\.bottom).min() ?? end)
        let moved = rowsCrossing(cut, below: top)
        let fits = { [groupOfCell] (line: Line) in
            line.top < cut && line.bottom <= cut + Self.tolerance && !line.cells.contains { moved.contains(groupOfCell[$0]) }
        }
        let placed = postponed.filter(fits)
        postponed.removeAll(where: fits)
        return placed
    }

    /// 쪽 끝에 걸려 다음 쪽으로 가는 행들
    private func rowsCrossing(_ cut: Double, below top: Double) -> Set<Int> {
        var crossing: Set<Int> = []
        var index = wholeRows.partitioningIndex { groups[$0].top >= cut }
        while index > 0, groups[wholeRows[index - 1]].top > top + Self.tolerance {
            index -= 1
            if groups[wholeRows[index]].bottom > cut + Self.tolerance { crossing.insert(wholeRows[index]) }
        }
        return crossing
    }

    /// 다음 쪽이 시작할 자리: 남은 줄의 위 끝. 그 줄에서 새로 시작하는 칸이 있으면 칸의 위 끝.
    private func firstTop(below top: Double) -> Double? {
        let coming = lines[next...]
        // 조금 아래의 줄이라도 칸의 여백과 테두리는 더 위에서 시작할 수 있다
        let near = coming.prefix { $0.top < coming[coming.startIndex].top + Self.overhang }
        return (postponed + near).map { line in
            line.cells.filter { cell in
                cells[cell].top > top + Self.tolerance && line.bottom - cells[cell].top <= pageHeight + Self.tolerance && !hasStarted(cell)
            }.map { cells[$0].top }.min().map { min($0, line.top) } ?? line.top
        }.min()
    }

    private func hasStarted(_ cell: Int) -> Bool {
        companions[cell].contains { groups[$0].hasStarted }
    }

    /// `shownTo`: 앞 쪽이 보여 준 끝. 거기서 끝난 칸은 다시 그리지 않는다.
    private func page(from top: Double, following: Double?, _ placed: [Line], shownTo: Double) -> Page {
        let end = top + pageHeight
        let present = Set(placed.flatMap(\.cells))
        // 글이 다 놓인 행은 아래 테두리까지 그린다
        let closing = present.map { groups[groupOfCell[$0]] }.filter { $0.unplacedLines == 0 && $0.bottom <= end + Self.overhang }.map(\.bottom)
        let bottom = (placed.map(\.bottom) + closing + [min(end, following ?? end)]).max() ?? end

        var runs: [NSRange] = []
        for range in placed.map(\.glyphs).sorted(by: { $0.location < $1.location }) {
            if let last = runs.last, NSMaxRange(last) == range.location {
                runs[runs.count - 1].length += range.length
            } else {
                runs.append(range)
            }
        }
        let emptyCells = splitCells.filter { index in
            let cell = cells[index]
            return cell.top < bottom - Self.tolerance && cell.bottom > max(top, shownTo) + Self.tolerance && !present.contains(index) && hasStarted(index)
        }
        return Page(top: top, bottom: bottom, lines: runs, emptyCells: emptyCells.map { NSRange(location: cells[$0].glyphs.location, length: 1) })
    }
}

private extension Array {
    /// 조건을 만족하지 않는 것들이 앞에 모여 있을 때, 만족하는 첫 자리
    func partitioningIndex(where belongsInSecond: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if belongsInSecond(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
