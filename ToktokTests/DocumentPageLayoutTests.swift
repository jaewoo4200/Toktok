import AppKit
import PDFKit
import Testing
import ToktokCore
@testable import Toktok

/// 문서 → PDF 의 쪽 나누기: 표와 그림이 쪽 끝에 걸릴 때
@Suite("문서 쪽 배치")
@MainActor
struct DocumentPageLayoutTests {
    private func withDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ToktokPageLayout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    private func render(_ text: NSAttributedString) throws -> PDFDocument {
        try withDirectory { directory in
            let output = directory.appending(path: "결과.pdf")
            try DocumentPDFRenderer.render(text, to: output, title: "쪽")
            return try #require(PDFDocument(data: Data(contentsOf: output)))
        }
    }

    private func render(_ source: String, as type: String) throws -> PDFDocument {
        try withDirectory { directory in
            let url = directory.appending(path: "문서.\(type)")
            try Data(source.utf8).write(to: url)
            return try render(DocumentPDFRenderer.load(url, pictures: nil).text)
        }
    }

    private func html(_ body: String) -> String { "<html><head><meta charset=\"utf-8\"></head><body>\(body)</body></html>" }

    private func words(on page: PDFPage?) -> [String] {
        (page?.string ?? "").split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// 그린 쪽의 밝기 (0 검정 ~ 255 흰색). 1픽셀 = 1포인트, 왼쪽 위가 원점.
    private struct Pixels {
        let width: Int
        let height: Int
        let values: [UInt8]

        subscript(x: Int, y: Int) -> UInt8 { values[y * width + x] }

        /// 그 자리의 열에서 이어진 어두운 구간들 (위부터)
        func darkRuns(atX x: Int) -> [Range<Int>] {
            var runs: [Range<Int>] = []
            for y in 0..<height where self[x, y] < 245 {
                if let last = runs.last, last.upperBound == y { runs[runs.count - 1] = last.lowerBound..<(y + 1) } else { runs.append(y..<(y + 1)) }
            }
            return runs
        }

        /// 이 길이를 넘는 세로줄이 있는 열들과 그 길이 (왼쪽부터)
        func verticalLines(longerThan length: Int) -> [(x: Int, length: Int)] {
            (0..<width).compactMap { x in
                (darkRuns(atX: x).map(\.count).max()).flatMap { $0 > length ? (x, $0) : nil }
            }
        }
    }

    private func pixels(on page: PDFPage?) throws -> Pixels {
        let page = try #require(page)
        let size = page.bounds(for: .mediaBox).size
        let width = Int(size.width), height = Int(size.height)
        var values = [UInt8](repeating: 255, count: width * height)
        try values.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            page.draw(with: .mediaBox, to: context)
        }
        return Pixels(width: width, height: height, values: values)
    }

