import AppKit
import PDFKit
import WebKit

/// 웹 페이지를 사파리와 같은 엔진으로 그려 PDF 로 만든다. 창은 화면에 띄우지 않고, 스크립트는 돌리지 않는다.
@MainActor
final class WebPageRenderer: NSObject, WKNavigationDelegate {
    /// 이 시간이 지나면 그때까지 온 것만으로 그린다 (응답 없는 서버의 그림)
    nonisolated static let loadingLimit: Duration = .seconds(15)
    /// 한 쪽을 그리는 시간
    private static let drawingLimit: Duration = .seconds(60)
    /// 문서 전체를 재거나 고치는 스크립트 하나의 시간 (그림을 기다리는 시간은 따로)
    nonisolated private static let scriptLimit: Duration = .seconds(120)

    private let webView: WKWebView
    private let window: NSWindow
    private let loadingLimit: Duration
    /// 그림을 기다리는 시간. 여는 데 끝까지 기다렸으면 답 없는 서버를 다시 오래 기다리지 않는다.
    private var pictureLimit: Duration
    /// 종이보다 큰 그림을 줄일지. 슬라이드와 시트의 그림은 문서가 정한 크기 그대로 둔다.
    private let fitsPictures: Bool
    private var page: URL?
    private var hasContent = false
    private var hasStopped = false
    private var loading: Reply<Void>?
    /// 지금 기다리는 답을 오류로 끝낸다
    private var fail: ((any Error) -> Void)?
    /// 끝내 오지 않은 그림의 수
    private(set) var missingPictures = 0

    init(folder: URL, reach: WebPageFiles.Reach, loadingLimit: Duration = loadingLimit) throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(try WebPageFiles(folder: folder, reach: reach), forURLScheme: WebPageFiles.scheme)
        webView = WKWebView(frame: CGRect(origin: .zero, size: WebPageLayout.sheet().content), configuration: configuration)
        // 화면이 다크 모드여도 밝은 종이로
        webView.appearance = NSAppearance(named: .aqua)
        // 빠른 보기의 표는 화면용 모양에만 눈금선이 있다
        webView.mediaType = reach == .sealed ? "screen" : "print"
        window = NSWindow(contentRect: webView.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        self.loadingLimit = loadingLimit
        pictureLimit = loadingLimit
        fitsPictures = reach == .page
        super.init()
        webView.navigationDelegate = self
        // 나중에 배율을 바꾸면 배율에 따라 고르는 그림을 한 번 더 부른다
        if reach == .page { webView.pageZoom = WebPageLayout.sheet().zoom }
    }

    // MARK: - 기다리기

    /// WebKit 에 시킨 일의 답. 가장 먼저 온 것만 쓰고 뒤늦은 답은 버린다.
    @MainActor
    private final class Reply<Value> {
        private var continuation: CheckedContinuation<Value, any Error>?
        private var result: Result<Value, any Error>?

        func finish(_ result: Result<Value, any Error>) {
            guard self.result == nil else { return }
            self.result = result
            continuation?.resume(with: result)
            continuation = nil
        }

        func value() async throws -> Value {
            if let result { return try result.get() }
            return try await withCheckedThrowingContinuation { continuation = $0 }
        }
    }

