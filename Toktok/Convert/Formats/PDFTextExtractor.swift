import AppKit
import CoreGraphics
import Foundation
import PDFKit

/// PDF → 글자 (내장 변환, F-31): TXT, Markdown, HTML, 표 행(스프레드시트), 속성 문자열(RTF/DOCX 용).
///
/// PDF 에는 문단·목록 같은 구조가 없고 "어디에 어떤 글꼴로 글자를 찍었나" 만 있다. 그래서 PDFKit 이 뽑아 준
/// 줄(page.attributedString 의 한 줄)마다 글꼴 크기·굵기·위치를 재서 구조를 추측한다. 규칙은 `blocks(from:)` 참고.
/// - 암호가 걸렸거나 열 수 없는 PDF, 글자가 하나도 없는 PDF(스캔 문서)는 DocumentFormatError.
/// - PDFKit 은 넓은 칸 틈·연속 공백·탭을 공백 하나로 뽑으므로, 칸 나누기는 글자 위치(characterBounds)로 틈을 잰다.
/// - 모두 동기 함수다. 메인 스레드가 아니어도 된다 (긴 PDF 는 runDetached 로).
enum PDFTextExtractor {
    /// 줄 하나와 그 모양
    struct Line: Sendable {
        var text: String
        /// 줄에서 글자 수가 가장 많은 글꼴 크기 (포인트, 0.5 단위로 반올림)
        var fontSize: CGFloat
        /// 공백이 아닌 글자의 절반 넘게 굵은 글꼴인가
        var isBold: Bool
        /// 쪽 번호 (0부터)
        var page: Int
        /// 쪽 위의 줄 영역 (PDF 좌표: 왼쪽 아래가 원점). 모르면 .zero
        var bounds: CGRect = .zero
        /// 넓은 틈·탭으로 나눈 칸. 틈이 없으면 [text]. `lines(at:)` 에서는 비어 있다 (재지 않음)
        var cells: [String] = []
    }

    /// Markdown/HTML 의 블록
    enum Block: Equatable, Sendable {
        case heading(level: Int, text: String)
        case paragraph(String)
        /// 번호 목록이면 ordered + number. "가." "①" 같은 표시는 글머리표 목록에 표시째 남긴다.
        case listItem(ordered: Bool, number: Int, text: String)
        /// 첫 행이 머리글
        case table([[String]])
    }

    /// 표 행에서 칸을 나누는 틈 (글꼴 크기 배수). 0.5em ≈ 공백 두 칸.
    static let cellGapForRows: CGFloat = 0.5
    /// Markdown/HTML 에서 표로 볼 틈 (더 엄격하게, 양쪽 정렬 문단을 표로 오해하지 않게)
    static let cellGapForTables: CGFloat = 1.0

    // MARK: - 공개 API

    /// 모든 쪽의 글자 (PDFPage.string). 쪽 사이는 빈 줄 하나, 공백뿐인 쪽은 건너뛴다. 끝에 줄바꿈 하나.
    static func plainText(at url: URL) throws -> String {
        let document = try open(url)
        var pages: [String] = []
        for index in 0..<document.pageCount {
            guard let string = document.page(at: index)?.string else { continue }
            let text = cleanPage(string)
            if !text.isEmpty { pages.append(text) }
        }
        guard !pages.isEmpty else { throw DocumentFormatError.noTextInPDF(url.lastPathComponent) }
        return pages.joined(separator: "\n\n") + "\n"
    }

    /// 줄 목록 (공백뿐인 줄은 뺀다). 칸(cells)은 재지 않는다.
    static func lines(at url: URL) throws -> [Line] {
        let document = try open(url)
        let lines = readLines(document, cellGap: nil)
        guard !lines.isEmpty else { throw DocumentFormatError.noTextInPDF(url.lastPathComponent) }
        return lines
    }

    /// PDF → Markdown. 규칙은 `blocks(from:)`.
    static func markdown(at url: URL) throws -> String {
        let document = try open(url)
        let lines = readLines(document, cellGap: cellGapForTables)
        guard !lines.isEmpty else { throw DocumentFormatError.noTextInPDF(url.lastPathComponent) }
        return markdown(from: blocks(from: lines))
    }