    private func tableCell(_ text: String, table: NSTextTable, row: Int = 0, column: Int, width: CGFloat = 100, indent: CGFloat = 0) -> NSAttributedString {
        let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        block.setContentWidth(width, type: .absoluteValueType)
        let style = NSMutableParagraphStyle()
        style.textBlocks = [block]
        (style.firstLineHeadIndent, style.headIndent) = (indent, indent)
        return NSAttributedString(string: text, attributes: [.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 11)])
    }

    // MARK: - 그림

    /// TextKit 에 쪽마다 상자를 주면 소수 높이의 큰 그림 앞에서 끝나지 않던 것
    @Test func largePicturesWithFractionalSizesFinish() throws {
        let image = NSImage(size: CGSize(width: 40, height: 40), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        func picture(_ width: CGFloat, _ height: CGFloat) -> NSAttributedString {
            let attachment = LineFittingAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let text = NSMutableAttributedString(attachment: attachment)
            text.append(NSAttributedString(string: "\n"))
            return text
        }
        let contentSize = DocumentPDFRenderer.PageStyle.a4.contentSize
        for step in 0..<60 {
            let text = NSMutableAttributedString(string: String(repeating: "글\n", count: step % 9))
            text.append(picture(961, 356 + CGFloat(step) * 0.37))
            text.append(picture(400, 545 + CGFloat(step) * 1.13))
            text.append(NSAttributedString(string: "끝"))
            let storage = NSTextStorage(attributedString: text)
            let layout = DocumentPageLayout(storage, contentSize: contentSize)
            #expect(layout.pages.count == 2, "\(step)")
            #expect(layout.pages.flatMap(\.lines).reduce(0) { $0 + $1.length } == storage.length, "\(step)")
        }
    }

    /// 줄 높이가 배수이거나 고정인 문단의 그림 (RTFD 의 첨부처럼 처음부터 글에 든 것): 쪽 밖으로 잘리거나 윗글을 덮지 않는다
    @Test func attachedPicturesIgnoreLineHeights() throws {
        func document(height: CGFloat, _ change: (NSMutableParagraphStyle) -> Void) throws -> PDFDocument {
            let style = NSMutableParagraphStyle()
            change(style)
            let attachment = NSTextAttachment()
            attachment.image = NSImage(size: CGSize(width: 300, height: height), flipped: false) { rect in
                NSColor.black.setFill()
                rect.fill()
                return true
            }
            let text = NSMutableAttributedString(string: "HEAD\nsecond\nthird\n")
            text.append(NSAttributedString(attachment: attachment))
            text.append(NSAttributedString(string: "\nTAIL"))
            text.addAttributes([.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 11)], range: NSRange(location: 0, length: text.length))
            return try render(text)
        }
        for (height, change) in [
            (480, { $0.lineHeightMultiple = 2 }), (300, { ($0.minimumLineHeight, $0.maximumLineHeight) = (20, 20) }),
        ] as [(CGFloat, (NSMutableParagraphStyle) -> Void)] {
            let page = try document(height: height, change).page(at: 0)
            let picture = try #require(pixels(on: page).darkRuns(atX: 56 + 200).max { $0.count < $1.count })
            #expect(abs(picture.count - Int(height)) <= 1, "그림이 잘리지 않는다: \(picture)")
            #expect(words(on: page).contains("TAIL"))
            let third = try #require(page?.selection(for: ((page?.string ?? "") as NSString).range(of: "third"))).bounds(for: try #require(page))
            #expect(842 - third.minY <= CGFloat(picture.lowerBound) + 4, "윗글을 덮지 않는다")
        }
    }

    // MARK: - 표

    /// 쪽 끝에 걸린 짧은 행은 표 그대로 다음 쪽으로 간다 (칸 사이가 벌어진 HTML 표)
    @Test func shortRowsStayInTheirTable() throws {
        let paragraphs = (0..<20).map { "<p>본문 \($0)</p>" }.joined()
        let rows = (0..<30).map { "<tr><td>R\($0)a</td><td>R\($0)b</td><td>R\($0)c</td></tr>" }.joined()
        let pdf = try render(html("\(paragraphs)<table border=\"1\">\(rows)</table><p>끝</p>"), as: "html")
        #expect(pdf.pageCount == 2)
        let pages = [words(on: pdf.page(at: 0)), words(on: pdf.page(at: 1))]
        for row in 0..<30 {
            #expect(pages.count { page in ["a", "b", "c"].allSatisfy { page.contains("R\(row)\($0)") } } == 1, "\(row)행")
        }
        let below = pages[1].count { $0.hasPrefix("R") } / 3
        #expect(below > 15)
        #expect(try !pixels(on: pdf.page(at: 1)).verticalLines(longerThan: below * 18 - 1).isEmpty, "표의 바깥 테두리가 모든 행을 감싼다")
    }

    /// 한 쪽보다 긴 행은 표 안에서 이어진다
    @Test func tallRowsContinueWithTheirBorders() throws {
        let lines = (0..<120).map { "Q\($0)" }.joined(separator: "<br>")
        let row = "<tr><td valign=\"top\" style=\"border-left:3px solid black\">왼쪽</td><td>\(lines)</td></tr>"
        let pdf = try render(html("<p>앞</p><table>\(row)<tr><td>N1</td><td>N2</td></tr></table><p>뒤</p>"), as: "html")
        #expect(pdf.pageCount == 3)
        let all = (0..<pdf.pageCount).flatMap { words(on: pdf.page(at: $0)) }
        #expect(all.filter { $0.hasPrefix("Q") } == (0..<120).map { "Q\($0)" })
        #expect(all.contains("N1") && all.contains("뒤"))
        #expect(try !pixels(on: pdf.page(at: 0)).verticalLines(longerThan: 650).isEmpty)
        #expect(try !pixels(on: pdf.page(at: 1)).verticalLines(longerThan: 700).isEmpty, "글이 끝난 왼쪽 칸의 테두리도 이어진다")
    }

    /// 나란한 두 칸에 표가 하나씩 든 문서: 행의 경계가 어긋나도 쪽을 채우고, 행은 나뉘지 않는다
    @Test func sideBySideTablesFillTheirPages() throws {
        func table(_ name: String, rows: Int, height: Int) -> String {
            let lines = (0..<height).map { line in "\(name)%\("abc".map(String.init)[line])" }.joined(separator: "<br>")
            return "<table border=\"1\">" + (0..<rows).map { "<tr><td>\(lines.replacingOccurrences(of: "%", with: "\($0)"))</td></tr>" }.joined() + "</table>"
        }
        let pdf = try render(html("<table><tr><td>\(table("L", rows: 90, height: 1))</td><td>\(table("R", rows: 40, height: 3))</td></tr></table>"), as: "html")
        #expect(pdf.pageCount <= 4, "\(pdf.pageCount)쪽")
        let pages = (0..<pdf.pageCount).map { Set(words(on: pdf.page(at: $0))) }
        #expect((0..<90).allSatisfy { row in pages.count { $0.contains("L\(row)a") } == 1 })
        for row in 0..<40 { #expect(pages.count { $0.isSuperset(of: ["R\(row)a", "R\(row)b", "R\(row)c"]) } == 1, "\(row)행") }
    }

    /// 배치하면서 글리프 수가 달라지는 문자의 칸이 있어도 행이 갈리지 않고 테두리가 남는다
    @Test(arguments: ["বাংলা ভাষা কো কৌ", "தமிழ் மொழி கொ கோ", "ภาษาไทย น้ำ กำ"])
    func rowsOfComplexScriptsStayWhole(_ script: String) throws {
        let rows = (0..<60).map { "<tr><td>\(script)</td><td>R\($0)a<br>R\($0)b<br>R\($0)c</td></tr>" }.joined()
        let pdf = try render(html("<table border=\"1\" style=\"border-collapse:collapse;font-family:-apple-system\">\(rows)</table>"), as: "html")
        let pages = (0..<pdf.pageCount).map { Set(words(on: pdf.page(at: $0))) }
        for row in 0..<60 { #expect(pages.count { $0.isSuperset(of: ["R\(row)a", "R\(row)b", "R\(row)c"]) } == 1, "\(row)행") }
        for index in 0..<pdf.pageCount - 1 {
            let whole = try pixels(on: pdf.page(at: index)), rowCount = pages[index].count { $0.hasPrefix("R") && $0.hasSuffix("a") }
            // 왼쪽 칸의 오른쪽 끝 가까이: 글이 없고 가로 테두리만 지난다
            let inner = try #require(whole.verticalLines(longerThan: 600).map(\.x).first { $0 > 60 })
            #expect(whole.darkRuns(atX: inner - 2).count >= rowCount, "\(index + 1)쪽의 가로 테두리")
        }
    }

    /// 쪽의 맨 위에서 시작하는 표도 바깥 테두리가 온전하다
    @Test func tablesAtTheTopOfAPageKeepTheirOuterBorder() throws {
        let rows = "<tr><td width=\"200\">A</td></tr><tr><td>B</td></tr>"
        // 6pt 테두리가 픽셀 경계에 걸치면 일곱 줄이 된다
        func isWhole(_ run: Range<Int>?) -> Bool { (6...7).contains(run?.count ?? 0) }
        let outer = "<table style=\"border:6px solid black\">\(rows)</table>"
        let collapsed = "<table style=\"border-collapse:collapse\">\(rows.replacingOccurrences(of: "<td", with: "<td style=\"border:6px solid black\""))</table>"
        for table in [outer, collapsed] {
            let first = try pixels(on: render(html(table), as: "html").page(at: 0)).darkRuns(atX: 56 + 150)
            #expect(isWhole(first.first) && isWhole(first.last), "\(first)")
            #expect(try #require(first.first).lowerBound >= 55)
        }
        // 표가 통째로 다음 쪽으로 갈 때
        let lines = (0..<51).map { "P\($0)" }.joined(separator: "<br>")
        let moved = try render(html("<div style=\"font-size:12px\">\(lines)</div>\(outer)"), as: "html")
        let last = try pixels(on: moved.page(at: moved.pageCount - 1)).darkRuns(atX: 56 + 150)
        #expect(isWhole(last.first) && isWhole(last.last), "\(last)")
    }

    /// 여러 도막으로 나누어 칠해도 반투명 배경이 진해지지 않는다
    @Test func translucentBackgroundsArePaintedOnce() throws {
        let lines = (0..<70).map { "Q\($0)" }.joined(separator: "<br>")
        let table = "<table style=\"background-color:rgba(0,0,0,0.3)\"><tr><td width=\"200\">\(lines)</td><td width=\"200\">\(lines)</td></tr></table>"
        let page = try pixels(on: render(html(table), as: "html").page(at: 0))
        let counts = Dictionary(grouping: page.values.filter { $0 < 245 }, by: { $0 / 8 }).mapValues(\.count)
        #expect(counts.values.count { $0 > 20_000 } == 1, "\(counts)")
    }

    /// 칸 안의 강제 쪽 나눔은 행을 흩어 놓지 않는다
    @Test func pageBreaksInsideCellsAreIgnored() throws {
        let table = NSTextTable()
        table.numberOfColumns = 2
        let text = NSMutableAttributedString(string: "앞\n")
        for (row, words) in [["A1\u{0C}A2\n", "B\n"], ["C\n", "D\n"]].enumerated() {
            for (column, word) in words.enumerated() { text.append(tableCell(word, table: table, row: row, column: column)) }
        }
        #expect(try render(text).pageCount == 1)
    }

    /// 여러 행에 걸친 칸 옆의 긴 행: 글이 겹치지도 빠지지도 않는다
    @Test func spanningCellsBesideTallRows() throws {
        let lines = (0..<70).map { "Q\($0)" }.joined(separator: "<br>")
        let table = "<table border=\"1\"><tr><td rowspan=\"3\">S0<br>S1<br>S2</td><td>B0</td></tr><tr><td>\(lines)</td></tr><tr><td>B2</td></tr></table>"
        let pdf = try render(html(table), as: "html")
        var seen: [String] = []
        for index in 0..<pdf.pageCount {
            let page = try #require(pdf.page(at: index)), string = (page.string ?? "") as NSString
            let found = words(on: page).filter { "QSB".contains($0.first ?? " ") }
            let frames = found.map { page.selection(for: string.range(of: "\\b\($0)\\b", options: .regularExpression))?.bounds(for: page).insetBy(dx: 1, dy: 3) ?? .null }
            for (first, frame) in frames.enumerated() {
                #expect(frames[(first + 1)...].allSatisfy { !$0.intersects(frame) }, "\(found[first])")
            }
            seen += found
        }
        #expect(seen.sorted() == ((0..<70).map { "Q\($0)" } + ["S0", "S1", "S2", "B0", "B2"]).sorted())
    }

    /// 들여쓰기가 칸보다 넓어도 글이 나온다
    @Test func indentsWiderThanTheCellDoNotHideText() throws {
        let table = NSTextTable()
        table.numberOfColumns = 2
        let text = NSMutableAttributedString(attributedString: tableCell("HIDDEN\n", table: table, column: 0, width: 60, indent: 300))
        text.append(tableCell("SHOWN\n", table: table, column: 1, width: 60))
        #expect(Set(words(on: try render(text).page(at: 0))).isSuperset(of: ["HIDDEN", "SHOWN"]))
        let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.headIndent == 300, "받은 문서는 바꾸지 않는다")
    }

    /// 행이 많아도 배치는 한 번이다 (이 표는 쪽마다 다시 앉히면 1,000 행에 28초)
    @Test func longTablesLayOutOnce() throws {
        let rows = (0..<1_500).map { row in "<tr>" + (0..<4).map { "<td style=\"padding:6px 13px\">R\(row)c\($0)x</td>" }.joined() + "</tr>" }.joined()
        try withDirectory { directory in
            let url = directory.appending(path: "긴 표.html")
            try Data(html("<div style=\"font-family:Helvetica;font-size:12px\"><p>제목</p><table border=\"1\">\(rows)</table></div>").utf8).write(to: url)
            let text = try DocumentPDFRenderer.load(url, pictures: nil).text
            var pages = 0
            let elapsed = ContinuousClock().measure {
                pages = DocumentPageLayout(NSTextStorage(attributedString: text), contentSize: DocumentPDFRenderer.PageStyle.a4.contentSize).pages.count
            }
            #expect(pages > 40 && elapsed < .seconds(10), "\(pages)쪽, \(elapsed)")
        }
    }

    // MARK: - 쪽 나눔과 간격

    @Test func forcedPageBreaksAreKept() throws {
        let pdf = try render(#"{\rtf1\ansi one\par\page two\par three\page four\par}"#, as: "rtf")
        #expect((0..<pdf.pageCount).map { words(on: pdf.page(at: $0)).filter { $0.first?.isLetter == true } } == [["one"], ["two", "three"], ["four"]])
    }

    /// 문단 앞 간격은 쪽의 맨 위에서 버린다
    @Test func spaceBeforeParagraphsIsDroppedAtTheTop() throws {
        let style = NSMutableParagraphStyle()
        (style.paragraphSpacingBefore, style.paragraphSpacing) = (20, 15)
        let text = NSAttributedString(
            string: (0..<40).map { "P\($0)" }.joined(separator: "\n"), attributes: [.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 11)]
        )
        let pdf = try render(text)
        let tops = try (0..<2).map { index in
            let page = try #require(pdf.page(at: index)), first = try #require(words(on: page).first)
            let range = ((page.string ?? "") as NSString).range(of: first)
            return try #require(page.selection(for: range)).bounds(for: page).maxY
        }
        #expect(abs(tops[0] - tops[1]) < 0.5, "\(tops)")
    }
}
