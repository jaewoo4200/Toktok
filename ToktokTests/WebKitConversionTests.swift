import AppKit
import Foundation
import PDFKit
import Testing
import ToktokCore
import WebKit
@testable import Toktok

/// 웹 문서와 빠른 보기 결과를 WebKit 으로 그린 PDF. 빨강은 들어가야 하는 그림, 초록은 들어가면 안 되는 것.
@Suite("WebKit 으로 PDF 만들기")
struct WebKitConversionTests: PictureDocumentTesting {
    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    private func convert(_ url: URL, from format: FileFormat = .html) async throws -> (document: PDFDocument, output: URL, notes: [String]) {
        let output = url.deletingLastPathComponent().appending(path: "결과-\(UUID().uuidString).pdf")
        let notes = ConversionNotes()
        let request = ConversionRequest(
            input: url, inputFormat: format, target: .pdf, output: output, multipleOutputDirectory: nil,
            baseName: "문서", quality: 0.9, progress: { _ in }
        )
        #expect(try await ConversionNotes.$current.withValue(notes) { try await WebKitBackend().convert(request) } == [output])
        return (try #require(PDFDocument(url: output)), output, notes.all)
    }

    private func page(_ body: String, head: String = "<meta charset=\"utf-8\">", name: String = "문서 #1?.html", in directory: URL) throws -> URL {
        let url = directory.appending(path: name)
        try Data("<!doctype html><html><head>\(head)</head><body>\(body)</body></html>".utf8).write(to: url)
        return url
    }

    /// 줄바꿈과 빈칸을 뺀 글. 세로로 쓴 글은 글자마다 줄이 바뀐다.
    private func squeezed(_ document: PDFDocument) -> String {
        (document.string ?? "").filter { !$0.isWhitespace }
    }

    // MARK: - 웹 문서

    @Test func pageKeepsStyleSheetPicturesAndText() async throws {
        try await withFolder { directory in
            try image([[.red]]).write(to: directory.appending(path: "그림.png"))
            try Data(".side { float: right; background: #1414dc; width: 200px; height: 80px }".utf8).write(to: directory.appending(path: "모양.css"))
            let url = try page(
                "<div class=\"side\"></div><p>가나다 문장</p><img src=\"그림.png?v=2\" width=\"80\" height=\"80\">",
                head: "<meta charset=\"utf-8\"><link rel=\"stylesheet\" href=\"모양.css\">", in: directory
            )
            let result = try await convert(url)
            let found = try paints(in: result.output)
            #expect(found[.red] != nil && found[.blue] != nil, "\(found)")
            #expect(result.document.string?.contains("가나다 문장") == true)
            #expect(result.document.page(at: 0)?.bounds(for: .mediaBox).size.width.rounded() == 595)
            #expect(result.notes.isEmpty)
        }
    }

    /// 인코딩을 적지 않은 페이지. WebKit 에 그대로 주면 글자가 깨진다.
    @Test("인코딩을 적지 않은 페이지", arguments: [true, false])
    func pagesWithoutACharsetAreReadable(isUTF8: Bool) async throws {
        try await withFolder { directory in
            let korean = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))
            let url = directory.appending(path: "문서.html")
            try #require("<html><body><p>한글이 든 페이지입니다</p></body></html>".data(using: isUTF8 ? .utf8 : korean)).write(to: url)
            #expect(try await convert(url).document.string?.contains("한글이 든 페이지입니다") == true)
        }
    }

    @Test func longPagesAreSplit() async throws {
        try await withFolder { directory in
            let document = try await convert(try page((1...120).map { "<p>문단 \($0)</p>" }.joined(), in: directory)).document
            #expect(document.pageCount > 2)
            let text = try #require(document.string)
            #expect(text.contains("문단 1\n") && text.contains("문단 120"))
        }
    }

    /// WebKit 은 넘치는 내용을 말없이 잘라 낸다
    @Test("넓은 표의 끝 칸", arguments: [16, 80])
    func wideTablesAreNotCut(columns: Int) async throws {
        try await withFolder { directory in
            let cells = (1...columns).map { "<td style=\"white-space: nowrap\">항목 이름 \($0)번</td>" }.joined()
            let document = try await convert(try page("<table border=\"1\"><tr>\(cells)</tr></table>", in: directory)).document
            let last = try #require(document.findString("\(columns)번", withOptions: []).first)
            let page = try #require(last.pages.first)
            #expect(last.bounds(for: page).maxX < page.bounds(for: .mediaBox).maxX - 30)
            #expect(document.pageCount == 1)
        }
    }

    /// 인쇄로 그리면 WebKit 이 톡톡째 죽던 페이지들
    @Test("오른쪽에서 왼쪽으로, 세로로 쓰는 페이지", arguments: ["html { direction: rtl }", "body { direction: rtl }", "html { writing-mode: vertical-rl }", "body { writing-mode: vertical-lr }"])
    func otherWritingDirectionsAreDrawn(style: String) async throws {
        try await withFolder { directory in
            let cells = (1...30).map { "<td style=\"white-space: nowrap\">항목 이름 \($0)번</td>" }.joined()
            let body = "<a style=\"position: absolute; left: -9999px\">건너뛰기</a><p>첫 문장입니다</p><table border=\"1\"><tr>\(cells)</tr></table>"
            let document = try await convert(try page(body, head: "<meta charset=\"utf-8\"><style>\(style)</style>", in: directory)).document
            let text = squeezed(document)
            #expect(text.contains("첫문장입니다") && text.contains("이름1번") && text.contains("이름30번"))
            for index in 0..<document.pageCount {
                let page = try #require(document.page(at: index))
                let letters = try #require(page.selection(for: page.bounds(for: .mediaBox))).bounds(for: page)
                #expect(page.bounds(for: .mediaBox).insetBy(dx: 30, dy: 30).contains(letters), "\(index + 1)쪽")
            }
        }
    }

    /// 화면에서 넘겨 보는 내용. WebKit 은 보이는 만큼만 그린다.
    @Test("화면에서 가려지는 내용", arguments: [
        ("html, body { height: 100%; margin: 0; overflow: hidden } main { height: 100vh; overflow-y: auto }", "<main>본문</main>"),
        ("main { position: fixed; inset: 0; overflow: auto }", "<main>본문</main>"),
        ("html, body { height: 100%; margin: 0 } body { display: flex; flex-direction: column; overflow: hidden } main { flex: 1; min-height: 0; overflow: auto }", "<header>머리</header><main>본문</main>"),
        ("main { max-height: 200px; overflow: auto }", "<main>본문</main><p>다음 글</p>"),
        ("html, body { height: 100%; overflow: hidden }", "본문"),
    ])
    func scrolledContentIsUnfolded(style: String, body: String) async throws {
        try await withFolder { directory in
            let paragraphs = (1...120).map { "<p>문단 \($0)번</p>" }.joined()
            let url = try page(body.replacing("본문", with: paragraphs), head: "<meta charset=\"utf-8\"><style>\(style)</style>", in: directory)
            let document = try await convert(url).document
            #expect(document.pageCount > 2)
            for number in [1, 60, 120] { #expect(document.string?.contains("문단 \(number)번") == true, "\(number)") }
        }
    }

    /// 종이보다 넓어도, 나중에 나타나도, 상자 밖으로 넘쳐도 끝까지 보인다
    @Test("잘리거나 사라지기 쉬운 것", arguments: [
        (".card { overflow: hidden; border-radius: 8px }", "<div class=\"card\"><table><tr>칸들</tr></table></div>"),
        ("html, body { overflow-x: hidden }", "<table><tr>칸들</tr></table>"),
        (".card { overflow: hidden; width: 300px }", "<div class=\"card\"><table><tr>칸들</tr></table></div>"),
        ("div { white-space: nowrap }", "<div>\(String(repeating: "낱말 ", count: 120))끝칸</div>"),
        ("table { margin-left: -120px; width: 1000px }", "<table><tr><td>끝칸</td><td>둘째</td></tr></table>"),
        ("p { opacity: 0; animation: show .5s 1s forwards } @keyframes show { to { opacity: 1 } }", "<p>끝칸</p>"),
        ("svg text { font-size: 20px }", "<svg width=\"1400\" height=\"100\"><text x=\"1300\" y=\"50\">끝칸</text></svg>"),
        ("section { content-visibility: auto; contain-intrinsic-size: auto 50px }", String(repeating: "<section><p style=\"height: 300px\">글</p></section>", count: 9) + "<section>끝칸</section>"),
    ])
    func nothingIsCutOff(style: String, body: String) async throws {
        try await withFolder { directory in
            let cells = (1...14).map { "<td style=\"white-space: nowrap\">긴 항목 이름 \($0)번</td>" }.joined() + "<td style=\"white-space: nowrap\">끝칸</td>"
            let document = try await convert(try page(body.replacing("칸들", with: cells), head: "<meta charset=\"utf-8\"><style>\(style)</style>", in: directory)).document
            let last = try #require(document.findString("끝칸", withOptions: []).first), page = try #require(last.pages.first)
            #expect(page.bounds(for: .mediaBox).insetBy(dx: 30, dy: 30).contains(last.bounds(for: page)), "\(last.bounds(for: page))")
            #expect(try ink(of: last, in: document) > 0)
        }
    }

    /// 글자가 있는 자리에 실제로 칠해진 점의 수. PDF 의 글자 층에는 보이지 않는 글도 있다.
    private func ink(of selection: PDFSelection, in document: PDFDocument) throws -> Int {
        let page = try #require(selection.pages.first), area = selection.bounds(for: page)
        let width = Int(area.width.rounded(.up)), height = Int(area.height.rounded(.up))
        var pixels = [UInt8](repeating: 255, count: width * height)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
            ))
            context.translateBy(x: -area.minX, y: -area.minY)
            page.draw(with: .mediaBox, to: context)
        }
        return pixels.count { $0 < 128 }
    }

    /// 화면에 붙어 다니는 상자: 숨은 메뉴는 빼고, 아래쪽 띠는 본문을 가리지 않게 끝으로
    @Test func floatingBoxesDoNotCoverTheText() async throws {
        try await withFolder { directory in
            let style = """
            <meta charset="utf-8"><style>.menu { position: fixed; left: -300px; top: 0; width: 280px; height: 100vh; overflow: auto }
            .side { position: absolute; left: -900px; width: 280px; height: 100px; overflow: auto } .bar { position: fixed; bottom: 0; left: 0; right: 0 }
            .shut { visibility: hidden; height: 50px; overflow: auto } .tail { position: sticky; bottom: 0 }</style>
            """
            let hidden = ["menu", "side", "shut"].map { "<div class=\"\($0)\">\((1...60).map { "<p>숨은 메뉴 \($0)</p>" }.joined())</div>" }.joined()
            let body = "<div class=\"bar\">아래쪽 띠</div>\(hidden)" + (1...80).map { "<p>문단 \($0)번</p>" }.joined() + "<p class=\"tail\">끝 문단</p>"
            let document = try await convert(try page(body, head: style, in: directory)).document
            let text = try #require(document.string)
            #expect(!text.contains("숨은 메뉴") && document.pageCount <= 4, "\(document.pageCount)쪽")
            #expect(text.contains(/문단 80번\s+끝 문단\s+아래쪽 띠\s*$/), "\(text.suffix(60))")
        }
    }

    /// 아래쪽 띠(초록)는 본문을 덮거나 밀지 않고, 부모가 감춘 것은 드러나지 않는다
    @Test("아래쪽 띠의 모양", arguments: [
        ("", "<div class=\"bar\"><i style=\"position: absolute; inset: 0; background: rgb(20, 170, 20)\"></i>띠</div>"),
        (".bar::before { content: ''; position: absolute; inset: 0; background: rgb(20, 170, 20) }", "<div class=\"bar\">띠</div>"),
        ("body { display: flex }", "<div class=\"bar\" style=\"background: rgb(20, 170, 20)\">띠</div>"),
        ("main { float: left }", "<div class=\"bar\" style=\"background: rgb(20, 170, 20)\">띠</div>"),
        ("html, body { height: 100% }", "<div class=\"bar\" style=\"background: rgb(20, 170, 20)\">띠</div>"),
        (".app .menu { display: none }", "<div class=\"app\"><div class=\"bar\" style=\"background: rgb(20, 170, 20)\">띠<b class=\"menu\">숨은 글</b></div></div>"),
        (".shut { opacity: 0 }", "<div class=\"shut\"><div class=\"bar\">숨은 글</div></div>"),
        // 옆으로 넘치는 것만 감춘 부모, 크기가 없거나 화면을 덮는 붙은 상자 안
        ("html, body { overflow-x: hidden } body { position: relative }", "<div class=\"bar\" style=\"background: rgb(20, 170, 20)\">띠</div>"),
        ("body { position: relative; overflow: auto } .app { position: relative; overflow-x: hidden; height: 0 }", "<div class=\"app\"><div class=\"bar\" style=\"background: rgb(20, 170, 20)\">띠</div></div>"),
        (".app { position: fixed; bottom: 0; left: 0; right: 0; height: 0; z-index: 9 }", "<div class=\"app\"><div class=\"bar\" style=\"background: rgb(20, 170, 20)\">띠</div></div>"),
        (".app { position: fixed; inset: 0; pointer-events: none }", "<div class=\"app\"><div class=\"bar\" style=\"background: rgb(20, 170, 20)\">띠</div></div>"),
        // 아래쪽을 잘라 둔 상자 안
        (".app { position: relative; overflow: hidden; height: 40px }", "<div class=\"app\"><p style=\"margin-top: 90px\">숨은 글</p><div class=\"bar\" style=\"background: rgb(20, 170, 20)\">띠</div></div>"),
    ])
    func bottomBarsGoBelowTheText(style: String, bar: String) async throws {
        try await withFolder { directory in
            let head = "<meta charset=\"utf-8\"><style>.bar { position: fixed; bottom: 0; left: 0; right: 0; padding: 20px } \(style)</style>"
            let result = try await convert(try page("<main>\((1...80).map { "<p>문단 \($0)번</p>" }.joined())</main>\(bar)", head: head, in: directory))
            let last = result.document.pageCount - 1, text = try #require(result.document.string)
            #expect((3...4).contains(last + 1) && !text.contains("숨은 글"), "\(last + 1)쪽")
            for index in 0..<last { #expect(try paints(in: result.output, page: index)[.green] == nil, "\(index + 1)쪽") }
            guard bar.contains("띠") else { return }
            let green = try #require(try paints(in: result.output, page: last)[.green])
            let end = try #require(result.document.findString("문단 80번", withOptions: []).first), page = try #require(end.pages.first)
            // 그림의 세로축은 위에서 아래로. 글자의 자리는 줄보다 몇 점 아래까지 잡힌다.
            let below = page.bounds(for: .mediaBox).height - end.bounds(for: page).minY - 4
            #expect(result.document.index(for: page) < last || green.minY >= below, "\(green) \(below)")
            #expect(text.contains(/띠\s*$/), "\(text.suffix(20))")
        }
    }

    /// 한 쪽이 안 되는 글의 띠는 그 쪽에 남는다
    @Test func shortPagesKeepTheirBar() async throws {
        try await withFolder { directory in
            let bar = "<div style=\"position: fixed; bottom: 0; left: 0; right: 0; padding: 20px; background: rgb(20, 170, 20)\">띠</div>"
            let result = try await convert(try page("<p>짧은 글</p><footer style=\"position: absolute; bottom: 0\">꼬리말</footer>\(bar)", in: directory))
            let sheet = try #require(result.document.page(at: 0)), green = try #require(try paints(in: result.output)[.green])
            let footer = try #require(result.document.findString("꼬리말", withOptions: []).first).bounds(for: sheet)
            #expect(result.document.pageCount == 1 && green.maxY <= sheet.bounds(for: .mediaBox).height - footer.minY)
        }
    }

    /// 접거나 잘라 두어 보이지 않는 글은 짧은 글의 띠를 다음 쪽으로 밀어내지 않는다
    @Test("짧은 글의 보이지 않는 글", arguments: [
        "max-height: 0; overflow: hidden", "height: 60px; overflow: hidden", "display: -webkit-box; -webkit-line-clamp: 3; -webkit-box-orient: vertical; overflow: hidden",
        "position: absolute; width: 1px; height: 1px; overflow: hidden",
    ])
    func hiddenTextLeavesTheBarInPlace(style: String) async throws {
        try await withFolder { directory in
            let bar = "<div style=\"position: fixed; bottom: 0; left: 0; right: 0; padding: 20px; background: rgb(20, 170, 20)\">띠</div>"
            let result = try await convert(try page("<p>짧은 글</p><div style=\"\(style)\">\(String(repeating: "약관의 긴 글 ", count: 900))</div>\(bar)", in: directory))
            #expect(try result.document.pageCount == 1 && paints(in: result.output)[.green] != nil, "\(result.document.pageCount)쪽")
        }
    }

    /// 글이 없는 그림(색을 칠한 막대, 테두리를 두른 카드)도 띠가 덮지 않는다
    @Test("짧은 글의 색 상자", arguments: ["background: rgb(20, 20, 220)", "border: 20px solid rgb(20, 20, 220); box-sizing: border-box"])
    func barsDoNotCoverColoredBoxes(style: String) async throws {
        try await withFolder { directory in
            let bar = "<div style=\"position: fixed; bottom: 0; left: 0; right: 0; height: 60px; background: rgb(20, 170, 20)\">띠</div>"
            let box = "<div style=\"position: absolute; bottom: 20px; left: 20px; width: 200px; height: 200px; \(style)\"></div>"
            let result = try await convert(try page("<p>짧은 글</p>\(box)\(bar)", in: directory))
            let blue = try #require(try paints(in: result.output)[.blue]), green = try #require(try paints(in: result.output)[.green])
            #expect(result.document.pageCount == 1 && abs(blue.height - blue.width) < 2 && green.maxY <= blue.minY + 1, "\(blue) \(green)")
        }
    }

    /// 화면 아래에 떠 있던 스크롤 상자를 펼쳐도 본문이 먼저다
    @Test("떠 있는 스크롤 상자", arguments: ["", "body { display: flex }"])
    func openedPanelsFollowTheText(style: String) async throws {
        try await withFolder { directory in
            let head = "<meta charset=\"utf-8\"><style>.chat { position: fixed; right: 20px; bottom: 20px; width: 300px; height: 300px; overflow: auto } \(style)</style>"
            let chat = "<div class=\"chat\">\((1...40).map { "<p>대화 \($0)번</p>" }.joined())</div>"
            let document = try await convert(try page("\(chat)<main>\((1...80).map { "<p>문단 \($0)번</p>" }.joined())</main>", head: head, in: directory)).document
            let text = try #require(document.string), end = try #require(text.range(of: "문단 80번")), start = try #require(text.range(of: "대화 1번"))
            #expect(end.upperBound <= start.lowerBound && text.contains("대화 40번"))
        }
    }

    /// 닫아 둔 메뉴와 서랍은 나타나지도, 종이를 넓히지도 않는다
    @Test("닫힌 메뉴", arguments: [
        ".menu { position: absolute; top: 0; left: 0; width: 0; height: 100%; overflow-x: hidden }", ".menu { position: absolute; top: 0; left: 0; width: 100%; height: 0; overflow-y: auto }",
        ".app { transform: translateZ(0) } .menu { position: fixed; top: 0; right: -320px; width: 320px; height: 100% }",
        ".app { position: relative; z-index: 1 } .layer { position: fixed; z-index: 9 } .menu { position: fixed; top: 0; right: -320px; width: 320px; height: 100% }",
    ])
    func closedMenusStayHidden(style: String) async throws {
        try await withFolder { directory in
            let menu = "<div class=\"layer\"><div class=\"menu\">\((1...30).map { "<p>숨은 메뉴 \($0)</p>" }.joined())</div></div>"
            let body = "<div class=\"app\">\(menu)<main>\((1...80).map { "<p>문단 \($0)번</p>" }.joined())</main></div>"
            let document = try await convert(try page(body, head: "<meta charset=\"utf-8\"><style>body { margin: 0 } \(style)</style>", in: directory)).document
            #expect(document.pageCount <= 4 && document.string?.contains("숨은 메뉴") == false && document.page(at: 0)?.string?.hasPrefix("문단 1번") == true)
            #expect(try #require(document.page(at: 0)).bounds(for: .mediaBox).width.rounded() == 595)
        }
    }

    /// 접어 둔 칸 안의 넓은 표가 펼쳐져 다음 글을 덮지 않는다
    @Test("접힌 상자", arguments: ["max-height: 0; overflow: hidden", "max-height: 60px; overflow: hidden", "display: grid; grid-template-rows: 0fr; overflow: hidden; height: 0"])
    func closedBoxesStayClosed(style: String) async throws {
        try await withFolder { directory in
            let cells = (1...14).map { "<td style=\"white-space: nowrap\">긴 항목 이름 \($0)번</td>" }.joined()
            let body = "<div style=\"\(style)\"><table>\((1...9).map { _ in "<tr>\(cells)</tr>" }.joined())</table></div><p>다음 글</p>"
            let document = try await convert(try page(body, in: directory)).document
            #expect(try #require(document.page(at: 0)).bounds(for: .mediaBox).width.rounded() == 595)
            #expect(document.string?.contains("다음 글") == true && document.string?.contains("이름 14번") == false)
        }
    }

    /// 아래로 감춘 것이 있거나 페이지 전체가 자르는 상자라도 다 보이던 표의 끝 칸은 자르지 않는다
    @Test("표를 자르는 상자", arguments: ["html { overflow-x: clip }", "html { overflow: hidden }", ".card { position: relative; overflow: hidden; border-radius: 12px } .tip { position: absolute; bottom: -90px; height: 100px }",
        ".card { position: relative; overflow: hidden } .tip { position: absolute; bottom: -90px; height: 100px } .bar { position: fixed; bottom: 0; right: 0 }"])
    func clippedTablesShowEveryColumn(style: String) async throws {
        try await withFolder { directory in
            let cells = (1...9).map { "<td style=\"white-space: nowrap\">긴 항목 이름 \($0)번</td>" }.joined()
            let body = "<div class=\"card\"><table>\((1...9).map { _ in "<tr>\(cells)</tr>" }.joined())</table><div class=\"tip\">도움말</div><div class=\"bar\">단추</div></div>\((1...60).map { "<p>문단 \($0)번</p>" }.joined())"
            let document = try await convert(try page(body, head: "<meta charset=\"utf-8\"><style>\(style)</style>", in: directory)).document
            let last = document.findString("이름 9번", withOptions: []), sheet = try #require(document.page(at: 0))
            #expect(last.count == 9 && last.allSatisfy { $0.bounds(for: sheet).maxX < sheet.bounds(for: .mediaBox).width - 30 })
        }
    }

    /// 화면에 다 보이던 것이 옮기면서 사라지지 않는다
    @Test("보이던 것", arguments: [
        // 스크롤을 따라 나타났다 사라지는 글
        ("main { animation: show linear both; animation-timeline: view() } @keyframes show { 0%, 100% { opacity: 0 } 50% { opacity: 1 } }", "<main>본문</main>"),
        // 높이가 없는 상자 안의 스크롤 상자
        (".app { position: absolute; top: 0; width: 100% } main { position: absolute; inset: 0 0 auto; height: 900px; overflow: auto }", "<div class=\"app\"><main>본문</main></div>"),
        // 변형된 상자 안에서는 화면이 아니라 상자의 끝에 붙는다
        (".app { transform: translateZ(0) } footer { position: fixed; bottom: 0 }", "<div class=\"app\"><p>본문</p><footer>꼬리말</footer></div>"),
        // 좁은 종이에서는 화면 밖에 있다가 넓은 종이에서 들어온다
        ("nav { position: fixed; left: -300px; width: 200px } @media (min-width: 900px) { nav { left: 0 } main { margin-left: 220px } }", "<nav>차례</nav><main>본문<table><tr><td style=\"white-space: nowrap\">\(String(repeating: "넓은 칸 ", count: 40))</td></tr></table></main>"),
    ])
    func shownContentIsNotLost(style: String, body: String) async throws {
        try await withFolder { directory in
            let paragraphs = (1...80).map { "<p>문단 \($0)번</p>" }.joined()
            let text = try #require(try await convert(try page(body.replacing("본문", with: paragraphs), head: "<meta charset=\"utf-8\"><style>\(style)</style>", in: directory)).document.string)
            for word in ["문단 1번", "문단 80번"] + ["꼬리말", "차례"].filter(body.contains) { #expect(text.contains(word), "\(word)") }
        }
    }

    /// 넓은 것 하나 때문에 글 전체가 작아지지 않는다
    @Test("긴 코드 줄, 긴 주소, 큰 사진", arguments: ["pre", "url", "photo", "markdown"])
    func singleWideItemsFitThePage(item: String) async throws {
        try await withFolder { directory in
            try image([[.red, .red, .red]], cell: 1000).write(to: directory.appending(path: "사진.png"))
            let code = String(repeating: "word ", count: 80) + "끝코드"
            let body = switch item {
            case "pre": "<pre style=\"overflow: auto\"><code>\(code)</code></pre>"
            case "url": "<p>https://example.com/\(String(repeating: "a", count: 400))</p>"
            case "photo": "<img src=\"사진.png\">"
            default: MarkdownHTML.render("```\n\(code)\n```", title: "문서")
            }
            let result = try await convert(try page("<p>본문 문장입니다</p>\(body)", in: directory))
            let page = try #require(result.document.page(at: 0))
            #expect(page.bounds(for: .mediaBox).width.rounded() == 595)
            let sentence = try #require(result.document.findString("본문 문장입니다", withOptions: []).first)
            #expect(sentence.bounds(for: page).height > 9)
            if item == "pre" || item == "markdown" { #expect(squeezed(result.document).contains("끝코드")) }
            if item == "photo" { #expect(try paints(in: result.output)[.red] != nil) }
        }
    }

    /// pandoc 이 만든 표는 넘치는 칸을 넘겨 보게 한다
    @Test func tablesThatScrollShowEveryColumn() async throws {
        try await withFolder { directory in
            let cells = (1...8).map { "<td>/usr/local/share/something/항목\($0)번</td>" }.joined()
            let style = "<meta charset=\"utf-8\"><style>table { display: block; overflow-x: auto; width: 100% }</style>"
            let document = try await convert(try page("<table><tr>\(cells)</tr></table>", head: style, in: directory)).document
            #expect(document.string?.contains("항목8번") == true)
        }
    }

    @Test func picturesBelowTheFirstScreenAreLoaded() async throws {
        try await withFolder { directory in
            try image([[.red]]).write(to: directory.appending(path: "그림.png"))
            let paragraphs = (1...150).map { "<p>문단 \($0)</p>" }.joined()
            let result = try await convert(try page("\(paragraphs)<img loading=\"lazy\" src=\"그림.png\" width=\"80\" height=\"80\">", in: directory))
            #expect(result.notes.isEmpty)
            #expect(try paints(in: result.output, page: result.document.pageCount - 1)[.red] != nil)
        }
    }

    @Test func linesAndHeadingsStayWhole() async throws {
        try await withFolder { directory in
            let body = (1...90).map { "<h2>제목 \($0)번</h2><p style=\"font-size: \(13 + $0 % 5)px\">본문 \($0)번</p>" }.joined()
            let document = try await convert(try page(body, in: directory)).document
            for index in 0..<document.pageCount {
                let lines = try #require(document.page(at: index)?.string).split(separator: "\n")
                #expect(lines.last?.hasPrefix("본문") == true, "\(index + 1)쪽: \(lines.suffix(2))")
            }
            for number in 1...90 { #expect(document.findString("본문 \(number)번", withOptions: []).count == 1, "\(number)") }
        }
    }

    /// WebKit 은 자른 자리에 닿은 줄을 앞뒤 쪽에 모두 그린다. 글자가 빠지지도 되풀이되지도 않아야 한다.
    @Test("쪽이 바뀌는 자리의 글줄", arguments: ["14px/1 serif", "14px/1.2 'Apple SD Gothic Neo'", "15px/1.5 sans-serif", "13px/2.6 sans-serif"])
    func linesAppearOnce(font: String) async throws {
        try await withFolder { directory in
            let text = (1...4000).map { "낱말\($0)" }.joined(separator: " ")
            let document = try await convert(try page("<p>\(text)</p>", head: "<meta charset=\"utf-8\"><style>body { font: \(font) }</style>", in: directory)).document
            #expect(document.pageCount > 3)
            #expect(squeezed(document) == text.filter { !$0.isWhitespace })
        }
    }

    /// 줄 간격이 좁으면 글자가 제 상자 위로 조금 넘친다. 그래도 첫 줄만 앞 쪽에 찍히지 않는다.
    @Test("줄 간격이 좁은 상자", arguments: ["14px/1.1 'Apple SD Gothic Neo'", "20px/1.05 'Times New Roman'", "16px/1.1 Helvetica"], ["h1 { page-break-before: always }", "td { padding: 0 }", "div { break-inside: avoid }"])
    func tightLinesStayWithTheirBox(font: String, style: String) async throws {
        try await withFolder { directory in
            let tag = style.prefix { $0 != " " }, count = tag == "h1" ? 6 : 200
            let boxes = (1...count).map { "\(tag == "td" ? "<tr>" : "")<\(tag)>시작\($0)번<br>둘째 줄<br>끝\($0)번</\(tag)>\(tag == "td" ? "</tr>" : "")" }.joined()
            let head = "<meta charset=\"utf-8\"><style>\(style) \(tag) { font: \(font) }</style>"
            let document = try await convert(try page(tag == "td" ? "<table>\(boxes)</table>" : boxes, head: head, in: directory)).document
            #expect(document.pageCount > 5)
            for index in 0..<document.pageCount {
                let text = try #require(document.page(at: index)?.string ?? "")
                #expect(Set(text.matches(of: /시작(\d+)번/).map(\.1)) == Set(text.matches(of: /끝(\d+)번/).map(\.1)), "\(index + 1)쪽")
            }
        }
    }

    /// 쪽만큼 긴 상자 옆에 줄이 걸쳐 자를 곳이 쪽 머리에만 있다. 같은 자리를 끝없이 자르거나 거의 빈 쪽을 만들지 않는다.
    @Test("자를 곳이 쪽 머리뿐일 때", .timeLimit(.minutes(1)), arguments: [1, 4])
    func everyPageMovesOn(lines: Int) async throws {
        try await withFolder { directory in
            let head = "<meta charset=\"utf-8\"><style>body { margin: 0 } b, div { position: absolute; font: 14px Helvetica } div { top: 8px; left: 300px; height: 955px; break-inside: avoid }</style>"
            let body = (0..<lines).map { "<b style=\"top: \($0 * 2)px; left: \($0 * 70)px\">줄\($0)</b>" }.joined() + "<div>긴 상자</div><b style=\"top: 2500px\">끝</b>"
            let document = try await convert(try page(body, head: head, in: directory)).document
            #expect(document.pageCount == 3)
        }
    }

    /// 옆 단의 줄 간격이 달라도, 여러 단이나 여러 행에 걸친 칸이어도 쪽이 바뀌는 자리의 글자가 사라지거나 반으로 잘리지 않는다
    @Test("나란한 글의 쪽 경계", arguments: [
        ("body { display: flex; font: 16px/1.6 sans-serif } nav { flex: none; width: 120px; line-height: 56px }", "nav"),
        ("main { columns: 3; font: 16px/1.45 sans-serif }", "columns"), ("main { columns: 4; font: 13px/1.7 sans-serif }", "columns"),
        ("main { columns: 4; font: 17px/1.4 sans-serif }", "columns"), ("main { columns: 3; font: 14px/1.6 sans-serif }", "even columns"),
        ("td, th { border: 1px solid; padding: 7px 10px } table { border-collapse: collapse; font: 14px/1.5 sans-serif }", "table"),
    ])
    func wordsStayWholeBetweenPages(style: String, shape: String) async throws {
        try await withFolder { directory in
            var number = 1000
            let words = { (count: Int) in
                defer { number += count }
                return (number..<(number + count)).map { "word\($0)" }.joined(separator: " ")
            }
            let body = switch shape {
            case "nav": "<nav>\((0..<60).map { "<div>메뉴\($0)</div>" }.joined())</nav><main>\((0..<60).map { _ in "<p>\(words(40))</p>" }.joined())</main>"
            case "even columns": "<main>\((0..<50).map { "<h4 style=\"font-size: 19px\">\(words(2))</h4><p>\(words(30 + $0 % 7 * 9))</p>" }.joined())</main>"
            case "columns": "<main>\((0..<90).map { "<h4 style=\"font-size: \(15 + $0 % 4 * 3)px\">제목</h4><p>\(words(25 + $0 % 7))</p>" }.joined())</main>"
            default: "<table>\((0..<100).map { "<tr><th rowspan=\"2\">\(words(1))</th><td>항목\($0)</td></tr><tr><td>항목\($0)</td></tr>" }.joined())</table>"
            }
            let document = try await convert(try page(body, head: "<meta charset=\"utf-8\"><style>\(style)</style>", in: directory)).document
            // 자를 틈이 없어도 거의 빈 쪽을 만들지 않는다
            #expect(squeezed(document).count / document.pageCount > 150 && (document.page(at: 0)?.string?.count ?? 0) > 200)
            let found = try wordInk(in: document), ink = found.mapValues { $0.max() ?? 0 }, usual = ink.values.sorted()[ink.count / 2]
            #expect(document.pageCount > 5 && ink.count == number - 1000, "\(number - 1000 - ink.count)개가 없다")
            #expect(ink.filter { $0.value < usual * 0.7 }.keys.sorted() == [])
            if shape == "even columns" { #expect(found.filter { $0.value.count { $0 > usual * 0.7 } > 1 }.keys.sorted() == [], "두 쪽에 다 보인다") }
        }
    }

    /// "word1234" 마다 그려진 곳들의 진하기. 글자 층에만 있고 보이지 않거나 반만 보이면 옅다.
    private func wordInk(in document: PDFDocument) throws -> [String: [Double]] {
        let scale = 2.0
        var found: [String: [Double]] = [:]
        for index in 0..<document.pageCount {
            let page = try #require(document.page(at: index)), text = try #require(page.string), size = page.bounds(for: .mediaBox).size
            let width = Int(size.width * scale), height = Int(size.height * scale)
            var pixels = [UInt8](repeating: 255, count: width * height)
            try pixels.withUnsafeMutableBytes { bytes in
                let context = try #require(CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
                ))
                context.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: context)
            }
            for match in text.matches(of: /word\d{4}/) {
                let area = try #require(page.selection(for: NSRange(match.range, in: text))).bounds(for: page)
                let columns = max(0, Int(area.minX * scale))..<min(width, Int(area.maxX * scale)), rows = max(0, height - Int(area.maxY * scale))..<min(height, height - Int(area.minY * scale))
                found[String(match.output), default: []].append(rows.reduce(0.0) { sum, row in columns.reduce(sum) { $0 + Double(255 - pixels[row * width + $1]) } })
            }
        }
        return found
    }

    @Test func onlyForcedBreaksStartAPage() async throws {
        try await withFolder { directory in
            let style = "<meta charset=\"utf-8\"><style>h2 { break-after: avoid-page } .new { break-before: page }</style>"
            let body = "<h2>하나</h2><p>글</p><h2>둘</h2><p>글</p><p class=\"new\">새 쪽</p>"
            let url = try page(body, head: style, in: directory)
            #expect(try await convert(url).document.pageCount == 2)
        }
    }

    /// 이 Mac 의 파일 경로가 결과에 남지 않는다
    @Test func onlyWebLinksRemain() async throws {
        try await withFolder { directory in
            let links = ["https://example.com/a", "mailto:a@example.com", "다른.html", "#here", "file:///etc/hosts"].map { "<p><a href=\"\($0)\">\($0)</a></p>" }.joined()
            let result = try await convert(try page(links, in: directory))
            let kept = result.document.page(at: 0)?.annotations.compactMap { $0.url?.absoluteString } ?? []
            #expect(kept.sorted() == ["https://example.com/a", "mailto:a@example.com"])
        }
    }

    @Test func linkedPagesAreDrawnFromWhereTheyAre() async throws {
        try await withFolder { directory in
            let site = directory.appending(path: "site", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
            try image([[.red]]).write(to: site.appending(path: "그림.png"))
            let real = try page("<p>진짜 글</p><img src=\"그림.png\" width=\"80\" height=\"80\">", in: site)
            let link = directory.appending(path: "링크.html")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            let result = try await convert(link)
            #expect(result.document.string?.contains("진짜 글") == true)
            #expect(try paints(in: result.output)[.red] != nil)
        }
    }

    /// 틀 안에 연 XML 이 옆 파일을 읽어 서버로 보내지 못한다
    @Test func framedXMLCannotReadItsNeighbours() async throws {
        try await withFolder { directory in
            let server = try await LoopbackServer(response: image([[.green]]))
            defer { server.stop() }
            try Data("<secret>비밀</secret>".utf8).write(to: directory.appending(path: "secret.xml"))
            try Data("<?xml version=\"1.0\"?><?xml-stylesheet type=\"text/xsl\" href=\"a.xsl\"?><a/>".utf8).write(to: directory.appending(path: "a.xml"))
            try Data("""
            <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform"><xsl:template match="/">
            <html><body><p><xsl:value-of select="document('secret.xml')/secret"/></p><img src="\(server.address)/{document('secret.xml')/secret}"/></body></html>
            </xsl:template></xsl:stylesheet>
            """.utf8).write(to: directory.appending(path: "a.xsl"))
            let result = try await convert(try page("<p>본문</p><iframe src=\"a.xml\"></iframe>", in: directory))
            #expect(result.document.string?.contains("비밀") == false)
            #expect(try await server.settledRequestCount() == 0)
        }
    }

    @Test func scriptsAndRedirectsDoNotRun() async throws {
        try await withFolder { directory in
            _ = try page("<p>다른 페이지</p>", name: "다른.html", in: directory)
            let url = try page(
                "<p id=\"a\">원래 글</p><script>document.getElementById('a').textContent = '바뀐 글'</script>",
                head: "<meta charset=\"utf-8\"><meta http-equiv=\"refresh\" content=\"0;url=다른.html\">", in: directory
            )
            #expect(try await convert(url).document.string?.contains("원래 글") == true)
        }
    }

    /// 그리는 도중에 스스로 다시 열면 펼쳐 둔 것이 도로 접힌다
    @Test func pagesDoNotReloadThemselves() async throws {
        try await withFolder { directory in
            let head = "<meta charset=\"utf-8\"><meta http-equiv=\"refresh\" content=\"0\"><style>html, body { height: 100%; overflow: hidden } main { height: 100%; overflow: auto }</style>"
            let url = try page("<main>\((1...6000).map { "<p>문단 \($0)번</p>" }.joined())</main>", head: head, in: directory)
            let text = try #require(try await convert(url).document.string)
            #expect(text.contains("문단 1번") && text.contains("문단 6000번"))
        }
    }

    /// 그림이 풀리기 전에 그리면 빈칸으로 남는다
    @Test func largePicturesAndBackgroundsAreDrawn() async throws {
        try await withFolder { directory in
            try image([[.red, .red], [.red, .red]], cell: 2000).write(to: directory.appending(path: "큰 그림.png"))
            try image([[.blue, .blue], [.blue, .blue]], cell: 2000).write(to: directory.appending(path: "배경.png"))
            let style = "<meta charset=\"utf-8\"><style>div::before { content: ''; display: block; height: 200px; background: url('배경.png') 0 0 / cover }</style>"
            let url = try page("<img src=\"큰 그림.png\" width=\"200\" height=\"200\" decoding=\"async\"><div></div>", head: style, in: directory)
            for _ in 1...3 {
                let found = try paints(in: try await convert(url).output)
                #expect(found[.red] != nil && found[.blue] != nil, "\(found)")
            }
        }
    }

    /// 받은 페이지가 이 Mac 의 글을 끌어오지 못한다. 폴더 밖이라도 그림과 스타일시트는 준다 (`../images` 를 쓰는 페이지).
    @Test func documentsOutsideTheFolderStayOut() async throws {
        try await withFolder { directory in
            let site = directory.appending(path: "site", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
            for name in ["비밀.html", "비밀.txt"] { try Data("비밀 글".utf8).write(to: directory.appending(path: name)) }
            try Data("안쪽 글".utf8).write(to: site.appending(path: "안쪽.html"))
            try FileManager.default.createSymbolicLink(at: site.appending(path: "링크.html"), withDestinationURL: directory.appending(path: "비밀.html"))
            try image([[.red]]).write(to: directory.appending(path: "그림.png"))
            let frames = ["../비밀.html", "../비밀.txt", "링크.html", directory.appending(path: "비밀.txt").absoluteString, "안쪽.html"]
                .map { "<iframe src=\"\($0)\"></iframe>" }.joined()
            let url = try page("<img src=\"../그림.png\" width=\"80\" height=\"80\"><p>본문</p>\(frames)", in: site)
            let result = try await convert(url)
            let text = try #require(result.document.string)
            #expect(text.contains("본문") && text.contains("안쪽 글") && !text.contains("비밀"), "\(text)")
            #expect(try paints(in: result.output)[.red] != nil)
        }
    }

    @Test func missingPicturesAreReported() async throws {
        try await withFolder { directory in
            let url = try page("<p>글</p><img src=\"없는 그림.png\"><img src=\"다른 그림.png\">", in: directory)
            #expect(try await convert(url).notes == ["문서: 그림 2개를 불러오지 못했습니다"])
        }
    }

    /// 답하지 않는 서버의 그림을 끝없이 기다리지 않는다
    @Test func silentServersDoNotHoldThePage() async throws {
        try await withFolder { directory in
            let server = try SilentServer(), output = directory.appending(path: "결과.pdf")
            defer { server.close() }
            // 배경 그림과 늦게 부르는 그림까지 기다리는 시간은 합쳐서 정해져 있다
            let url = try page("<p style=\"background: url(\(server.address)/b.png)\">본문</p><img src=\"\(server.address)/a.png\"><img loading=\"lazy\" src=\"\(server.address)/c.png\">", in: directory)
            let time = try await ContinuousClock().measure { try await renderWithShortLimit(url, to: output) }
            #expect(PDFDocument(url: output)?.string?.contains("본문") == true)
            #expect(time < .seconds(8), "\(time)")
        }
    }

    /// 이미 왔거나 올 것이 없는 틀을 끝까지 기다리지 않는다
    @Test func lazyFramesDoNotHoldThePage() async throws {
        try await withFolder { directory in
            _ = try page("<p>안쪽 글</p>", name: "안쪽.html", in: directory)
            let frames = ["src=\"안쪽.html\"", "", "src=\"about:blank\"", "data-src=\"안쪽.html\"", "src=\"없음.html\""].map { "<iframe loading=\"lazy\" \($0)></iframe>" }
            let url = try page((1...60).map { "<p>문단 \($0)</p>" }.joined() + frames.joined(), in: directory)
            var text = ""
            let time = try await ContinuousClock().measure { text = try await convert(url).document.string ?? "" }
            #expect(text.contains("안쪽 글"))
            #expect(time < .seconds(10), "\(time)")
        }
    }

    /// 그림을 기다리는 동안에도 바로 멈춘다
    @Test func waitingForPicturesCanBeCancelled() async throws {
        try await withFolder { directory in
            let server = try SilentServer()
            defer { server.close() }
            let url = try page("<p>본문</p><img loading=\"lazy\" src=\"\(server.address)/a.png\">", in: directory)
            let task = Task { try await convert(url) }
            try await Task.sleep(for: .seconds(2))
            task.cancel()
            let time = await ContinuousClock().measure { await #expect(throws: CancellationError.self) { try await task.value } }
            #expect(time < .seconds(2), "\(time)")
        }
    }

    @MainActor
    private func renderWithShortLimit(_ url: URL, to output: URL) async throws {
        let renderer = try WebPageRenderer(folder: url.deletingLastPathComponent(), reach: .page, loadingLimit: .seconds(1))
        try await renderer.load(url)
        try await renderer.unfold()
        try await WebPageRenderer.write(try await renderer.drawPages(), to: output, title: "문서")
    }

    /// 그리는 프로세스가 끝난 뒤의 빈 쪽을 결과로 내놓지 않는다: 다음 변환기가 이어받는다
    @MainActor @Test func stoppedWebKitIsAnError() async throws {
        try await withFolder { directory in
            let url = try page("<p>본문</p>", in: directory)
            let renderer = try WebPageRenderer(folder: directory, reach: .page)
            try await renderer.load(url)
            #expect(try await renderer.drawPages().count == 1)
            renderer.webViewWebContentProcessDidTerminate(WKWebView())
            await #expect(throws: ActionError.self) { try await renderer.drawPages() }
        }
    }

    @Test func drawingCanBeCancelled() async throws {
        try await withFolder { directory in
            let url = try page((1...20_000).map { "<p>문단 \($0)</p>" }.joined(), in: directory)
            let task = Task { try await convert(url) }
            try await Task.sleep(for: .milliseconds(1500))
            task.cancel()
            let time = await ContinuousClock().measure { await #expect(throws: CancellationError.self) { try await task.value } }
            #expect(time < .seconds(10))
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 1)
        }
    }

    @Test func severalPagesAtOnce() async throws {
        try await withFolder { directory in
            let texts = try await withThrowingTaskGroup(of: String?.self) { group in
                for number in 1...4 {
                    let url = try page((1...60).map { "<p>\(number)번 문서 \($0)</p>" }.joined(), name: "\(number).html", in: directory)
                    group.addTask { try await convert(url).document.string }
                }
                return try await group.reduce(into: [String]()) { $0.append($1 ?? "") }
            }
            for number in 1...4 { #expect(texts.contains { $0.contains("\(number)번 문서 1\n") && $0.contains("\(number)번 문서 60") }) }
        }
    }

    @Test func otherDocumentsNamedHTMLAreLeftToTheNextConverter() async throws {
        try await withFolder { directory in
            let url = directory.appending(path: "문서.html")
            try Data("{\\rtf1\\ansi text}".utf8).write(to: url)
            await #expect(throws: DocumentFormatError.self) { try await convert(url) }
        }
    }

    // MARK: - 빠른 보기로 만든 페이지

    /// 받은 문서로 만든 페이지는 자기 폴더만 읽고 서버에 묻지 않는다
    @Test func sealedPagesStayInTheirFolder() async throws {
        try await withFolder { directory in
            let server = try await LoopbackServer(response: image([[.green]]))
            defer { server.stop() }
            let folder = directory.appending(path: "preview", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try image([[.green]]).write(to: directory.appending(path: "밖.png"))
            try image([[.red]]).write(to: folder.appending(path: "안.png"))
            let sources = ["안.png", "../밖.png", "\(server.address)/a.png"]
            let url = try page(sources.map { "<img src=\"\($0)\" width=\"80\" height=\"80\">" }.joined(), in: folder)
            let output = directory.appending(path: "결과.pdf")
            try await renderSealed(url, to: output)
            let found = try paints(in: output)
            #expect(found[.red] != nil && found[.green] == nil, "\(found)")
            #expect(try await server.settledRequestCount() == 0)
        }
    }

    @MainActor
    private func renderSealed(_ url: URL, to output: URL) async throws {
        let renderer = try WebPageRenderer(folder: url.deletingLastPathComponent(), reach: .sealed)
        try await renderer.load(url)
        try await renderer.unfold()
        try await WebPageRenderer.write(try await renderer.drawPages(), to: output, title: "문서")
    }

    @Test func previewFontsFallBackToSansSerif() {
        let html = "<style>.a {font-family:\"\"; color:red} .b {font-family: Linux Libertine G}</style><p style=\"font-family:\"><b class=\"x;\">"
        #expect(WebPageFiles.withFallbackFont(html)
            == "<style>.a {font-family:\"\", sans-serif; color:red} .b {font-family: Linux Libertine G, sans-serif}</style><p style=\"font-family:\"><b class=\"x;\">")
    }

    /// 닫지 않은 속성이 이어져도 오래 걸리지 않는다
    @Test func brokenPreviewStylesAreQuick() {
        let html = String(repeating: "font-family:a ", count: 40_000)
        let time = ContinuousClock().measure { #expect(WebPageFiles.withFallbackFont(html) == html) }
        #expect(time < .seconds(5))
    }

    @Test func slidesBecomePages() async throws {
        try await withFolder { directory in
            let slides = [PicturePaint.red, .blue].map { PPTXWriter.Slide(imageData: try! image(Array(repeating: Array(repeating: $0, count: 16), count: 9)), kind: .png, notes: "발표자 노트") }
            let url = directory.appending(path: "발표 자료.pptx")
            try PPTXWriter.data(slides: slides, slideSize: CGSize(width: 960, height: 540)).write(to: url)
            let result = try await convert(url, from: .pptx)
            #expect(result.document.pageCount == 2)
            let size = try #require(result.document.page(at: 0)).bounds(for: .mediaBox).size
            #expect(abs(size.width / size.height - 960.0 / 540) < 0.02)
            // 슬라이드를 가득 채운 그림은 종이 너비에 맞춰 줄이지 않는다
            let picture = try #require(try paints(in: result.output)[.red])
            #expect(picture.width > size.width - 3 && picture.height > size.height - 3, "\(picture)")
        }
    }

    /// XLS 를 만들 수 있는 것이 LibreOffice 뿐이라 견본만 그것으로 만든다
    @Test(.enabled(if: ConverterBackendTests.hasLibreOffice, "LibreOffice 가 없어 건너뜀 (brew install --cask libreoffice)"))
    func everySheetIsDrawn() async throws {
        try await withFolder { directory in
            let sheets = ["매출", "비용"].map { name in XLSXWriter.Sheet(name: name, rows: (1...3).map { ["\(name) 항목 \($0)", "\($0 * 1000)원"] }) }
            let xlsx = directory.appending(path: "장부.xlsx"), xls = directory.appending(path: "장부.xls")
            try XLSXWriter.data(sheets: sheets).write(to: xlsx)
            let suite = TestSupport.makeDefaults("quick-look-sheets")
            defer { suite.cleanup() }
            _ = try await LibreOfficeBackend(settings: DragWheelSettings(defaults: suite.defaults)).convert(ConversionRequest(
                input: xlsx, inputFormat: .xlsx, target: .xls, output: xls, multipleOutputDirectory: nil, baseName: "장부", quality: 0.9, progress: { _ in }
            ))
            let document = try await convert(xls, from: .xls).document
            #expect(document.pageCount == 2)
            #expect(document.page(at: 0)?.string?.contains("매출 항목 3") == true)
            #expect(document.page(at: 1)?.string?.contains("비용 항목 3") == true)
        }
    }

    @Test func unreadableOfficeFilesSayWhatToDo() async throws {
        try await withFolder { directory in
            let url = directory.appending(path: "망가진.pptx")
            try Data("슬라이드가 아님".utf8).write(to: url)
            await #expect(throws: ActionError.self) { try await convert(url, from: .pptx) }
        }
    }
}

/// 연결은 받지만 끝내 답하지 않는 서버
private struct SilentServer {
    private let listener: Int32
    let address: String

    init() throws {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        var name = sockaddr_in()
        name.sin_family = sa_family_t(AF_INET)
        name.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listener = listener
        let isListening = withUnsafeMutablePointer(to: &name) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) == 0 && listen(listener, 8) == 0 && getsockname(listener, $0, &size) == 0 }
        }
        try #require(isListening)
        address = "http://127.0.0.1:\(UInt16(bigEndian: name.sin_port))"
    }

    func close() { _ = Darwin.close(listener) }
}