    /// `ask` 가 받은 `Reply` 에 답이 오기를 기다린다. 취소, 시간 초과, WebKit 의 종료가 먼저 오면 그것으로 끝낸다.
    private func reply<Value>(
        within limit: Duration, whenLate: @escaping () -> Result<Value, any Error> = { .failure(drawingError) }, _ ask: (Reply<Value>) -> Void
    ) async throws -> Value {
        try Task.checkCancellation()
        try checkProcess()
        let reply = Reply<Value>()
        fail = { reply.finish(.failure($0)) }
        let timer = Task {
            try await Task.sleep(for: limit)
            reply.finish(whenLate())
        }
        defer { timer.cancel() }
        ask(reply)
        do {
            return try await withTaskCancellationHandler {
                try await reply.value()
            } onCancel: {
                Task { @MainActor in reply.finish(.failure(CancellationError())) }
            }
        } catch let error as WKError {
            // 그리는 프로세스가 끝났다는 알림은 이 오류보다 조금 늦게 온다
            try await Task.sleep(for: .milliseconds(100))
            try checkProcess()
            throw error
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        hasStopped = true
        fail?(Self.stoppedError)
    }

    /// 메모리가 모자라면 macOS 가 WebKit 의 그리는 프로세스를 끝낸다. 그 뒤로는 빈 쪽만 나온다.
    private func checkProcess() throws {
        if hasStopped { throw Self.stoppedError }
    }

    // MARK: - 열기

    func load(_ file: URL) async throws {
        guard let address = WebPageFiles.address(of: file) else { throw DocumentFormatError.unreadable(file.lastPathComponent) }
        page = address
        hasContent = false
        try await reply(within: loadingLimit, whenLate: {
            self.webView.stopLoading()
            self.pictureLimit = min(self.pictureLimit, .seconds(3))
            return self.hasContent ? .success(()) : .failure(DocumentFormatError.cannotParse(file.lastPathComponent))
        }) { reply in
            loading = reply
            webView.load(URLRequest(url: address))
        }
    }

    /// 페이지 안에서 값을 읽는다. 페이지의 스크립트와는 다른 자리에서 돈다.
    func evaluate(_ expression: String) async -> Any? {
        try? await call("return \(expression)")
    }

    private func call(_ script: String, _ arguments: [String: Any] = [:], within limit: Duration = scriptLimit) async throws -> Any? {
        try await reply(within: limit) { reply in
            webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient) { reply.finish($0) }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { hasContent = true }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading?.finish(.success(())) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { loading?.finish(hasContent ? .success(()) : .failure(error)) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { loading?.finish(.failure(error)) }

    /// 다른 페이지로 넘기거나 스스로 다시 여는 페이지(`<meta http-equiv="refresh">`)를 따라가지 않는다
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.targetFrame?.isMainFrame == false || (!hasContent && action.request.url == page) ? .allow : .cancel
    }

    // MARK: - 그리기

    struct DrawnPage: Sendable {
        /// 찍은 것 (한 쪽짜리 PDF)
        fileprivate let data: Data
        /// 그 가운데 보일 곳. 찍은 범위보다 조금 넓을 수 있다: 줄은 범위에 닿기만 해도 통째로 그려져 있다.
        fileprivate let visible: CGRect
        /// 종이 한 장. 없으면 보일 곳의 크기가 곧 쪽 크기다 (슬라이드).
        fileprivate let paper: CGSize?
    }

    /// 화면에서 가려지던 내용을 펼친다
    func unfold() async throws {
        _ = try await call(WebPageLayout.unfold)
        try await settle()
    }

    private func settle() async throws {
        missingPictures = try await call(WebPageLayout.settle, ["limit": pictureLimit / .seconds(1), "fits": fitsPictures], within: Self.scriptLimit + loadingLimit) as? Int ?? 0
    }

    /// 쪽을 나눠 그린다. 인쇄(`printOperation`)를 쓰지 않는 까닭: 오른쪽에서 왼쪽으로 쓰는 넓은 페이지와 세로쓰기 페이지에서
    /// WebKit 이 톡톡째 죽는다. A4 에 넘치는 페이지는 가로로 눕히고, 그래도 넘치면 종이를 키운다.
    func drawPages(progress: (Double) -> Void = { _ in }) async throws -> [DrawnPage] {
        var sheet = WebPageLayout.sheet()
        try await apply(sheet)
        var extent = try await measure()
        // 너비를 바꾸면 줄이 다시 나뉘어 필요한 너비도 달라진다
        for _ in 0..<Self.fittingAttempts where extent.width > sheet.pageWidth + 1 {
            sheet = WebPageLayout.sheet(fitting: (extent.width * Self.fittingAllowance).rounded(.up))
            try await apply(sheet)
            extent = try await measure()
        }
        let zoom = sheet.zoom
        let arguments = ["height": sheet.content.height / zoom, "total": extent.height, "pixel": 1 / zoom]
        guard let pages = try await call(WebPageLayout.pages, arguments) as? [[Double]] else { throw Self.drawingError }
        let overflow = max(0, extent.width - sheet.pageWidth - 1) * zoom
        let width = sheet.content.width + overflow
        let paper = CGSize(width: sheet.paper.width + overflow, height: sheet.paper.height)
        var drawn: [DrawnPage] = []
        for (index, page) in pages.enumerated() where page.count == 4 {
            let (top, bottom, from, to) = (page[0] * zoom, page[1] * zoom, page[2] * zoom, page[3] * zoom)
            let data = try await capture(CGRect(x: extent.minX * zoom, y: from, width: width, height: to - from))
            // PDF 의 세로축은 아래에서 위로
            drawn.append(DrawnPage(data: data, visible: CGRect(x: 0, y: to - bottom, width: width, height: bottom - top), paper: paper))
            progress(Double(index + 1) / Double(pages.count))
        }
        return drawn
    }

    /// `selector` 에 맞는 상자마다 한 쪽 (슬라이드)
    func drawBoxes(_ selector: String) async throws -> [DrawnPage] {
        let script = "[...document.querySelectorAll('\(selector)')].map(e => { const r = e.getBoundingClientRect(); return [r.x + scrollX, r.y + scrollY, r.width, r.height] })"
        try await settle()
        let boxes = (await evaluate(script) as? [[Double]] ?? []).filter { $0.count == 4 && $0[2] > 0 && $0[3] > 0 }
        var drawn: [DrawnPage] = []
        for box in boxes {
            let area = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
            drawn.append(DrawnPage(data: try await capture(area), visible: CGRect(origin: .zero, size: area.size), paper: nil))
        }
        return drawn
    }

    private static let fittingAttempts = 3
    /// 배율이 바뀌면 글자 너비가 조금 달라진다. 여유가 없으면 큰 표를 여러 번 다시 배치한다.
    private static let fittingAllowance = 1.02
    private nonisolated static var drawingError: ActionError { .failed("웹 문서를 PDF 로 그리지 못했습니다") }
    private nonisolated static var stoppedError: ActionError { .failed("웹 문서를 그리다 WebKit 이 멈췄습니다") }

    private func apply(_ sheet: WebPageLayout.Sheet) async throws {
        webView.pageZoom = sheet.zoom
        window.setContentSize(sheet.content)
        try await settle()
    }

    private func measure() async throws -> CGRect {
        guard let edges = try await call(WebPageLayout.extent, ["usual": WebPageLayout.sheet().pageWidth]) as? [Double], edges.count == 3 else { throw Self.drawingError }
        return CGRect(x: edges[0], y: 0, width: edges[1] - edges[0], height: edges[2])
    }

    private func capture(_ area: CGRect) async throws -> Data {
        // 1포인트보다 얇은 쪽을 그리라고 하면 WebKit 이 끝없이 돈다
        guard area.width >= 1, area.height >= 1 else { throw Self.drawingError }
        let configuration = WKPDFConfiguration()
        configuration.rect = area
        return try await reply(within: Self.drawingLimit) { reply in
            webView.createPDF(configuration: configuration) { reply.finish($0) }
        }
    }

    /// 그린 쪽들을 한 파일로 잇는다. 쪽이 많으면 몇 초 걸려 메인 스레드 밖에서 한다.
    nonisolated static func write(_ pages: [DrawnPage], to output: URL, title: String) async throws {
        try await runDetached {
            guard !pages.isEmpty, let context = CGContext(output as CFURL, mediaBox: nil, [kCGPDFContextTitle: title] as CFDictionary) else { throw drawingError }
            for drawn in pages {
                guard let page = PDFDocument(data: drawn.data)?.page(at: 0) else { throw drawingError }
                try autoreleasepool { try draw(page, showing: drawn.visible, on: drawn.paper, in: context) }
            }
            context.closePDF()
            guard PDFDocument(url: output)?.pageCount == pages.count else { throw drawingError }
        }
    }

    private nonisolated static func draw(_ page: PDFPage, showing visible: CGRect, on paper: CGSize?, in context: CGContext) throws {
        guard let source = page.pageRef else { throw drawingError }
        var sheet = CGRect(origin: .zero, size: paper ?? visible.size)
        let area = paper == nil ? sheet : CGRect(
            x: WebPageLayout.margin, y: sheet.height - WebPageLayout.margin - visible.height, width: visible.width, height: visible.height
        )
        let origin = source.getBoxRect(.mediaBox).origin
        let shift = CGVector(dx: area.minX - visible.minX - origin.x, dy: area.minY - visible.minY - origin.y)
        let box = Data(bytes: &sheet, count: MemoryLayout<CGRect>.size)
        context.beginPDFPage([kCGPDFContextMediaBox: box] as CFDictionary)
        context.saveGState()
        // 앞뒤 쪽에 걸친 것이 여백에 비치지 않게
        context.clip(to: area)
        context.translateBy(x: shift.dx, y: shift.dy)
        context.drawPDFPage(source)
        context.restoreGState()
        // 이 Mac 의 파일을 가리키는 링크는 경로를 드러내고 다른 곳에서는 열리지도 않는다
        for link in page.annotations {
            guard let address = link.url, ["http", "https", "mailto", "tel"].contains(address.scheme?.lowercased()) else { continue }
            context.setURL(address as CFURL, for: link.bounds.offsetBy(dx: shift.dx, dy: shift.dy).intersection(area))
        }
        context.endPDFPage()
    }
}