    /// PDF → HTML5 문서 (h1/h2/h3/p/ul/ol/li/table). 구조는 markdown 과 같다.
    static func html(at url: URL, title: String) throws -> String {
        let document = try open(url)
        let lines = readLines(document, cellGap: cellGapForTables)
        guard !lines.isEmpty else { throw DocumentFormatError.noTextInPDF(url.lastPathComponent) }
        return html(from: blocks(from: lines), title: title)
    }

    /// PDF → 스프레드시트 행: 비어 있지 않은 줄 하나가 한 행, 탭·공백 두 칸 이상·넓은 틈(0.5em 이상)에서 칸을 나눈다.
    /// 칸은 앞뒤 공백을 잘라 낸다. 쪽 사이에는 빈 행([]) 하나.
    static func tableRows(at url: URL) throws -> [[String]] {
        let document = try open(url)
        let lines = readLines(document, cellGap: cellGapForRows)
        guard !lines.isEmpty else { throw DocumentFormatError.noTextInPDF(url.lastPathComponent) }
        var rows: [[String]] = []
        var page = lines[0].page
        for line in lines {
            if line.page != page {
                rows.append([])
                page = line.page
            }
            rows.append(line.cells.isEmpty ? [line.text] : line.cells)
        }
        return rows
    }

    /// 모든 쪽의 속성 문자열(글꼴·크기·굵기 유지)을 이어 붙인 것. 쪽 사이 "\n\n", 공백뿐인 쪽은 건너뛴다.
    static func attributedText(at url: URL) throws -> NSAttributedString {
        let document = try open(url)
        let result = NSMutableAttributedString()
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index)?.attributedString,
                  !page.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if result.length > 0 {
                let attributes = result.attributes(at: result.length - 1, effectiveRange: nil)
                result.append(NSAttributedString(string: "\n\n", attributes: attributes))
            }
            result.append(page)
        }
        guard result.length > 0 else { throw DocumentFormatError.noTextInPDF(url.lastPathComponent) }
        return result
    }

    // MARK: - 열기와 줄 읽기

    static func open(_ url: URL) throws -> PDFDocument {
        let name = url.lastPathComponent
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw DocumentFormatError.unreadable(name) }
        guard let document = PDFDocument(url: url) else { throw DocumentFormatError.cannotParse(name) }
        if document.isLocked { throw DocumentFormatError.lockedPDF(name) }
        return document
    }

    /// 쪽마다 줄을 읽는다. `cellGap` 이 있으면 그 틈(글꼴 크기 배수)으로 칸을 나눈다.
    static func readLines(_ document: PDFDocument, cellGap: CGFloat?) -> [Line] {
        var lines: [Line] = []
        for pageIndex in 0..<document.pageCount {
            autoreleasepool {
                guard let page = document.page(at: pageIndex), let attributed = page.attributedString else { return }
                let string = attributed.string as NSString
                // 위치를 재려면 속성 문자열과 page.string 의 글자 번호가 같아야 한다
                let canMeasure = page.string == attributed.string
                string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byLines, .substringNotRequired]) { _, range, _, _ in
                    let text = cleanLine(string.substring(with: range))
                    guard !text.isEmpty else { return }
                    let (size, bold) = dominantFont(attributed, in: range)
                    var line = Line(text: text, fontSize: size, isBold: bold, page: pageIndex)
                    if canMeasure, let selection = page.selection(for: range) {
                        line.bounds = selection.bounds(for: page)
                    }
                    if let cellGap {
                        line.cells = canMeasure
                            ? splitCells(page: page, string: string, range: range, minimumGap: cellGap * size)
                            : splitCellsByText(string.substring(with: range))
                    }
                    lines.append(line)
                }
            }
        }
        return lines
    }

    /// 글자 수가 가장 많은 크기(0.5pt 단위)와, 굵은 글자가 절반을 넘는지
    private static func dominantFont(_ text: NSAttributedString, in range: NSRange) -> (CGFloat, Bool) {
        var counts: [CGFloat: Int] = [:]
        var boldCount = 0
        var total = 0
        text.enumerateAttribute(.font, in: range) { value, runRange, _ in
            let run = (text.string as NSString).substring(with: runRange)
            let visible = run.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
            guard visible > 0 else { return }
            total += visible
            guard let font = value as? NSFont else { return }
            let size = (font.pointSize * 2).rounded() / 2
            counts[size, default: 0] += visible
            if isBold(font) { boldCount += visible }
        }
        let size = counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key ?? 12
        return (size, total > 0 && boldCount * 2 > total)
    }

    /// 굵은 글꼴: 기호 특성 또는 이름(PDF 에 심은 글꼴은 "ABCDEF+Arial-BoldMT" 같은 이름만 믿을 수 있을 때가 많다)
    static func isBold(_ font: NSFont) -> Bool {
        if font.fontDescriptor.symbolicTraits.contains(.bold) { return true }
        let name = font.fontName.lowercased()
        return ["bold", "black", "heavy", "semibold", "demi"].contains { name.contains($0) }
    }

    /// 쪽 글자 정리: 줄바꿈을 \n 으로, 제어 문자 제거, 줄 끝 공백 제거, 앞뒤 빈 줄 제거
    static func cleanPage(_ text: String) -> String {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
            .components(separatedBy: "\n")
            .map { removeControls($0).replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) }
        var trimmed = lines[...]
        while let first = trimmed.first, first.trimmingCharacters(in: .whitespaces).isEmpty { trimmed = trimmed.dropFirst() }
        while let last = trimmed.last, last.trimmingCharacters(in: .whitespaces).isEmpty { trimmed = trimmed.dropLast() }
        return trimmed.joined(separator: "\n")
    }

    /// 줄 하나 정리: 제어 문자 제거, 앞뒤 공백 제거
    static func cleanLine(_ text: String) -> String {
        removeControls(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 탭을 뺀 제어 문자와 비문자(U+FFFE/U+FFFF)를 지운다
    private static func removeControls(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isRemovable) else { return text }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter { !isRemovable($0) })
        return String(scalars)
    }

    private static func isRemovable(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "\t" || scalar == "\n" { return false }
        return scalar.value < 0x20 || scalar.value == 0x7F || scalar.value == 0xFFFE || scalar.value == 0xFFFF
    }

    // MARK: - 칸 나누기

    /// 단어 사이 틈마다: 탭이나 공백 두 칸 이상이면 칸을 나누고, 공백 하나면 그 공백의 실제 너비를 재서 `minimumGap` 이상이면 나눈다.
    /// PDFKit 은 넓은 틈에 공백 하나를 넣어 주고, 그 공백의 선택 영역(selection)이 틈 전체에 걸친다.
    /// (`characterBounds(at:)` 는 글자 위치가 밀려 나오는 일이 있어 쓰지 않는다.) 칸은 앞뒤 공백을 자른다.
    private static func splitCells(page: PDFPage, string: NSString, range: NSRange, minimumGap: CGFloat) -> [String] {
        var cells: [String] = []
        var current = ""
        var spaceRun = ""
        var spaceRange = NSRange(location: NSNotFound, length: 0)
        string.enumerateSubstrings(in: range, options: .byComposedCharacterSequences) { substring, characterRange, _, _ in
            guard let substring else { return }
            if substring.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) {
                if spaceRun.isEmpty { spaceRange = characterRange } else { spaceRange.length = NSMaxRange(characterRange) - spaceRange.location }
                spaceRun += substring
                return
            }
            if !spaceRun.isEmpty, !current.isEmpty {
                var split = spaceRun.contains("\t") || spaceRun.count >= 2
                if !split, spaceRange.location != NSNotFound,
                   let gap = page.selection(for: spaceRange)?.bounds(for: page), gap.width >= minimumGap {
                    split = true
                }
                if split {
                    cells.append(current)
                    current = ""
                } else {
                    current += " "
                }
            }
            spaceRun = ""
            current += substring
        }
        if !current.isEmpty { cells.append(current) }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// 위치를 모를 때: 탭이나 공백 두 칸 이상에서만 나눈다
    static func splitCellsByText(_ text: String) -> [String] {
        let cleaned = removeControls(text)
        guard let regex = try? NSRegularExpression(pattern: #"\t+| {2,}"#) else { return [cleaned] }
        let ns = cleaned as NSString
        var cells: [String] = []
        var start = 0
        for match in regex.matches(in: cleaned, range: NSRange(location: 0, length: ns.length)) {
            cells.append(ns.substring(with: NSRange(location: start, length: match.range.location - start)))
            start = NSMaxRange(match.range)
        }
        cells.append(ns.substring(from: start))
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: - 구조 추측

    /// 줄 → 블록. 규칙:
    /// - 본문 크기 = 글자 수로 가장 흔한 글꼴 크기. 1.6배 이상 → 제목 1, 1.25배 이상 → 제목 2,
    ///   굵고 짧은(80자 미만) 줄이 마침표로 끝나지 않으면 → 제목 3. 같은 수준의 제목이 바로 이어지면 한 제목으로 합친다.
    /// - 글머리표(• ● ◦ ▪ - * · 등)·번호("1." "1)" "가." "①")로 시작하는 줄 → 목록 항목.
    ///   항목 다음 줄이 글머리표보다 들여 쓰여 있으면 그 항목의 이어지는 줄이다.
    /// - 본문 줄은 한 문단으로 이어 붙인다. 다음 경우에만 문단을 끊는다:
    ///   앞 줄이 문장을 끝내고(. ! ? 등) 보통 줄 너비보다 많이 짧을 때, 줄 사이가 보통보다 훨씬 벌어졌을 때,
    ///   다음 줄이 목록·제목일 때, 쪽이 바뀔 때.
    /// - 이어 붙일 때 "exam-" + "ple" 처럼 라틴 글자 사이의 줄 끝 하이픈은 지운다. 한자·가나끼리는 공백 없이, 그 밖에는 공백 하나로.
    /// - 넓은 틈으로 같은 수(2 이상)의 칸으로 나뉘는 줄이 둘 이상 이어지면 표.
    /// - 쪽 맨 위·맨 아래의 쪽 번호 줄("3", "- 3 -", "3 / 10", "Page 3")은 버린다.
    static func blocks(from input: [Line]) -> [Block] {
        let lines = dropPageNumbers(input)
        guard !lines.isEmpty else { return [] }
        let body = bodyFontSize(lines)
        let typicalWidth = typicalLineWidth(lines, body: body)
        let typicalPitch = typicalLinePitch(lines, body: body)

        enum Kind {
            case heading(Int)
            case list(ListMarker)
            case body
        }
        /// 번호 표시("1." "가." "①")는 앞 줄이 끝난 자리(문장 끝, 쌍점, 짧은 줄, 제목 다음, 쪽·큰 틈 다음)에서만 목록으로 본다.
        /// 한국어 글은 "…입니" / "다. …" 처럼 낱자에서 줄이 꺾이기도 하므로.
        func kind(of line: Line, numberedAllowed: Bool) -> Kind {
            if line.fontSize >= body * 1.6 { return .heading(1) }
            if line.fontSize >= body * 1.25 { return .heading(2) }
            if let marker = listMarker(line.text), !marker.numbered || numberedAllowed { return .list(marker) }
            if line.isBold, line.text.count < 80, !endsSentence(line.text), line.fontSize >= body * 0.9 { return .heading(3) }
            return .body
        }

        var blocks: [Block] = []
        var paragraph: [Line] = []
        /// 목록 항목: 표시, 첫 줄(들여쓰기 판정용), 이어지는 줄
        var listItem: (marker: ListMarker, first: Line, lines: [Line])?
        var heading: (level: Int, lines: [Line])?
        /// 표 후보 행 (두 행째가 오면 표로 확정)
        var table: [(line: Line, bigGap: Bool)] = []
        /// 앞 줄이 제목이었나
        var previousWasHeading = false

        /// 본문 줄 하나: 목록 항목에 이어지거나, 문단에 붙거나, 새 문단을 연다.
        /// 항목에 이어지는 줄 = 글머리표보다 들여 쓰였거나, 항목의 앞 줄이 줄 너비를 거의 다 채웠을 때(꺾인 줄).
        func appendBody(_ line: Line, bigGap: Bool) {
            if let item = listItem {
                let last = item.lines.last ?? item.first
                let indented = item.first.bounds != .zero && line.bounds != .zero
                    && line.bounds.minX > item.first.bounds.minX + item.first.fontSize * 0.4
                let wrapped = typicalWidth > 0 && width(of: last) >= typicalWidth * 0.85
                if !bigGap, indented || wrapped {
                    listItem?.lines.append(line)
                    previousWasHeading = false
                    return
                }
                flushList()
            }
            if let last = paragraph.last {
                let shortEnd = endsSentence(last.text) && width(of: last) < typicalWidth * 0.8
                if shortEnd || bigGap { flushParagraph() }
            }
            paragraph.append(line)
            previousWasHeading = false
        }

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let text = joinLines(paragraph.map(\.text))
            if !text.isEmpty { blocks.append(.paragraph(text)) }
            paragraph.removeAll()
        }
        func flushList() {
            guard let item = listItem else { return }
            let text = joinLines([item.marker.text] + item.lines.map(\.text))
            blocks.append(.listItem(ordered: item.marker.ordered, number: item.marker.number, text: text))
            listItem = nil
        }
        func flushHeading() {
            guard let current = heading else { return }
            blocks.append(.heading(level: current.level, text: joinLines(current.lines.map(\.text))))
            heading = nil
        }
        func flushTable() {
            guard !table.isEmpty else { return }
            let rows = table
            table.removeAll()
            if rows.count >= 2 {
                blocks.append(.table(rows.map(\.line.cells)))
            } else {
                // 한 행뿐이면 표가 아니다: 보통 본문 줄로
                appendBody(rows[0].line, bigGap: rows[0].bigGap)
            }
        }
        func flushAll() {
            flushTable()
            flushParagraph()
            flushList()
            flushHeading()
        }

        var index = 0
        var previous: Line?
        while index < lines.count {
            var line = lines[index]
            // 글머리표만 따로 뽑힌 줄: 다음 줄과 합친다
            if isBulletOnly(line.text), index + 1 < lines.count, lines[index + 1].page == line.page {
                let next = lines[index + 1]
                line = Line(text: line.text + " " + next.text, fontSize: next.fontSize, isBold: next.isBold, page: next.page,
                            bounds: line.bounds.union(next.bounds), cells: [])
                index += 1
            }
            defer {
                previous = line
                index += 1
            }
            let newPage = previous.map { $0.page != line.page } ?? true
            let bigGap = previous.map { !newPage && isBigGap(from: $0, to: line, pitch: typicalPitch, body: body) } ?? false
            if newPage { flushAll() }
            // 앞 줄이 끝난 자리: 제목 다음, 문장 끝·쌍점, 또는 줄 너비를 다 채우지 않은 줄(꺾인 줄이 아님)
            let numberedAllowed = newPage || bigGap || previousWasHeading || previous.map {
                endsSentence($0.text) || $0.text.hasSuffix(":") || $0.text.hasSuffix("：") || width(of: $0) < typicalWidth * 0.85
            } ?? true

            switch kind(of: line, numberedAllowed: numberedAllowed) {
            case .heading(let level):
                flushTable()
                flushParagraph()
                flushList()
                if let current = heading, current.level == level, !bigGap {
                    heading?.lines.append(line)
                } else {
                    flushHeading()
                    heading = (level, [line])
                }
                previousWasHeading = true
            case .list(let marker):
                flushTable()
                flushParagraph()
                flushList()
                flushHeading()
                listItem = (marker, line, [])
                previousWasHeading = false
            case .body:
                flushHeading()
                if line.cells.count >= 2 {
                    if let first = table.first, first.line.cells.count != line.cells.count || bigGap { flushTable() }
                    table.append((line, bigGap))
                    if table.count == 2 {
                        // 표로 확정: 앞의 문단·목록을 먼저 내보낸다
                        flushParagraph()
                        flushList()
                    }
                    previousWasHeading = false
                    continue
                }
                flushTable()
                appendBody(line, bigGap: bigGap)
            }
        }
        flushAll()
        return blocks
    }

    /// 본문 글꼴 크기: 글자 수로 가장 흔한 크기
    static func bodyFontSize(_ lines: [Line]) -> CGFloat {
        var counts: [CGFloat: Int] = [:]
        for line in lines { counts[line.fontSize, default: 0] += line.text.count }
        return counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key ?? 12
    }

    /// 보통 줄 너비: 본문 줄 너비의 80번째 백분위수 (끝줄처럼 짧은 줄에 끌려가지 않게)
    private static func typicalLineWidth(_ lines: [Line], body: CGFloat) -> CGFloat {
        let widths = lines.filter { abs($0.fontSize - body) < 0.6 }.map(width(of:)).sorted()
        guard !widths.isEmpty else { return 0 }
        return widths[min(widths.count - 1, Int(Double(widths.count) * 0.8))]
    }

    /// 보통 줄 간격(앞 줄 아래 끝 → 이 줄 아래 끝): 같은 쪽에서 이어지는 본문 줄 간격의 중앙값. 모르면 0.
    private static func typicalLinePitch(_ lines: [Line], body: CGFloat) -> CGFloat {
        var pitches: [CGFloat] = []
        for (a, b) in zip(lines, lines.dropFirst()) where a.page == b.page && a.bounds != .zero && b.bounds != .zero {
            guard abs(a.fontSize - body) < 0.6, abs(b.fontSize - body) < 0.6 else { continue }
            let pitch = a.bounds.minY - b.bounds.minY
            if pitch > 0 { pitches.append(pitch) }
        }
        guard !pitches.isEmpty else { return 0 }
        return pitches.sorted()[pitches.count / 2]
    }

    /// 줄 너비: 잰 너비, 모르면 글자 수 × 글꼴 크기의 절반
    private static func width(of line: Line) -> CGFloat {
        line.bounds.width > 0 ? line.bounds.width : CGFloat(line.text.count) * line.fontSize * 0.5
    }

    /// 두 줄 사이가 보통 줄 간격의 1.5배를 넘게 벌어졌나 (또는 위로 올라갔나: 다단 편집의 다음 단).
    /// 보통 줄 간격은 본문 기준이므로 큰 글꼴의 줄은 글꼴 크기에 비례해 늘려 본다.
    private static func isBigGap(from previous: Line, to line: Line, pitch: CGFloat, body: CGFloat) -> Bool {
        guard previous.bounds != .zero, line.bounds != .zero else { return false }
        let distance = previous.bounds.minY - line.bounds.minY
        if distance < -1 { return true }
        let size = max(previous.fontSize, line.fontSize)
        let expected = pitch > 0 ? pitch * max(1, size / max(1, body)) : size * 1.25
        return distance > expected * 1.5
    }

    /// 문장을 끝내는 줄인가: 닫는 따옴표·괄호를 뺀 마지막 글자가 . ! ? … 。 ！ ？
    static func endsSentence(_ text: String) -> Bool {
        let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "」", "』", "》", "〉"]
        var trimmed = Substring(text.trimmingCharacters(in: .whitespaces))
        while let last = trimmed.last, closers.contains(last) { trimmed = trimmed.dropLast() }
        guard let last = trimmed.last else { return false }
        return ".!?…。！？".contains(last)
    }

    /// 쪽 맨 위·맨 아래의 쪽 번호 줄을 뺀다
    private static func dropPageNumbers(_ lines: [Line]) -> [Line] {
        guard let regex = try? NSRegularExpression(
            pattern: #"^(?:(?:page|p\.)\s*)?[-–—]?\s*\d{1,4}\s*[-–—]?(?:\s*(?:/|of)\s*\d{1,4})?$"#, options: [.caseInsensitive]
        ) else { return lines }
        func isPageNumber(_ text: String) -> Bool {
            regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        var result: [Line] = []
        for (index, line) in lines.enumerated() {
            let first = index == 0 || lines[index - 1].page != line.page
            let last = index == lines.count - 1 || lines[index + 1].page != line.page
            if (first || last), isPageNumber(line.text) { continue }
            result.append(line)
        }
        return result
    }

    // MARK: - 목록 표시

    struct ListMarker: Equatable, Sendable {
        var ordered: Bool
        var number: Int
        /// 표시를 뺀 글 (글머리표 목록의 "가." "①" 같은 표시는 남긴다)
        var text: String
        /// 번호 표시("1." "가." "①")인가 — 글머리표(•)가 아니면 문맥을 보고 목록으로 받는다
        var numbered = false
    }

    /// 글머리표로 쓰이는 글자. U+F0B7 등은 Symbol/Wingdings 글꼴 글머리표가 사설 영역으로 뽑힌 것.
    static let bulletCharacters: Set<Character> = [
        "•", "●", "◦", "▪", "▫", "■", "□", "○", "◆", "◇", "▸", "►", "‣", "⁃", "∙", "·", "-", "–", "*",
        "\u{F0B7}", "\u{F0A7}", "\u{F076}", "\u{F0D8}", "\u{F0FC}",
    ]
    /// 한글 번호 ("가." "나)")
    private static let hangulOrdinals: Set<Character> = ["가", "나", "다", "라", "마", "바", "사", "아", "자", "차", "카", "타", "파", "하"]

    /// 줄 머리의 목록 표시. "-" "*" "–" 는 뒤에 공백이 있어야 하고, 그 밖의 글머리표는 바로 글이 붙어도 된다.
    static func listMarker(_ text: String) -> ListMarker? {
        guard let first = text.first else { return nil }
        if bulletCharacters.contains(first) {
            let rest = text.dropFirst()
            let needsSpace = first == "-" || first == "*" || first == "–"
            guard let next = rest.first else { return nil }
            if needsSpace, !next.isWhitespace { return nil }
            let content = rest.trimmingCharacters(in: .whitespaces)
            return content.isEmpty ? nil : ListMarker(ordered: false, number: 0, text: content)
        }
        // ① … ⑳
        if let scalar = first.unicodeScalars.first, (0x2460...0x2473).contains(scalar.value) {
            let content = text.dropFirst().trimmingCharacters(in: .whitespaces)
            return content.isEmpty ? nil : ListMarker(ordered: false, number: 0, text: "\(first) \(content)", numbered: true)
        }
        // 1. / 1) (세 자리까지: "2024. 10. 22." 같은 날짜는 목록이 아니다)
        let digits = text.prefix(while: { $0.isASCII && $0.isNumber })
        if !digits.isEmpty, digits.count <= 3 {
            let rest = text.dropFirst(digits.count)
            if let delimiter = rest.first, delimiter == "." || delimiter == ")",
               let space = rest.dropFirst().first, space.isWhitespace {
                let content = rest.dropFirst().trimmingCharacters(in: .whitespaces)
                if !content.isEmpty { return ListMarker(ordered: true, number: Int(digits) ?? 1, text: content, numbered: true) }
            }
            return nil
        }
        // 가. / 가)
        if hangulOrdinals.contains(first) {
            let rest = text.dropFirst()
            if let delimiter = rest.first, delimiter == "." || delimiter == ")",
               let space = rest.dropFirst().first, space.isWhitespace {
                let content = rest.dropFirst().trimmingCharacters(in: .whitespaces)
                if !content.isEmpty { return ListMarker(ordered: false, number: 0, text: "\(first)\(delimiter) \(content)", numbered: true) }
            }
        }
        return nil
    }

    private static func isBulletOnly(_ text: String) -> Bool {
        text.count == 1 && text.first.map { bulletCharacters.contains($0) && $0 != "-" && $0 != "*" } == true
    }

    // MARK: - 줄 잇기

    /// 줄들을 한 문단으로. 라틴 글자 사이의 줄 끝 하이픈("exam-" + "ple")과 줄 끝 소프트 하이픈은 지우고 붙인다.
    /// 대문자로 이어지면("Jean-" + "Paul") 하이픈은 남기고 붙인다. 한자·가나끼리는 공백 없이, 그 밖에는 공백 하나.
    static func joinLines(_ lines: [String]) -> String {
        var result = ""
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            guard let last = result.last, let next = line.first else {
                result += line
                continue
            }
            if last == "\u{00AD}" {
                result.removeLast()
                result += line
            } else if last == "-", result.count >= 2, isLatinLetter(result[result.index(before: result.index(before: result.endIndex))]),
                      isLatinLetter(next) {
                if next.isLowercase { result.removeLast() }
                result += line
            } else if isCJK(last), isCJK(next) {
                result += line
            } else {
                result += " " + line
            }
        }
        return result.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
    }

    private static func isLatinLetter(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.isLetter else { return false }
        return scalar.value < 0x0250 || (0x1E00...0x1EFF).contains(scalar.value)
    }

    /// 한자·가나 (한글은 띄어 쓰므로 아니다)
    private static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F: return true
        default: return false
        }
    }

    // MARK: - 출력

    /// 블록 → Markdown. 블록 사이는 빈 줄, 이어지는 목록 항목은 빈 줄 없이. 끝에 줄바꿈 하나.
    static func markdown(from blocks: [Block]) -> String {
        var parts: [String] = []
        var previousList: Bool?
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                parts.append("\n" + String(repeating: "#", count: min(6, max(1, level))) + " " + HTMLToMarkdown.escapeText(text))
                previousList = nil
            case .paragraph(let text):
                parts.append("\n" + HTMLToMarkdown.escapeLineStart(HTMLToMarkdown.escapeText(text)))
                previousList = nil
            case .listItem(let ordered, let number, let text):
                let marker = ordered ? "\(number)." : "-"
                let line = marker + " " + HTMLToMarkdown.escapeLineStart(HTMLToMarkdown.escapeText(text))
                // 같은 종류 목록은 붙이고, 종류가 바뀌면 빈 줄로 나눈다
                parts.append(previousList == ordered ? line : "\n" + line)
                previousList = ordered
            case .table(let rows):
                parts.append("\n" + markdownTable(rows))
                previousList = nil
            }
        }
        let text = parts.joined(separator: "\n").trimmingCharacters(in: .newlines)
        return text.isEmpty ? "" : text + "\n"
    }

    private static func markdownTable(_ rows: [[String]]) -> String {
        let columns = rows.map(\.count).max() ?? 0
        func row(_ cells: [String]) -> String {
            let padded = cells + Array(repeating: "", count: max(0, columns - cells.count))
            return "| " + padded.map { HTMLToMarkdown.escapeText($0).replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |"
        }
        var lines = [row(rows[0]), "|" + Array(repeating: " --- |", count: columns).joined()]
        lines += rows.dropFirst().map(row)
        return lines.joined(separator: "\n")
    }

    /// 블록 → HTML5 문서
    static func html(from blocks: [Block], title: String) -> String {
        var body = ""
        var openList: Bool?
        func closeList() {
            guard let ordered = openList else { return }
            body += ordered ? "</ol>\n" : "</ul>\n"
            openList = nil
        }
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                closeList()
                let tag = "h\(min(6, max(1, level)))"
                body += "<\(tag)>\(MarkdownHTML.escape(text))</\(tag)>\n"
            case .paragraph(let text):
                closeList()
                body += "<p>\(MarkdownHTML.escape(text))</p>\n"
            case .listItem(let ordered, let number, let text):
                if openList != ordered {
                    closeList()
                    body += ordered ? (number == 1 ? "<ol>\n" : "<ol start=\"\(number)\">\n") : "<ul>\n"
                    openList = ordered
                }
                body += "<li>\(MarkdownHTML.escape(text))</li>\n"
            case .table(let rows):
                closeList()
                body += "<table>\n"
                for (index, row) in rows.enumerated() {
                    let tag = index == 0 ? "th" : "td"
                    body += "<tr>" + row.map { "<\(tag)>\(MarkdownHTML.escape($0))</\(tag)>" }.joined() + "</tr>\n"
                }
                body += "</table>\n"
            }
        }
        closeList()
        return """
        <!DOCTYPE html>
        <html lang="ko"><head><meta charset="utf-8"><title>\(MarkdownHTML.escape(title))</title>
        <style>\(stylesheet)</style>
        </head><body>
        \(body)</body></html>

        """
    }

    private static let stylesheet = """
    body{font-family:-apple-system,"Apple SD Gothic Neo",sans-serif;max-width:46em;margin:2em auto;padding:0 1em;line-height:1.6;color:#222}\
    table{border-collapse:collapse}th,td{border:1px solid #ccc;padding:.3em .6em;text-align:left}
    """
}
